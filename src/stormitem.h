#pragma once

#include <QtGlobal>
#ifdef Q_OS_WIN
#include <QQuickItem>
using StormItemBase = QQuickItem;
#else
#include <QQuickFramebufferObject>
using StormItemBase = QQuickFramebufferObject;
#endif

// GPU-rendered fullscreen storm border and integrated cumulonimbus cloud overlay.
class StormItem : public StormItemBase {
    Q_OBJECT
    Q_PROPERTY(float elapsedTime READ elapsedTime WRITE setElapsedTime NOTIFY elapsedTimeChanged)
    Q_PROPERTY(float phaseMix READ phaseMix WRITE setPhaseMix NOTIFY phaseMixChanged)
    Q_PROPERTY(float intensity READ intensity WRITE setIntensity NOTIFY intensityChanged)
    Q_PROPERTY(float lightningStrength READ lightningStrength WRITE setLightningStrength NOTIFY lightningStrengthChanged)
    Q_PROPERTY(float cloudExpand READ cloudExpand WRITE setCloudExpand NOTIFY cloudExpandChanged)
    Q_PROPERTY(float borderEnergy READ borderEnergy WRITE setBorderEnergy NOTIFY borderEnergyChanged)
    Q_PROPERTY(float errorMix READ errorMix WRITE setErrorMix NOTIFY errorMixChanged)
    Q_PROPERTY(bool previewBackdrop READ previewBackdrop WRITE setPreviewBackdrop NOTIFY previewBackdropChanged)
    Q_PROPERTY(float inset READ inset WRITE setInset NOTIFY insetChanged)
    Q_PROPERTY(float cornerRadius READ cornerRadius WRITE setCornerRadius NOTIFY cornerRadiusChanged)
    Q_PROPERTY(float borderScale READ borderScale WRITE setBorderScale NOTIFY borderScaleChanged)
    Q_PROPERTY(float orbitAngle READ orbitAngle WRITE setOrbitAngle NOTIFY orbitAngleChanged)
    Q_PROPERTY(float connectMix READ connectMix WRITE setConnectMix NOTIFY connectMixChanged)

public:
    explicit StormItem(QQuickItem *parent = nullptr);

#ifndef Q_OS_WIN
    Renderer *createRenderer() const override;
#endif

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

    float inset() const { return m_inset; }
    void setInset(float inset);

    float cornerRadius() const { return m_cornerRadius; }
    void setCornerRadius(float cornerRadius);

    float borderScale() const { return m_borderScale; }
    void setBorderScale(float borderScale);

    float orbitAngle() const { return m_orbitAngle; }
    void setOrbitAngle(float orbitAngle);

    float connectMix() const { return m_connectMix; }
    void setConnectMix(float connectMix);

signals:
    void elapsedTimeChanged();
    void phaseMixChanged();
    void intensityChanged();
    void lightningStrengthChanged();
    void cloudExpandChanged();
    void borderEnergyChanged();
    void errorMixChanged();
    void previewBackdropChanged();
    void insetChanged();
    void cornerRadiusChanged();
    void borderScaleChanged();
    void orbitAngleChanged();
    void connectMixChanged();

private:
    float m_elapsedTime = 0.0f;
    float m_phaseMix = 0.0f;
    float m_intensity = 1.0f;
    float m_lightningStrength = 0.75f;
    float m_cloudExpand = 0.0f;
    float m_borderEnergy = 1.0f;
    float m_errorMix = 0.0f;
    bool m_previewBackdrop = false;
    float m_inset = 12.0f;
    float m_cornerRadius = 42.0f;
    float m_borderScale = 0.60f;
    float m_orbitAngle = 0.0f;
    float m_connectMix = 0.0f;
};
