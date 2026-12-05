#pragma once

#include <QQuickFramebufferObject>

// GPU-rendered fullscreen storm border and integrated cumulonimbus cloud overlay.
class StormItem : public QQuickFramebufferObject {
    Q_OBJECT
    Q_PROPERTY(float elapsedTime READ elapsedTime WRITE setElapsedTime NOTIFY elapsedTimeChanged)
    Q_PROPERTY(float phaseMix READ phaseMix WRITE setPhaseMix NOTIFY phaseMixChanged)
    Q_PROPERTY(float intensity READ intensity WRITE setIntensity NOTIFY intensityChanged)
    Q_PROPERTY(bool previewBackdrop READ previewBackdrop WRITE setPreviewBackdrop NOTIFY previewBackdropChanged)

public:
    explicit StormItem(QQuickItem *parent = nullptr);

    Renderer *createRenderer() const override;

    float elapsedTime() const { return m_elapsedTime; }
    void setElapsedTime(float elapsedTime);

    float phaseMix() const { return m_phaseMix; }
    void setPhaseMix(float phaseMix);

    float intensity() const { return m_intensity; }
    void setIntensity(float intensity);

    bool previewBackdrop() const { return m_previewBackdrop; }
    void setPreviewBackdrop(bool previewBackdrop);

signals:
    void elapsedTimeChanged();
    void phaseMixChanged();
    void intensityChanged();
    void previewBackdropChanged();

private:
    float m_elapsedTime = 0.0f;
    float m_phaseMix = 0.0f;
    float m_intensity = 1.0f;
    bool m_previewBackdrop = false;
};
