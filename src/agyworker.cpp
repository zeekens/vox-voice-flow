#include "agyworker.h"
#include "pipeline.h"

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLockFile>

namespace {

constexpr int kRequestTimeoutMs = 95000;
constexpr int kWarmupTimeoutMs = 20000;
constexpr int kMaxConsecutiveStartFailures = 2;

} // namespace

AgyWorker::AgyWorker(const QString &socketPath, const QString &runtimeDir, const QString &agyBin,
                     int maxTurns, int idleTimeoutMs, QObject *parent)
    : QObject(parent),
      m_socketPath(socketPath),
      m_runtimeDir(runtimeDir),
      m_agyBin(agyBin),
      m_maxTurns(maxTurns),
      m_idleTimeoutMs(idleTimeoutMs) {
    m_idleTimer.setSingleShot(true);
    m_idleTimer.setInterval(m_idleTimeoutMs);
    connect(&m_idleTimer, &QTimer::timeout, this, [this]() {
        if (m_state == State::RunningRequest || !m_pendingQueue.isEmpty())
            return;
        stop();
        emit idleShutdown();
    });

    m_requestTimer.setSingleShot(true);
    m_requestTimer.setInterval(kRequestTimeoutMs);
    connect(&m_requestTimer, &QTimer::timeout, this, [this]() {
        if (m_state != State::RunningRequest)
            return;
        if (m_activeClient) {
            replyAndClose(m_activeClient,
                          {{QStringLiteral("ok"), false},
                           {QStringLiteral("error"), QStringLiteral("agy worker request timed out.")}});
            m_activeClient.clear();
        }
        const QString nextModel = m_pendingQueue.isEmpty() ? m_currentModel : m_pendingQueue.first().model;
        recycleAgy(nextModel);
    });

    m_warmupTimer.setSingleShot(true);
    m_warmupTimer.setInterval(kWarmupTimeoutMs);
    connect(&m_warmupTimer, &QTimer::timeout, this, [this]() {
        if (m_state != State::Starting && m_state != State::Warming)
            return;
        killAgy();
        failAllPending(QStringLiteral("agy worker warmup timed out."));
        if (m_idleTimeoutMs > 0 && m_server.isListening() && m_pendingQueue.isEmpty())
            m_idleTimer.start();
    });
}

AgyWorker::~AgyWorker() {
    stop();
}

bool AgyWorker::start(const QString &initialModel) {
#ifdef Q_OS_WIN
    const QString lockDir = m_runtimeDir;
    const QString lockPath = m_runtimeDir + QStringLiteral("/vox-agy.lock");
#else
    const QString lockDir = QFileInfo(m_socketPath).absolutePath();
    const QString lockPath = m_socketPath + QStringLiteral(".lock");
#endif
    QDir().mkpath(lockDir);

    QLockFile lock(lockPath);
    lock.setStaleLockTime(5000);
    if (!lock.tryLock(500))
        return false;

    QLocalSocket probe;
    probe.connectToServer(m_socketPath);
    if (probe.waitForConnected(100)) {
        probe.disconnectFromServer();
        return false;
    }
    QLocalServer::removeServer(m_socketPath);

    m_server.setSocketOptions(QLocalServer::UserAccessOption);
    if (!m_server.listen(m_socketPath))
        return false;

    m_consecutiveStartFailures = 0;
    connect(&m_server, &QLocalServer::newConnection, this, &AgyWorker::handleNewConnection);
    spawnAgy(initialModel);
    if (m_idleTimeoutMs > 0)
        m_idleTimer.start();
    return true;
}

void AgyWorker::stop() {
    m_idleTimer.stop();
    m_warmupTimer.stop();
    m_requestTimer.stop();
    if (m_server.isListening()) {
        m_server.close();
#ifndef Q_OS_WIN
        QFile::remove(m_socketPath);
#endif
    }
    if (m_activeClient) {
        replyAndClose(m_activeClient,
                      {{QStringLiteral("ok"), false},
                       {QStringLiteral("error"), QStringLiteral("Worker shutting down.")}});
        m_activeClient.clear();
    }
    failAllPending(QStringLiteral("Worker shutting down."));
    killAgy();
}

void AgyWorker::handleNewConnection() {
    struct ClientState {
        QByteArray buffer;
        bool handled = false;
    };
    while (QLocalSocket *client = m_server.nextPendingConnection()) {
        auto state = std::make_shared<ClientState>();

        connect(client, &QLocalSocket::readyRead, this, [this, client, state]() {
            if (state->handled)
                return;
            state->buffer.append(client->readAll());
            const qsizetype nl = state->buffer.indexOf('\n');
            if (nl < 0)
                return;
            state->handled = true;
            handleClientLine(client, state->buffer.left(nl).trimmed());
        });

        connect(client, &QLocalSocket::disconnected, client, &QObject::deleteLater);
    }
}

void AgyWorker::handleClientLine(QLocalSocket *socket, const QByteArray &line) {
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(line, &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject()) {
        replyAndClose(socket, {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QStringLiteral("Invalid JSON")}});
        return;
    }

    const QJsonObject obj = doc.object();
    if (obj.value(QStringLiteral("ping")).toBool()) {
        replyAndClose(socket,
                      {{QStringLiteral("ok"), true},
                       {QStringLiteral("ready"), m_state == State::Ready},
                       {QStringLiteral("turns"), m_turns}});
        return;
    }

    if (obj.value(QStringLiteral("shutdown")).toBool()) {
        replyAndClose(socket, {{QStringLiteral("ok"), true}});
        QTimer::singleShot(0, this, [this]() {
            stop();
            emit idleShutdown();
        });
        return;
    }

    const QString prompt = obj.value(QStringLiteral("prompt")).toString();
    if (prompt.trimmed().isEmpty()) {
        replyAndClose(socket, {{QStringLiteral("ok"), false}, {QStringLiteral("error"), QStringLiteral("Empty prompt")}});
        return;
    }

    const QString model = obj.value(QStringLiteral("model")).toString().trimmed();
    m_idleTimer.stop();

    m_pendingQueue.enqueue({QPointer<QLocalSocket>(socket), model, prompt});
    dispatchNext();
}

void AgyWorker::spawnAgy(const QString &model) {
    if (m_agy)
        killAgy();

    m_stdoutBuf.clear();
    m_stderrBuf.clear();
    m_currentModel = model.trimmed();
    m_turns = 0;
    m_state = State::Starting;
    m_warmupTimer.start();

    auto *proc = new QProcess(this);
    m_agy = proc;

    QStringList args;
    args << QStringLiteral("--input-format") << QStringLiteral("stream-json")
         << QStringLiteral("--output-format") << QStringLiteral("stream-json")
         << QStringLiteral("--disable-slash-commands")
         << QStringLiteral("--dangerously-skip-permissions")
         << QStringLiteral("--add-dir") << m_runtimeDir
#ifdef Q_OS_WIN
         << QStringLiteral("--add-dir") << QDir::tempPath();
#else
         << QStringLiteral("--add-dir") << QStringLiteral("/tmp");
#endif
    if (!m_currentModel.isEmpty())
        args << QStringLiteral("--model") << m_currentModel;

    connect(proc, &QProcess::readyReadStandardOutput, this, &AgyWorker::handleAgyStdout);
    connect(proc, &QProcess::readyReadStandardError, this, [this, proc]() {
        if (proc == m_agy)
            m_stderrBuf.append(proc->readAllStandardError());
    });

    connect(proc, &QProcess::errorOccurred, this, [this, proc](QProcess::ProcessError err) {
        if (proc != m_agy)
            return;
        if (err == QProcess::FailedToStart) {
            const QString msg = QStringLiteral("Failed to start %1: %2").arg(m_agyBin, proc->errorString());
            m_agy = nullptr;
            proc->deleteLater();
            m_state = State::Idle;
            m_warmupTimer.stop();
            m_requestTimer.stop();
            ++m_consecutiveStartFailures;
            if (m_activeClient) {
                replyAndClose(m_activeClient, {{QStringLiteral("ok"), false}, {QStringLiteral("error"), msg}});
                m_activeClient.clear();
            }
            failAllPending(msg);
            if (m_idleTimeoutMs > 0 && m_server.isListening() && m_pendingQueue.isEmpty())
                m_idleTimer.start();
        }
    });

    connect(proc, qOverload<int, QProcess::ExitStatus>(&QProcess::finished), this,
            [this, proc](int exitCode, QProcess::ExitStatus) {
                if (proc != m_agy) {
                    proc->deleteLater();
                    return;
                }
                const bool exitedBeforeReady = (m_state == State::Starting || m_state == State::Warming);
                const QString stderrText = QString::fromUtf8(m_stderrBuf).trimmed();
                m_agy = nullptr;
                proc->deleteLater();
                m_state = State::Idle;
                m_warmupTimer.stop();
                m_requestTimer.stop();

                if (exitedBeforeReady)
                    ++m_consecutiveStartFailures;
                else
                    m_consecutiveStartFailures = 0;

                const QString errMsg = stderrText.isEmpty()
                                           ? QStringLiteral("agy worker exited unexpectedly (code %1).").arg(exitCode)
                                           : stderrText;
                if (m_activeClient) {
                    replyAndClose(m_activeClient,
                                  {{QStringLiteral("ok"), false}, {QStringLiteral("error"), errMsg}});
                    m_activeClient.clear();
                }
                if (!m_pendingQueue.isEmpty()) {
                    if (m_consecutiveStartFailures >= kMaxConsecutiveStartFailures) {
                        failAllPending(errMsg);
                        if (m_idleTimeoutMs > 0 && m_server.isListening())
                            m_idleTimer.start();
                    } else {
                        const QString nextModel = m_pendingQueue.first().model;
                        spawnAgy(nextModel);
                    }
                } else if (m_idleTimeoutMs > 0 && m_server.isListening()) {
                    m_idleTimer.start();
                }
            });

    QString agyProg = m_agyBin;
    Pipeline::configureSubprocess(proc, agyProg, args);
    proc->start(agyProg, args);
}

void AgyWorker::killAgy() {
    m_warmupTimer.stop();
    if (!m_agy) {
        m_state = State::Idle;
        return;
    }
    QProcess *proc = m_agy;
    m_agy = nullptr;
    disconnect(proc, nullptr, this, nullptr);
    if (proc->state() != QProcess::NotRunning) {
        proc->closeWriteChannel();
        if (!proc->waitForFinished(300)) {
            proc->kill();
            proc->waitForFinished(300);
        }
    }
    proc->deleteLater();
    m_state = State::Idle;
}

void AgyWorker::recycleAgy(const QString &nextModel) {
    killAgy();
    spawnAgy(nextModel);
}

void AgyWorker::dispatchNext() {
    if (m_state == State::RunningRequest)
        return;

    while (!m_pendingQueue.isEmpty()
           && (!m_pendingQueue.first().socket || m_pendingQueue.first().socket->state() != QLocalSocket::ConnectedState)) {
        m_pendingQueue.dequeue();
    }

    if (m_pendingQueue.isEmpty()) {
        if (m_state == State::Ready && m_idleTimeoutMs > 0)
            m_idleTimer.start();
        return;
    }

    const QString wantedModel = m_pendingQueue.first().model;
    if (m_state == State::Idle) {
        spawnAgy(wantedModel);
        return;
    }

    if (m_state == State::Starting || m_state == State::Warming) {
        if (wantedModel != m_currentModel)
            recycleAgy(wantedModel);
        return;
    }

    // m_state == State::Ready
    if (wantedModel != m_currentModel) {
        recycleAgy(wantedModel);
        return;
    }

    PendingRequest req = m_pendingQueue.dequeue();
    if (!req.socket || req.socket->state() != QLocalSocket::ConnectedState) {
        dispatchNext();
        return;
    }

    m_activeClient = req.socket;
    m_state = State::RunningRequest;
    m_idleTimer.stop();
    m_requestTimer.start();

    QJsonObject msg;
    msg.insert(QStringLiteral("content"), req.prompt);
    QJsonObject envelope;
    envelope.insert(QStringLiteral("event"), QStringLiteral("user"));
    envelope.insert(QStringLiteral("message"), msg);

    m_agy->write(QJsonDocument(envelope).toJson(QJsonDocument::Compact) + "\n");
}

void AgyWorker::handleAgyStdout() {
    if (!m_agy)
        return;
    m_stdoutBuf.append(m_agy->readAllStandardOutput());
    qsizetype idx = -1;
    while ((idx = m_stdoutBuf.indexOf('\n')) >= 0) {
        const QByteArray line = m_stdoutBuf.left(idx).trimmed();
        m_stdoutBuf.remove(0, idx + 1);
        if (!line.isEmpty())
            handleAgyLine(line);
    }
}

void AgyWorker::handleAgyLine(const QByteArray &line) {
    QJsonParseError err;
    const QJsonDocument doc = QJsonDocument::fromJson(line, &err);
    if (err.error != QJsonParseError::NoError || !doc.isObject())
        return;

    const QJsonObject obj = doc.object();
    const QString event = obj.value(QStringLiteral("event")).toString();

    if (event == QLatin1String("init")) {
        if (m_state == State::Starting && m_agy) {
            m_state = State::Warming;
            QJsonObject msg;
            msg.insert(QStringLiteral("content"),
                       QStringLiteral("You are Vox, a voice dictation engine. On each user message, immediately "
                                      "follow the instructions and output ONLY the final dictated text with no "
                                      "commentary. Reply READY now."));
            QJsonObject envelope;
            envelope.insert(QStringLiteral("event"), QStringLiteral("user"));
            envelope.insert(QStringLiteral("message"), msg);
            m_agy->write(QJsonDocument(envelope).toJson(QJsonDocument::Compact) + "\n");
        }
        return;
    }

    if (event != QLatin1String("result"))
        return;

    const QJsonObject result = obj.value(QStringLiteral("result")).toObject();
    const QString status = result.value(QStringLiteral("status")).toString();
    const QString response = result.value(QStringLiteral("response")).toString();
    const QString errorText = result.value(QStringLiteral("error")).toString();

    if (m_state == State::Warming) {
        m_warmupTimer.stop();
        if (status == QLatin1String("SUCCESS")) {
            m_consecutiveStartFailures = 0;
            m_state = State::Ready;
            m_turns = 0;
            dispatchNext();
        } else {
            const QString msg = errorText.isEmpty() ? QStringLiteral("agy warmup failed.") : errorText;
            killAgy();
            failAllPending(msg);
            if (m_idleTimeoutMs > 0 && m_server.isListening() && m_pendingQueue.isEmpty())
                m_idleTimer.start();
        }
        return;
    }

    if (m_state == State::RunningRequest) {
        m_requestTimer.stop();
        if (m_activeClient) {
            if (status == QLatin1String("SUCCESS")) {
                QJsonObject reply{{QStringLiteral("ok"), true}, {QStringLiteral("text"), response}};
                QJsonObject usageObj = result.value(QStringLiteral("usage")).toObject();
                if (usageObj.isEmpty())
                    usageObj = obj.value(QStringLiteral("usage")).toObject();
                if (usageObj.isEmpty())
                    usageObj = result.value(QStringLiteral("token_usage")).toObject();
                if (usageObj.isEmpty())
                    usageObj = result.value(QStringLiteral("stats")).toObject();
                if (!usageObj.isEmpty())
                    reply.insert(QStringLiteral("usage"), usageObj);
                replyAndClose(m_activeClient, reply);
            } else {
                const QString msg = errorText.isEmpty() ? QStringLiteral("agy failed with status ") + status : errorText;
                replyAndClose(m_activeClient, {{QStringLiteral("ok"), false}, {QStringLiteral("error"), msg}});
            }
            m_activeClient.clear();
        }

        ++m_turns;
        if (m_turns >= m_maxTurns) {
            const QString nextModel = m_pendingQueue.isEmpty() ? m_currentModel : m_pendingQueue.first().model;
            recycleAgy(nextModel);
        } else {
            m_state = State::Ready;
            dispatchNext();
        }
    }
}

void AgyWorker::replyAndClose(QLocalSocket *socket, const QJsonObject &payload) {
    if (!socket || socket->state() != QLocalSocket::ConnectedState)
        return;
    socket->write(QJsonDocument(payload).toJson(QJsonDocument::Compact) + "\n");
    socket->flush();
    socket->disconnectFromServer();
}

void AgyWorker::failAllPending(const QString &error) {
    while (!m_pendingQueue.isEmpty()) {
        PendingRequest req = m_pendingQueue.dequeue();
        if (req.socket)
            replyAndClose(req.socket, {{QStringLiteral("ok"), false}, {QStringLiteral("error"), error}});
    }
}
