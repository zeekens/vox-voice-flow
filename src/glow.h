#pragma once

#include <QObject>
#include <QString>

class GlowController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString phase READ phase WRITE setPhase NOTIFY phaseChanged)
    Q_PROPERTY(QString modeName READ modeName WRITE setModeName NOTIFY modeNameChanged)
    Q_PROPERTY(bool previewBackdrop READ previewBackdrop CONSTANT)

public:
    explicit GlowController(const QString &initialPhase,
                            const QString &modeName = QStringLiteral("Clean Dictation"),
                            bool previewBackdrop = false, QObject *parent = nullptr);

    QString phase() const { return m_phase; }
    void setPhase(const QString &phase);

    QString modeName() const { return m_modeName; }
    void setModeName(const QString &modeName);

    bool previewBackdrop() const { return m_previewBackdrop; }

    Q_INVOKABLE void notifyFadeOutFinished();

signals:
    void phaseChanged();
    void modeNameChanged();
    void fadeOutFinished();

private:
    QString m_phase;
    QString m_modeName;
    bool m_previewBackdrop = false;
};

int runGlowOverlay(int argc, char *argv[]);
