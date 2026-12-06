#pragma once

#include <QLocalServer>
#include <QLocalSocket>
#include <QObject>
#include <QPointer>
#include <QProcess>
#include <QQueue>
#include <QTimer>

// Keeps a warm `agy --input-format stream-json --output-format stream-json`
// session alive across dictations so system prompt tokens stay cached and
// cold startup is eliminated. Automatically recycles after maxTurns and exits
// after idleTimeoutMs of inactivity.
class AgyWorker : public QObject {
    Q_OBJECT

public:
    explicit AgyWorker(const QString &socketPath, const QString &runtimeDir,
                       const QString &agyBin = QStringLiteral("agy"), int maxTurns = 8,
                       int idleTimeoutMs = 300000, QObject *parent = nullptr);
    ~AgyWorker() override;

    bool start(const QString &initialModel = {});
    void stop();

    bool isListening() const { return m_server.isListening(); }
    bool isReady() const { return m_state == State::Ready; }
    int turnsCompleted() const { return m_turns; }

signals:
    void idleShutdown();

private:
    enum class State {
        Idle,
        Starting,
        Warming,
        Ready,
        RunningRequest,
    };

    struct PendingRequest {
        QPointer<QLocalSocket> socket;
        QString model;
        QString prompt;
    };

    void handleNewConnection();
    void handleClientLine(QLocalSocket *socket, const QByteArray &line);
    void spawnAgy(const QString &model);
    void killAgy();
    void recycleAgy(const QString &nextModel);
    void dispatchNext();
    void handleAgyStdout();
    void handleAgyLine(const QByteArray &line);
    void replyAndClose(QLocalSocket *socket, const QJsonObject &payload);
    void failAllPending(const QString &error);

    QString m_socketPath;
    QString m_runtimeDir;
    QString m_agyBin;
    int m_maxTurns;
    int m_idleTimeoutMs;

    QLocalServer m_server;
    QProcess *m_agy = nullptr;
    QByteArray m_stdoutBuf;
    QByteArray m_stderrBuf;
    State m_state = State::Idle;
    QString m_currentModel;
    int m_turns = 0;
    int m_consecutiveStartFailures = 0;

    QPointer<QLocalSocket> m_activeClient;
    QQueue<PendingRequest> m_pendingQueue;

    QTimer m_idleTimer;
    QTimer m_warmupTimer;
    QTimer m_requestTimer;
};
