#pragma once

#include <QObject>
#include <QString>

class GlowController : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString phase READ phase WRITE setPhase NOTIFY phaseChanged)
    Q_PROPERTY(bool previewBackdrop READ previewBackdrop CONSTANT)

public:
    explicit GlowController(const QString &initialPhase, bool previewBackdrop = false, QObject *parent = nullptr);

    QString phase() const { return m_phase; }
    void setPhase(const QString &phase);
    bool previewBackdrop() const { return m_previewBackdrop; }

    Q_INVOKABLE void notifyFadeOutFinished();

signals:
    void phaseChanged();
    void fadeOutFinished();

private:
    QString m_phase;
    bool m_previewBackdrop = false;
};

int runGlowOverlay(int argc, char *argv[]);
