#include "stormitem.h"

#include <QOpenGLBuffer>
#include <QOpenGLFramebufferObject>
#include <QOpenGLFramebufferObjectFormat>
#include <QOpenGLFunctions>
#include <QOpenGLShaderProgram>
#include <QOpenGLVertexArrayObject>
#include <QQuickOpenGLUtils>
#include <QQuickWindow>
#include <QtGlobal>

namespace {

constexpr const char *kVertexShaderSource = R"GLSL(
#version 330 core
layout(location = 0) in vec2 a_pos;
out vec2 v_uv;

void main() {
    v_uv = a_pos * 0.5 + 0.5;
    gl_Position = vec4(a_pos, 0.0, 1.0);
}
)GLSL";

constexpr const char *kFragmentShaderSource = R"GLSL(
#version 330 core
in vec2 v_uv;
out vec4 fragColor;

uniform vec2 u_resolution;
uniform float u_dpr;
uniform float u_time;
uniform float u_phase;
uniform float u_intensity;
uniform float u_previewBackdrop;

// Rotated 2D quintic gradient noise + FBM (no axis-aligned grid artifacts or sine loops).
vec2 hashGrad(vec2 p) {
    p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
    float ang = fract(sin(dot(p, vec2(12.9898, 78.233))) * 43758.5453123) * 6.28318530718;
    return vec2(cos(ang), sin(ang));
}

float gnoise(vec2 p) {
    vec2 i = floor(p);
    vec2 f = fract(p);
    vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float n00 = dot(hashGrad(i + vec2(0.0, 0.0)), f - vec2(0.0, 0.0));
    float n10 = dot(hashGrad(i + vec2(1.0, 0.0)), f - vec2(1.0, 0.0));
    float n01 = dot(hashGrad(i + vec2(0.0, 1.0)), f - vec2(0.0, 1.0));
    float n11 = dot(hashGrad(i + vec2(1.0, 1.0)), f - vec2(1.0, 1.0));

    return mix(mix(n00, n10, u.x), mix(n01, n11, u.x), u.y) * 1.41421356;
}

const mat2 kOctaveRot = mat2(0.80, -0.60, 0.60, 0.80);

float fbm3(vec2 p) {
    float v = 0.0;
    float a = 0.52;
    for (int i = 0; i < 3; ++i) {
        v += a * gnoise(p);
        p = kOctaveRot * p * 2.04 + vec2(11.3, 7.1);
        a *= 0.5;
    }
    return v;
}

float fbm4(vec2 p) {
    float v = 0.0;
    float a = 0.52;
    for (int i = 0; i < 4; ++i) {
        v += a * gnoise(p);
        p = kOctaveRot * p * 2.03 + vec2(17.7, 9.2);
        a *= 0.5;
    }
    return v;
}

float fbm5(vec2 p) {
    float v = 0.0;
    float a = 0.52;
    for (int i = 0; i < 5; ++i) {
        v += a * gnoise(p);
        p = kOctaveRot * p * 2.02 + vec2(23.1, 13.7);
        a *= 0.5;
    }
    return v;
}

float fbm6(vec2 p) {
    float v = 0.0;
    float a = 0.52;
    for (int i = 0; i < 6; ++i) {
        v += a * gnoise(p);
        p = kOctaveRot * p * 2.02 + vec2(31.4, 19.8);
        a *= 0.5;
    }
    return v;
}

float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

float sdEllipsePx(vec2 p, vec2 c, vec2 r) {
    vec2 q = (p - c) / r;
    float k0 = length(q);
    float k1 = length(q / r);
    return k0 * (k0 - 1.0) / max(k1, 1e-5);
}

float sdRoundedBox(vec2 p, vec2 b, float r) {
    vec2 q = abs(p) - b + vec2(r);
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

void main() {
    vec2 logicalSize = u_resolution / max(u_dpr, 1.0);
    // Flip Y so px.y == 0 is the TOP edge of the screen and px.x == width * 0.5 is top center.
    vec2 px = vec2(v_uv.x, 1.0 - v_uv.y) * logicalSize;

    // 1. Unified SDF: generous rounded aperture fused smoothly into the top cumulonimbus cloud.
    float inset = 22.0;
    float cornerR = min(98.0, min(logicalSize.x, logicalSize.y) * 0.18);
    float dAperture = -sdRoundedBox(px - logicalSize * 0.5, max(logicalSize * 0.5 - vec2(inset), vec2(24.0)), cornerR);

    // Outer screen margin distance (always >= 0 inside screen; used to feather outer edge cleanly).
    float edgeDist = min(min(px.x, logicalSize.x - px.x), min(px.y, logicalSize.y - px.y));
    float outerFeather = smoothstep(0.0, 14.0, edgeDist);

    vec2 cp = vec2(px.x - logicalSize.x * 0.5, px.y);
    float dCloud = sdEllipsePx(cp, vec2(0.0, 26.0), vec2(158.0, 56.0));
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-120.0, 16.0), vec2(104.0, 46.0)), 38.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(120.0, 16.0), vec2(104.0, 46.0)), 38.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-208.0, 4.0), vec2(74.0, 34.0)), 32.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(208.0, 4.0), vec2(74.0, 34.0)), 32.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-58.0, 40.0), vec2(84.0, 42.0)), 32.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(62.0, 38.0), vec2(88.0, 44.0)), 32.0);

    float dBase = smin(dAperture, dCloud, 56.0);

    // Fast interior early-out (>85% of inner workspace stays crisp and zero-cost).
    if (dBase > 155.0 && u_previewBackdrop < 0.5) {
        fragColor = vec4(0.0);
        return;
    }

    float speed = mix(0.85, 1.65, u_phase);
    float t = u_time * speed;
    vec2 q = px * 0.0042;

    // 2. Volumetric cumulonimbus storm cloud & soft edge mist.
    float cloudNoise = fbm4(px * 0.0115 + vec2(t * 0.07, -t * 0.04));
    float cloudDetail = fbm3(px * 0.026 - vec2(t * 0.11, t * 0.03));
    float dCloudOrganic = dCloud + cloudNoise * 24.0 + cloudDetail * 8.0;

    float cloudAlpha = smoothstep(32.0, -24.0, dCloudOrganic) * 0.92;
    float edgeMist = smoothstep(42.0, -14.0, dBase + cloudNoise * 16.0) * 0.28 * outerFeather;
    float mistAlpha = max(cloudAlpha, edgeMist);

    float topFactor = exp(-pow(cp.x / 270.0, 2.0)) * smoothstep(140.0, -10.0, px.y);
    float billowShade = clamp(0.5 + 0.5 * cloudNoise, 0.0, 1.0);
    float puffSculpt = smoothstep(0.25, 0.85, clamp(0.5 + 0.5 * (cloudNoise * 0.7 + cloudDetail * 0.4), 0.0, 1.0));

    // Internal backlit sheet-lightning pulses churning inside thundercloud puffs.
    float flashA = pow(clamp(0.5 + 0.5 * fbm3(vec2(t * 0.45 + 1.3, px.x * 0.0055)), 0.0, 1.0), 3.6);
    float flashB = pow(clamp(0.5 + 0.5 * fbm3(vec2(-t * 0.36 + 4.7, px.x * 0.005)), 0.0, 1.0), 4.0);
    float inCloud = smoothstep(26.0, -18.0, dCloudOrganic);
    float cloudFlash = (flashA * 0.72 + flashB * 0.55) * inCloud;

    // Luminous lower silver-purple lining hugging the puffy underside of the cloud.
    float cloudBellyGlow = exp(-pow(dCloudOrganic * 0.055, 2.0)) * (0.28 + 0.42 * flashA);

    // 3. Saturated cyberpunk purple & electric blue palette (vivid hyper-cyan / violet when transcribing).
    vec3 purpleDeep = mix(vec3(0.42, 0.10, 0.86), vec3(0.54, 0.18, 0.96), u_phase);
    vec3 purpleHot = mix(vec3(0.80, 0.34, 1.0), vec3(0.88, 0.48, 1.0), u_phase);
    vec3 blueDeep = mix(vec3(0.08, 0.38, 0.96), vec3(0.00, 0.78, 1.0), u_phase);
    vec3 blueHot = mix(vec3(0.20, 0.74, 1.0), vec3(0.36, 0.94, 1.0), u_phase);
    vec3 arcCore = vec3(0.95, 0.92, 1.0);

    vec3 cloudBase = mix(vec3(0.052, 0.036, 0.125), vec3(0.145, 0.095, 0.305), puffSculpt);
    vec3 cloudRim = mix(purpleDeep, blueDeep, clamp(0.45 + 0.35 * billowShade, 0.0, 1.0)) * 0.22;
    vec3 cloudColor = (cloudBase + cloudRim * inCloud) * mistAlpha
                      + purpleDeep * (cloudFlash * 0.52 + cloudBellyGlow * 0.36)
                      + blueDeep * (flashB * 0.34 * inCloud);

    // 4. Organic fractal lightning bolts (distinct thick purple & blue plasma arcs, zero sine loops).
    vec2 w1 = vec2(
        fbm4(q * 1.35 + vec2(t * 0.12, -t * 0.08)),
        fbm4(q * 1.35 + vec2(5.2 - t * 0.10, 1.8 + t * 0.11))
    );
    float e1 = fbm6(q * 2.65 + w1 * 1.15 + vec2(t * 0.15, -t * 0.10));
    float dBoltA = abs((dBase - 14.0) / 30.0 + e1 * 1.32);

    vec2 w2 = vec2(
        fbm4(q * 1.50 + vec2(-t * 0.11 + 9.4, t * 0.09 + 3.1)),
        fbm4(q * 1.50 + vec2(2.7 + t * 0.13, -t * 0.09 + 7.6))
    );
    float e2 = fbm6(q * 2.95 + w2 * 1.18 + vec2(-t * 0.17, t * 0.12));
    float dBoltB = abs((dBase - 20.0) / 32.0 + e2 * 1.36);

    // Slow rolling atmospheric surge envelopes so brightness rolls lazily instead of saturating everywhere.
    float surgeNoiseA = fbm3(q * 0.58 + vec2(t * 0.10, -t * 0.06));
    float surgeNoiseB = fbm3(q * 0.62 + vec2(-t * 0.08 + 4.2, t * 0.09 + 6.1));
    float envelopeA = smoothstep(-0.14, 0.34, surgeNoiseA) * 0.85 + 0.12;
    float envelopeB = smoothstep(-0.12, 0.36, surgeNoiseB) * 0.85 + 0.10;
    float cloudBoost = 1.0 + 0.45 * topFactor;

    float rimMask = smoothstep(-14.0, 8.0, dBase) * smoothstep(92.0, 14.0, dBase) * mix(outerFeather, 1.0, topFactor * 0.85);

    // Rich saturated color in sheath + fuzzy FBM corona; crisp incandescent center spine.
    float aCore = exp(-dBoltA * 24.0);
    float aSheath = exp(-dBoltA * 6.8);
    float aCorona = exp(-dBoltA * 2.4) * (0.55 + 0.45 * billowShade);
    float energyA = (aSheath * 0.92 + aCorona * 0.46) * rimMask * envelopeA * cloudBoost;

    float bCore = exp(-dBoltB * 24.0);
    float bSheath = exp(-dBoltB * 6.6);
    float bCorona = exp(-dBoltB * 2.35) * (0.55 + 0.45 * clamp(0.5 - 0.5 * cloudNoise, 0.0, 1.0));
    float energyB = (bSheath * 0.88 + bCorona * 0.44) * rimMask * envelopeB * cloudBoost;

    // 5. Organic forked tendrils arcing downward from the storm cloud & active surges.
    vec2 wb = vec2(
        fbm4(q * 2.2 + vec2(t * 0.14 + 3.4, -t * 0.12)),
        fbm4(q * 2.2 + vec2(-t * 0.11 + 8.1, t * 0.13 + 2.9))
    );
    float ridge1 = abs(fbm5(q * 4.2 + wb * 1.30 + vec2(t * 0.18, 1.5)));
    float ridge2 = abs(fbm5(q * 4.9 - wb * 1.20 + vec2(6.3, -t * 0.16)));

    float branchZone = smoothstep(4.0, 22.0, dBase) * smoothstep(104.0, 24.0, dBase) * outerFeather;
    float branchActivity = clamp(max(envelopeA, envelopeB) * 0.65 + topFactor * 0.85, 0.0, 1.25);
    float forkA = (exp(-ridge1 * 30.0) * 0.95 + exp(-ridge1 * 9.0) * 0.36) * branchZone * branchActivity;
    float forkB = (exp(-ridge2 * 32.0) * 0.90 + exp(-ridge2 * 9.5) * 0.34) * branchZone * branchActivity;

    // Soft atmospheric purple/blue mist hugging the rounded frame & cloud belly.
    float fuzzyBorderBloom = exp(-pow(max(dBase - 12.0, 0.0) / 38.0, 2.0))
                             * smoothstep(-16.0, 6.0, dBase)
                             * outerFeather
                             * (0.14 + 0.14 * max(envelopeA, envelopeB))
                             * (0.65 + 0.35 * billowShade);

    vec3 plasmaLight = vec3(0.0);
    plasmaLight += mix(purpleDeep, purpleHot, clamp(aSheath, 0.0, 1.0)) * energyA;
    plasmaLight += mix(blueDeep, blueHot, clamp(bSheath, 0.0, 1.0)) * energyB;
    plasmaLight += mix(purpleHot, arcCore, clamp(forkA * 0.7, 0.0, 1.0)) * forkA * 0.78;
    plasmaLight += mix(blueHot, arcCore, clamp(forkB * 0.7, 0.0, 1.0)) * forkB * 0.74;
    plasmaLight += arcCore * clamp(aCore * envelopeA + bCore * envelopeB + (forkA + forkB) * 0.25, 0.0, 1.2) * 0.42 * rimMask;
    plasmaLight += mix(purpleDeep, blueDeep, clamp(0.5 + 0.5 * surgeNoiseB, 0.0, 1.0)) * fuzzyBorderBloom;

    float coreOverlap = clamp(aCore * bCore * 2.4, 0.0, 1.0) * rimMask * envelopeA * envelopeB;
    plasmaLight += arcCore * coreOverlap * 0.95;

    float plasmaAlpha = clamp(
        (energyA + energyB) * 0.70 + (forkA + forkB) * 0.52 + fuzzyBorderBloom * 0.68 + cloudBellyGlow * 0.25,
        0.0, 1.0
    );

    if (u_previewBackdrop > 0.5) {
        vec3 bg = vec3(0.024, 0.030, 0.055);
        vec3 composite = bg * (1.0 - mistAlpha * u_intensity) + (cloudColor + plasmaLight) * u_intensity;
        fragColor = vec4(composite, 1.0);
        return;
    }

    float outAlpha = clamp(mistAlpha + plasmaAlpha * (1.0 - mistAlpha * 0.60), 0.0, 1.0) * u_intensity;
    vec3 outRgb = (cloudColor + plasmaLight) * u_intensity;
    // Clamp strictly for valid premultiplied Wayland alpha blending without dark halos.
    outRgb = min(outRgb, vec3(outAlpha));
    fragColor = vec4(outRgb, outAlpha);
}
)GLSL";

class StormRenderer : public QQuickFramebufferObject::Renderer, protected QOpenGLFunctions {
public:
    ~StormRenderer() override {
        m_vbo.destroy();
        m_vao.destroy();
    }

    QOpenGLFramebufferObject *createFramebufferObject(const QSize &size) override {
        QOpenGLFramebufferObjectFormat fmt;
        fmt.setAttachment(QOpenGLFramebufferObject::NoAttachment);
        fmt.setInternalTextureFormat(GL_RGBA8);
        return new QOpenGLFramebufferObject(size, fmt);
    }

    void synchronize(QQuickFramebufferObject *item) override {
        auto *storm = static_cast<StormItem *>(item);
        m_elapsedTime = storm->elapsedTime();
        m_phaseMix = storm->phaseMix();
        m_intensity = storm->intensity();
        m_previewBackdrop = storm->previewBackdrop();
        if (QQuickWindow *win = storm->window())
            m_dpr = static_cast<float>(qMax(1.0, win->effectiveDevicePixelRatio()));
    }

    void render() override {
        if (!m_initialized) {
            initializeOpenGLFunctions();
            m_initialized = initGl();
        }
        if (!m_initialized) {
            QQuickOpenGLUtils::resetOpenGLState();
            return;
        }

        const QSize fboSize = framebufferObject()->size();
        glViewport(0, 0, fboSize.width(), fboSize.height());
        glDisable(GL_DEPTH_TEST);
        glDisable(GL_STENCIL_TEST);
        glDisable(GL_BLEND);
        glClearColor(0.0f, 0.0f, 0.0f, 0.0f);
        glClear(GL_COLOR_BUFFER_BIT);

        m_program.bind();
        m_program.setUniformValue("u_resolution",
                                  QVector2D(static_cast<float>(fboSize.width()),
                                            static_cast<float>(fboSize.height())));
        m_program.setUniformValue("u_dpr", m_dpr);
        m_program.setUniformValue("u_time", m_elapsedTime);
        m_program.setUniformValue("u_phase", m_phaseMix);
        m_program.setUniformValue("u_intensity", m_intensity);
        m_program.setUniformValue("u_previewBackdrop", m_previewBackdrop ? 1.0f : 0.0f);

        m_vao.bind();
        glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
        m_vao.release();
        m_program.release();

        QQuickOpenGLUtils::resetOpenGLState();
    }

private:
    bool initGl() {
        if (!m_program.addShaderFromSourceCode(QOpenGLShader::Vertex, kVertexShaderSource)) {
            qWarning("StormItem vertex shader failed: %s", qPrintable(m_program.log()));
            return false;
        }
        if (!m_program.addShaderFromSourceCode(QOpenGLShader::Fragment, kFragmentShaderSource)) {
            qWarning("StormItem fragment shader failed: %s", qPrintable(m_program.log()));
            return false;
        }
        if (!m_program.link()) {
            qWarning("StormItem shader link failed: %s", qPrintable(m_program.log()));
            return false;
        }

        static constexpr float kQuadVertices[] = {
            -1.0f, -1.0f,
             1.0f, -1.0f,
            -1.0f,  1.0f,
             1.0f,  1.0f,
        };

        if (!m_vao.create()) {
            qWarning("StormItem failed to create VAO");
            return false;
        }
        m_vao.bind();
        if (!m_vbo.create()) {
            qWarning("StormItem failed to create VBO");
            m_vao.release();
            return false;
        }
        m_vbo.bind();
        m_vbo.allocate(kQuadVertices, sizeof(kQuadVertices));

        m_program.bind();
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), nullptr);
        m_program.release();
        m_vbo.release();
        m_vao.release();
        return true;
    }

    bool m_initialized = false;
    QOpenGLShaderProgram m_program;
    QOpenGLVertexArrayObject m_vao;
    QOpenGLBuffer m_vbo{QOpenGLBuffer::VertexBuffer};

    float m_elapsedTime = 0.0f;
    float m_phaseMix = 0.0f;
    float m_intensity = 1.0f;
    float m_dpr = 1.0f;
    bool m_previewBackdrop = false;
};

} // namespace

StormItem::StormItem(QQuickItem *parent) : QQuickFramebufferObject(parent) {
    setMirrorVertically(true);
    setFlag(ItemHasContents, true);
}

QQuickFramebufferObject::Renderer *StormItem::createRenderer() const {
    return new StormRenderer();
}

void StormItem::setElapsedTime(float elapsedTime) {
    if (qFuzzyCompare(1.0f + m_elapsedTime, 1.0f + elapsedTime))
        return;
    m_elapsedTime = elapsedTime;
    emit elapsedTimeChanged();
    update();
}

void StormItem::setPhaseMix(float phaseMix) {
    if (qFuzzyCompare(1.0f + m_phaseMix, 1.0f + phaseMix))
        return;
    m_phaseMix = phaseMix;
    emit phaseMixChanged();
    update();
}

void StormItem::setIntensity(float intensity) {
    if (qFuzzyCompare(1.0f + m_intensity, 1.0f + intensity))
        return;
    m_intensity = intensity;
    emit intensityChanged();
    update();
}

void StormItem::setPreviewBackdrop(bool previewBackdrop) {
    if (m_previewBackdrop == previewBackdrop)
        return;
    m_previewBackdrop = previewBackdrop;
    emit previewBackdropChanged();
    update();
}
