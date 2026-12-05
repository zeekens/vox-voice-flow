#pragma once

#include <QQuickFramebufferObject>

// GPU-rendered fullscreen storm border and integrated cumulonimbus cloud overlay.
class StormItem : public QQuickFramebufferObject {
    Q_OBJECT
    Q_PROPERTY(float elapsedTime READ elapsedTime WRITE setElapsedTime NOTIFY elapsedTimeChanged)
    Q_PROPERTY(float phaseMix READ phaseMix WRITE setPhaseMix NOTIFY phaseMixChanged)
    Q_PROPERTY(float intensity READ intensity WRITE setIntensity NOTIFY intensityChanged)
    Q_PROPERTY(float lightningStrength READ lightningStrength WRITE setLightningStrength NOTIFY lightningStrengthChanged)
    Q_PROPERTY(float cloudExpand READ cloudExpand WRITE setCloudExpand NOTIFY cloudExpandChanged)
    Q_PROPERTY(float borderEnergy READ borderEnergy WRITE setBorderEnergy NOTIFY borderEnergyChanged)
    Q_PROPERTY(float errorMix READ errorMix WRITE setErrorMix NOTIFY errorMixChanged)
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

    float lightningStrength() const { return m_lightningStrength; }
    void setLightningStrength(float lightningStrength);

    float cloudExpand() const { return m_cloudExpand; }
    void setCloudExpand(float cloudExpand);

    float borderEnergy() const { return m_borderEnergy; }
    void setBorderEnergy(float borderEnergy);

    float errorMix() const { return m_errorMix; }
    void setErrorMix(float errorMix);

    bool previewBackdrop() const { return m_previewBackdrop; }
    void setPreviewBackdrop(bool previewBackdrop);

signals:
    void elapsedTimeChanged();
    void phaseMixChanged();
    void intensityChanged();
    void lightningStrengthChanged();
    void cloudExpandChanged();
    void borderEnergyChanged();
    void errorMixChanged();
    void previewBackdropChanged();

private:
    float m_elapsedTime = 0.0f;
    float m_phaseMix = 0.0f;
    float m_intensity = 1.0f;
    float m_lightningStrength = 0.75f;
    float m_cloudExpand = 0.0f;
    float m_borderEnergy = 1.0f;
    float m_errorMix = 0.0f;
    bool m_previewBackdrop = false;
};
