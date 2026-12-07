#version 440

layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;

layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 u_resolution;
    float u_dpr;
    float u_time;
    float u_phase;
    float u_intensity;
    float u_lightningStrength;
    float u_cloudExpand;
    float u_borderEnergy;
    float u_errorMix;
    float u_previewBackdrop;
    float u_inset;
    float u_cornerRadius;
    float u_borderScale;
    float u_orbitAngle;
    float u_connectMix;
};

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
    // On QRhi/D3D11 ShaderEffect, qt_TexCoord0.y == 0 is already the TOP edge.
    vec2 px = vec2(qt_TexCoord0.x, qt_TexCoord0.y) * logicalSize;

    // 1. Unified SDF: rounded screen aperture fused into a top storm cloud.
    float inset = clamp(u_inset, 0.0, 60.0);
    float cornerR = min(clamp(u_cornerRadius, 0.0, 140.0), min(logicalSize.x, logicalSize.y) * 0.25);
    float bs = clamp(u_borderScale, 0.25, 1.50);
    float dAperture = -sdRoundedBox(px - logicalSize * 0.5, max(logicalSize * 0.5 - vec2(inset), vec2(24.0)), cornerR);

    float edgeDist = min(min(px.x, logicalSize.x - px.x), min(px.y, logicalSize.y - px.y));
    float outerFeather = smoothstep(0.0, max(4.0, 12.0 * bs), edgeDist);

    vec2 cp = vec2(px.x - logicalSize.x * 0.5, px.y);
    float cw = mix(1.0, 1.50, u_cloudExpand);
    float ch = mix(0.0, 22.0, u_cloudExpand);

    // Upper bridge lobes pour seamlessly from the top edge down into a smooth, wide cloud sweep.
    float dCloud = sdEllipsePx(cp, vec2(0.0, 32.0), vec2(138.0 * cw, 28.0));
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(0.0, 64.0 + ch * 0.55), vec2(158.0 * cw, 32.0 + ch * 0.35)), 34.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-118.0 * cw, 56.0 + ch * 0.35), vec2(82.0 * cw, 29.0 + ch * 0.30)), 32.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(118.0 * cw, 56.0 + ch * 0.35), vec2(82.0 * cw, 29.0 + ch * 0.30)), 32.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-178.0 * cw, 22.0), vec2(68.0 * cw, 26.0)), 30.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(178.0 * cw, 22.0), vec2(68.0 * cw, 26.0)), 30.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(-74.0 * cw, 68.0 + ch * 0.80), vec2(78.0 * cw, 26.0 + ch * 0.25)), 30.0);
    dCloud = smin(dCloud, sdEllipsePx(cp, vec2(74.0 * cw, 68.0 + ch * 0.80), vec2(78.0 * cw, 26.0 + ch * 0.25)), 30.0);

    float dBase = smin(dAperture, dCloud, 38.0);

    // Secondary top contour hugging the upper rim so lightning flows both above and below the HUD.
    float dNotchBar = sdRoundedBox(vec2(cp.x, px.y - 14.0), vec2(150.0 * cw, 18.0), 14.0);
    float dTopPath = smin(dAperture, dNotchBar, 20.0);
    float topArchMask = smoothstep(2.0, 14.0, dTopPath - dBase);

    // Fast interior early-out (>85% of inner workspace stays crisp and zero-cost).
    if (dBase > max(120.0, 165.0 * bs) && u_previewBackdrop < 0.5) {
        fragColor = vec4(0.0);
        return;
    }

    float t = u_time;
    vec2 q = px * 0.0042;
    float boltPower = clamp(u_lightningStrength, 0.05, 1.2) * clamp(u_borderEnergy, 0.0, 1.0);
    float cloudPower = max(0.32, boltPower);

    // 2. Volumetric dark cumulonimbus storm cloud & subtle edge mist.
    float cloudNoise = fbm4(px * 0.0115 + vec2(t * 0.07, -t * 0.04));
    float cloudDetail = fbm3(px * 0.026 - vec2(t * 0.11, t * 0.03));
    float dCloudOrganic = dCloud + cloudNoise * 16.0 + cloudDetail * 6.0;

    float cloudAlpha = (1.0 - smoothstep(-22.0, 32.0, dCloudOrganic)) * 0.94;
    float edgeMist = (1.0 - smoothstep(-10.0 * bs, 42.0 * bs, dBase + cloudNoise * 14.0 * bs)) * (0.14 + 0.16 * boltPower) * outerFeather;
    float mistAlpha = max(cloudAlpha, edgeMist);

    float topFactor = exp(-pow(cp.x / (230.0 * cw), 2.0)) * (1.0 - smoothstep(-10.0, 165.0, px.y));
    float billowShade = clamp(0.5 + 0.5 * cloudNoise, 0.0, 1.0);
    float puffSculpt = smoothstep(0.25, 0.85, clamp(0.5 + 0.5 * (cloudNoise * 0.7 + cloudDetail * 0.4), 0.0, 1.0));

    // Internal backlit sheet-lightning pulses churning inside thundercloud puffs.
    float flashA = pow(clamp(0.5 + 0.5 * fbm3(vec2(t * 0.45 + 1.3, px.x * 0.0055)), 0.0, 1.0), 3.6);
    float flashB = pow(clamp(0.5 + 0.5 * fbm3(vec2(-t * 0.36 + 4.7, px.x * 0.005)), 0.0, 1.0), 4.0);
    float flashCalm = mix(1.0, 0.20, u_connectMix);
    float inCloud = 1.0 - smoothstep(-16.0, 28.0, dCloudOrganic);
    float cloudFlash = (flashA * 0.65 + flashB * 0.50) * inCloud * cloudPower * flashCalm;

    // Luminous lower rim hugging the puffy underside of the cloud.
    float cloudBellyGlow = exp(-pow(dCloudOrganic * 0.055, 2.0)) * (0.28 + 0.38 * flashA * flashCalm) * max(0.45, boltPower);

    // 3. Cyberpunk palette: purple/blue -> vivid cyan-violet (transcribing) -> crimson-violet (error).
    vec3 purpleDeep = mix(vec3(0.42, 0.10, 0.86), vec3(0.54, 0.18, 0.96), u_phase);
    vec3 purpleHot = mix(vec3(0.80, 0.34, 1.0), vec3(0.88, 0.48, 1.0), u_phase);
    vec3 blueDeep = mix(vec3(0.08, 0.38, 0.96), vec3(0.00, 0.78, 1.0), u_phase);
    vec3 blueHot = mix(vec3(0.20, 0.74, 1.0), vec3(0.36, 0.94, 1.0), u_phase);

    purpleDeep = mix(purpleDeep, vec3(0.88, 0.14, 0.36), u_errorMix);
    purpleHot = mix(purpleHot, vec3(1.0, 0.42, 0.56), u_errorMix);
    blueDeep = mix(blueDeep, vec3(0.68, 0.12, 0.78), u_errorMix);
    blueHot = mix(blueHot, vec3(1.0, 0.56, 0.76), u_errorMix);
    vec3 arcCore = mix(vec3(0.95, 0.92, 1.0), vec3(1.0, 0.88, 0.92), u_errorMix);

    vec3 cloudDark = mix(vec3(0.048, 0.034, 0.118), vec3(0.11, 0.032, 0.075), u_errorMix);
    vec3 cloudLit = mix(vec3(0.135, 0.090, 0.285), vec3(0.24, 0.075, 0.16), u_errorMix);
    vec3 cloudBase = mix(cloudDark, cloudLit, puffSculpt);
    vec3 cloudRim = mix(purpleDeep, blueDeep, clamp(0.45 + 0.35 * billowShade, 0.0, 1.0)) * (0.20 * max(0.5, cloudPower));
    vec3 cloudColor = (cloudBase + cloudRim * inCloud) * mistAlpha
                      + purpleDeep * (cloudFlash * 0.48 + cloudBellyGlow * 0.36)
                      + blueDeep * (flashB * 0.30 * inCloud * cloudPower);

    // 4. Organic fractal lightning bolts + smooth connect/orbit mode.
    float wobble = mix(1.0, 0.36, u_connectMix);
    vec2 w1 = vec2(
        fbm4(q * 1.35 + vec2(t * 0.12, -t * 0.08)),
        fbm4(q * 1.35 + vec2(5.2 - t * 0.10, 1.8 + t * 0.11))
    );
    float e1 = fbm6(q * 2.65 + w1 * 1.15 + vec2(t * 0.15, -t * 0.10));
    float dBoltA = abs((dBase - 14.0 * bs) / (30.0 * bs) + e1 * 1.32 * wobble);

    vec2 w2 = vec2(
        fbm4(q * 1.50 + vec2(-t * 0.11 + 9.4, t * 0.09 + 3.1)),
        fbm4(q * 1.50 + vec2(2.7 + t * 0.13, -t * 0.09 + 7.6))
    );
    float e2 = fbm6(q * 2.95 + w2 * 1.18 + vec2(-t * 0.17, t * 0.12));
    float dBoltB = abs((dBase - 20.0 * bs) / (32.0 * bs) + e2 * 1.36 * wobble);

    float surgeNoiseA = fbm3(q * 0.58 + vec2(t * 0.10, -t * 0.06));
    float surgeNoiseB = fbm3(q * 0.62 + vec2(-t * 0.08 + 4.2, t * 0.09 + 6.1));
    float rawEnvelopeA = smoothstep(-0.14, 0.34, surgeNoiseA) * 0.85 + 0.12;
    float rawEnvelopeB = smoothstep(-0.12, 0.36, surgeNoiseB) * 0.85 + 0.10;

    float ang = atan(px.y - logicalSize.y * 0.5, px.x - logicalSize.x * 0.5);
    float dAng = ang - u_orbitAngle;
    float orbitWaveA = 0.64 + 0.36 * (0.5 + 0.5 * cos(dAng)) + 0.22 * pow(max(0.0, cos(dAng)), 4.0);
    float orbitWaveB = 0.56 + 0.44 * (0.5 + 0.5 * cos(dAng + 2.3));
    float envelopeA = mix(rawEnvelopeA, orbitWaveA, u_connectMix);
    float envelopeB = mix(rawEnvelopeB, orbitWaveB, u_connectMix);
    float cloudBoost = 1.0 + 0.40 * topFactor;

    // Suppress bright lightning over the inner readable HUD text area inside the cloud.
    float hudSafe = smoothstep(22.0, 34.0, length(vec2(cp.x * 0.24, (cp.y - 71.0) * 1.05)));
    float rimMask = smoothstep(-12.0 * bs, 8.0 * bs, dBase) * (1.0 - smoothstep(14.0 * bs, 92.0 * bs, dBase))
                    * mix(outerFeather, 1.0, topFactor * 0.85)
                    * mix(0.28, 1.0, hudSafe);

    float aCore = exp(-dBoltA * 24.0);
    float aSheath = exp(-dBoltA * 6.8);
    float aCorona = exp(-dBoltA * 2.4) * (0.55 + 0.45 * billowShade);
    float energyA = (aSheath * 0.92 + aCorona * 0.46) * rimMask * envelopeA * cloudBoost * boltPower;

    float bCore = exp(-dBoltB * 24.0);
    float bSheath = exp(-dBoltB * 6.6);
    float bCorona = exp(-dBoltB * 2.35) * (0.55 + 0.45 * clamp(0.5 - 0.5 * cloudNoise, 0.0, 1.0));
    float energyB = (bSheath * 0.88 + bCorona * 0.44) * rimMask * envelopeB * cloudBoost * boltPower;

    // Upper notch arch bolts so lightning bridges cleanly above the HUD as well as around the lower belly.
    float dTopBoltA = abs((dTopPath - 9.0 * bs) / (24.0 * bs) + e1 * 0.95 * wobble);
    float dTopBoltB = abs((dTopPath - 13.0 * bs) / (26.0 * bs) + e2 * 0.98 * wobble);
    float topRimMask = smoothstep(-8.0 * bs, 6.0 * bs, dTopPath) * (1.0 - smoothstep(10.0 * bs, 52.0 * bs, dTopPath))
                       * topArchMask * outerFeather * mix(0.28, 1.0, hudSafe);
    float topACore = exp(-dTopBoltA * 24.0);
    float topASheath = exp(-dTopBoltA * 6.8);
    float topACorona = exp(-dTopBoltA * 2.4) * (0.55 + 0.45 * billowShade);
    float topEnergyA = (topASheath * 0.92 + topACorona * 0.46) * topRimMask * envelopeA * cloudBoost * boltPower;

    float topBCore = exp(-dTopBoltB * 24.0);
    float topBSheath = exp(-dTopBoltB * 6.6);
    float topBCorona = exp(-dTopBoltB * 2.35) * (0.55 + 0.45 * clamp(0.5 - 0.5 * cloudNoise, 0.0, 1.0));
    float topEnergyB = (topBSheath * 0.88 + topBCorona * 0.44) * topRimMask * envelopeB * cloudBoost * boltPower;

    // 5. Organic forked tendrils arcing downward from the storm cloud belly & active surges.
    vec2 wb = vec2(
        fbm4(q * 2.2 + vec2(t * 0.14 + 3.4, -t * 0.12)),
        fbm4(q * 2.2 + vec2(-t * 0.11 + 8.1, t * 0.13 + 2.9))
    );
    float ridge1 = abs(fbm5(q * 4.2 + wb * 1.30 + vec2(t * 0.18, 1.5)));
    float ridge2 = abs(fbm5(q * 4.9 - wb * 1.20 + vec2(6.3, -t * 0.16)));

    float branchZone = smoothstep(4.0 * bs, 20.0 * bs, dBase) * (1.0 - smoothstep(22.0 * bs, 104.0 * bs, dBase))
                       * outerFeather * mix(0.35, 1.0, hudSafe);
    float branchActivity = clamp(max(envelopeA, envelopeB) * 0.65 + topFactor * 0.80, 0.0, 1.25)
                           * boltPower * mix(1.0, 0.22, u_connectMix);
    float forkA = (exp(-ridge1 * 30.0) * 0.95 + exp(-ridge1 * 9.0) * 0.36) * branchZone * branchActivity;
    float forkB = (exp(-ridge2 * 32.0) * 0.90 + exp(-ridge2 * 9.5) * 0.34) * branchZone * branchActivity;

    float fuzzyBorderBloom = exp(-pow(max(dBase - 10.0 * bs, 0.0) / max(12.0, 38.0 * bs), 2.0))
                             * smoothstep(-14.0 * bs, 6.0 * bs, dBase)
                             * outerFeather
                             * (0.14 + 0.14 * max(envelopeA, envelopeB))
                             * (0.65 + 0.35 * billowShade)
                             * max(0.25, boltPower);
    float topBloom = exp(-pow(max(dTopPath - 6.0 * bs, 0.0) / max(10.0, 26.0 * bs), 2.0))
                     * smoothstep(-10.0 * bs, 4.0 * bs, dTopPath)
                     * topArchMask * outerFeather * mix(0.28, 1.0, hudSafe)
                     * (0.14 + 0.14 * max(envelopeA, envelopeB))
                     * (0.65 + 0.35 * billowShade)
                     * max(0.25, boltPower);

    vec3 plasmaLight = vec3(0.0);
    plasmaLight += mix(purpleDeep, purpleHot, clamp(aSheath, 0.0, 1.0)) * energyA;
    plasmaLight += mix(blueDeep, blueHot, clamp(bSheath, 0.0, 1.0)) * energyB;
    plasmaLight += mix(purpleDeep, purpleHot, clamp(topASheath, 0.0, 1.0)) * topEnergyA;
    plasmaLight += mix(blueDeep, blueHot, clamp(topBSheath, 0.0, 1.0)) * topEnergyB;
    plasmaLight += mix(purpleHot, arcCore, clamp(forkA * 0.7, 0.0, 1.0)) * forkA * 0.78;
    plasmaLight += mix(blueHot, arcCore, clamp(forkB * 0.7, 0.0, 1.0)) * forkB * 0.74;
    plasmaLight += arcCore * clamp((aCore * envelopeA + bCore * envelopeB + (forkA + forkB) * 0.25) * rimMask
                                   + (topACore * envelopeA + topBCore * envelopeB) * topRimMask, 0.0, 1.2)
                   * 0.42 * boltPower;
    plasmaLight += mix(purpleDeep, blueDeep, clamp(0.5 + 0.5 * surgeNoiseB, 0.0, 1.0)) * (fuzzyBorderBloom + topBloom);

    float coreOverlap = clamp(aCore * bCore * 2.4, 0.0, 1.0) * rimMask * envelopeA * envelopeB * boltPower;
    float topCoreOverlap = clamp(topACore * topBCore * 2.4, 0.0, 1.0) * topRimMask * envelopeA * envelopeB * boltPower;
    plasmaLight += arcCore * (coreOverlap + topCoreOverlap) * 0.95;

    float plasmaAlpha = clamp(
        (energyA + energyB + topEnergyA + topEnergyB) * 0.70 + (forkA + forkB) * 0.52
        + (fuzzyBorderBloom + topBloom) * 0.68 + cloudBellyGlow * 0.25,
        0.0, 1.0
    );

    if (u_previewBackdrop > 0.5) {
        vec3 bg = vec3(0.024, 0.030, 0.055);
        vec3 composite = bg * (1.0 - mistAlpha * u_intensity) + (cloudColor + plasmaLight) * u_intensity;
        fragColor = vec4(composite, 1.0) * qt_Opacity;
        return;
    }

    float outAlpha = clamp(mistAlpha + plasmaAlpha * (1.0 - mistAlpha * 0.60), 0.0, 1.0) * u_intensity;
    vec3 outRgb = (cloudColor + plasmaLight) * u_intensity;
    // Clamp strictly for valid premultiplied DWM/Wayland alpha blending without dark halos.
    outRgb = min(outRgb, vec3(outAlpha));
    fragColor = vec4(outRgb, outAlpha) * qt_Opacity;
}
