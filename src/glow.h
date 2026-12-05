#pragma once

#include <QObject>
#include <QString>

class GlowController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString phase READ phase WRITE setPhase NOTIFY phaseChanged)
    Q_PROPERTY(QString modeName READ modeName WRITE setModeName NOTIFY modeNameChanged)
    Q_PROPERTY(QString message READ message WRITE setMessage NOTIFY messageChanged)
    Q_PROPERTY(double glowIntensity READ glowIntensity WRITE setGlowIntensity NOTIFY glowIntensityChanged)
    Q_PROPERTY(qint64 tokens READ tokens WRITE setTokens NOTIFY tokensChanged)
    Q_PROPERTY(bool previewBackdrop READ previewBackdrop CONSTANT)

public:
    explicit GlowController(const QString &initialPhase,
                            const QString &modeName = QStringLiteral("Clean Dictation"),
                            const QString &message = {},
                            double glowIntensity = 0.75,
                            qint64 tokens = 0,
                            bool previewBackdrop = false,
                            QObject *parent = nullptr);

    QString phase() const { return m_phase; }
    void setPhase(const QString &phase);

    QString modeName() const { return m_modeName; }
    void setModeName(const QString &modeName);

    QString message() const { return m_message; }
    void setMessage(const QString &message);

    double glowIntensity() const { return m_glowIntensity; }
    void setGlowIntensity(double intensity);

    qint64 tokens() const { return m_tokens; }
    void setTokens(qint64 tokens);

    bool previewBackdrop() const { return m_previewBackdrop; }

    Q_INVOKABLE void notifyFadeOutFinished();

signals:
    void phaseChanged();
    void modeNameChanged();
    void messageChanged();
    void glowIntensityChanged();
    void tokensChanged();
    void fadeOutFinished();

private:
    QString m_phase;
    QString m_modeName;
    QString m_message;
    double m_glowIntensity = 0.75;
    qint64 m_tokens = 0;
    bool m_previewBackdrop = false;
};

int runGlowOverlay(int argc, char *argv[]);
