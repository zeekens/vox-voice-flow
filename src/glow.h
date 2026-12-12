#pragma once

#include <QElapsedTimer>
#include <QObject>
#include <QString>

class GlowController : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool reducedMotion READ reducedMotion NOTIFY phaseChanged)
    Q_PROPERTY(QString phase READ phase WRITE setPhase NOTIFY phaseChanged)
    Q_PROPERTY(QString modeName READ modeName WRITE setModeName NOTIFY modeNameChanged)
    Q_PROPERTY(QString message READ message WRITE setMessage NOTIFY messageChanged)
    Q_PROPERTY(double glowIntensity READ glowIntensity WRITE setGlowIntensity NOTIFY glowIntensityChanged)
    Q_PROPERTY(double glowInset READ glowInset WRITE setGlowInset NOTIFY glowInsetChanged)
    Q_PROPERTY(int glowTopMargin READ glowTopMargin NOTIFY glowMarginsChanged)
    Q_PROPERTY(int glowBottomMargin READ glowBottomMargin NOTIFY glowMarginsChanged)
    Q_PROPERTY(double glowCornerRadius READ glowCornerRadius WRITE setGlowCornerRadius NOTIFY glowCornerRadiusChanged)
    Q_PROPERTY(double glowBorderScale READ glowBorderScale WRITE setGlowBorderScale NOTIFY glowBorderScaleChanged)
    Q_PROPERTY(double glowOrbitSpeed READ glowOrbitSpeed WRITE setGlowOrbitSpeed NOTIFY glowOrbitSpeedChanged)
    Q_PROPERTY(int glowFadeMs READ glowFadeMs WRITE setGlowFadeMs NOTIFY glowFadeMsChanged)

public:
    explicit GlowController(const QString &initialPhase,
                            const QString &modeName = QStringLiteral("Clean Dictation"),
                            const QString &message = {},
                            double glowIntensity = 0.75,
                            double glowInset = 12.0,
                            double glowCornerRadius = 42.0,
                            double glowBorderScale = 0.60,
                            double glowOrbitSpeed = 0.30,
                            int glowFadeMs = 1000,
                            QObject *parent = nullptr);

    QString phase() const { return m_phase; }
    void setPhase(const QString &phase);

    bool reducedMotion() const;
    void setPreview(bool preview);
    void setVoiceLevel(double level);
    Q_INVOKABLE double voiceLevel(double age) const;

    QString modeName() const { return m_modeName; }
    void setModeName(const QString &modeName);

    QString message() const { return m_message; }
    void setMessage(const QString &message);

    double glowIntensity() const { return m_glowIntensity; }
    void setGlowIntensity(double intensity);

    double glowInset() const { return m_glowInset; }
    void setGlowInset(double inset);

    int glowTopMargin() const { return m_topMargin; }
    int glowBottomMargin() const { return m_bottomMargin; }
    void setGlowMargins(int top, int bottom);

    double glowCornerRadius() const { return m_glowCornerRadius; }
    void setGlowCornerRadius(double radius);

    double glowBorderScale() const { return m_glowBorderScale; }
    void setGlowBorderScale(double scale);

    double glowOrbitSpeed() const { return m_glowOrbitSpeed; }
    void setGlowOrbitSpeed(double speed);

    int glowFadeMs() const { return m_glowFadeMs; }
    void setGlowFadeMs(int fadeMs);

    Q_INVOKABLE void notifyFadeOutFinished();

signals:
    void phaseChanged();
    void modeNameChanged();
    void messageChanged();
    void glowIntensityChanged();
    void glowInsetChanged();
    void glowMarginsChanged();
    void glowCornerRadiusChanged();
    void glowBorderScaleChanged();
    void glowOrbitSpeedChanged();
    void glowFadeMsChanged();
    void fadeOutFinished();

private:
    QElapsedTimer m_lastLevel;
    double m_voiceLevel = 0.0;
    bool m_preview = false;
    QString m_phase;
    QString m_modeName;
    QString m_message;
    double m_glowIntensity = 0.75;
    double m_glowInset = 12.0;
    int m_topMargin = 0;
    int m_bottomMargin = 0;
    double m_glowCornerRadius = 42.0;
    double m_glowBorderScale = 0.60;
    double m_glowOrbitSpeed = 0.30;
    int m_glowFadeMs = 1000;
};

int runGlowOverlay(int argc, char *argv[]);
