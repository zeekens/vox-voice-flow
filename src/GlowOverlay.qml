import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    readonly property bool isTranscribing: glow.phase === "transcribing"
    readonly property bool isHidden: glow.phase === "hidden"

    // Cyberpunk purple / electric blue palette; shifts hotter cyan-violet when transcribing.
    readonly property color purpleBloom: isTranscribing ? "#7C3AED" : "#9D4EDD"
    readonly property color purpleArc: isTranscribing ? "#C084FC" : "#C77DFF"
    readonly property color purpleCore: "#F5D0FE"
    readonly property color blueBloom: isTranscribing ? "#00E5FF" : "#2563EB"
    readonly property color blueArc: isTranscribing ? "#67E8F9" : "#38BDF8"
    readonly property color blueCore: "#ECFEFF"

    property real pulse: 0.0
    property real rollPhase: 0.0

    SequentialAnimation on pulse {
        running: !root.isHidden
        loops: Animation.Infinite
        NumberAnimation {
            from: 0.0
            to: 1.0
            duration: root.isTranscribing ? 650 : 1400
            easing.type: Easing.InOutSine
        }
        NumberAnimation {
            from: 1.0
            to: 0.0
            duration: root.isTranscribing ? 650 : 1400
            easing.type: Easing.InOutSine
        }
    }

    Timer {
        interval: 45
        running: !root.isHidden
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.rollPhase = root.rollPhase + (root.isTranscribing ? 0.055 : 0.024)
            lightningCanvas.requestPaint()
        }
    }

    // Optional dark backdrop only in offscreen screenshot captures.
    Rectangle {
        anchors.fill: parent
        visible: glow.previewBackdrop
        color: "#070910"
    }

    Item {
        id: overlayLayer
        anchors.fill: parent
        opacity: root.isHidden ? 0.0 : 1.0

        Behavior on opacity {
            NumberAnimation {
                duration: 240
                easing.type: Easing.InOutQuad
            }
        }

        onOpacityChanged: {
            if (root.isHidden && opacity === 0.0)
                glow.notifyFadeOutFinished()
        }

        Canvas {
            id: lightningCanvas
            anchors.fill: parent

            onAvailableChanged: {
                if (available)
                    requestPaint()
            }

            onPaint: {
                const ctx = getContext("2d")
                const w = lightningCanvas.width
                const h = lightningCanvas.height
                ctx.clearRect(0, 0, w, h)
                if (w <= 0 || h <= 0)
                    return

                const margin = 16
                const cornerR = Math.min(52, Math.min(w, h) * 0.14)
                const innerW = Math.max(40, w - 2 * margin)
                const innerH = Math.max(40, h - 2 * margin)
                const straightH = Math.max(0, innerW - 2 * cornerR)
                const straightV = Math.max(0, innerH - 2 * cornerR)
                const arcLen = Math.PI * 0.5 * cornerR
                const totalLen = 2 * straightH + 2 * straightV + 4 * arcLen

                // Sample a closed rounded rectangle with smooth inward normals (nx, ny).
                function sampleRoundedPerimeter(count) {
                    const pts = []
                    for (let i = 0; i < count; ++i) {
                        const u = i / count
                        let s = u * totalLen
                        let x = margin
                        let y = margin
                        let nx = 0
                        let ny = 1

                        if (s < straightH) {
                            x = margin + cornerR + s
                            y = margin
                            nx = 0
                            ny = 1
                        } else if ((s -= straightH) < arcLen) {
                            const a = -Math.PI * 0.5 + (s / arcLen) * (Math.PI * 0.5)
                            const cx = w - margin - cornerR
                            const cy = margin + cornerR
                            x = cx + Math.cos(a) * cornerR
                            y = cy + Math.sin(a) * cornerR
                            nx = -Math.cos(a)
                            ny = -Math.sin(a)
                        } else if ((s -= arcLen) < straightV) {
                            x = w - margin
                            y = margin + cornerR + s
                            nx = -1
                            ny = 0
                        } else if ((s -= straightV) < arcLen) {
                            const a = (s / arcLen) * (Math.PI * 0.5)
                            const cx = w - margin - cornerR
                            const cy = h - margin - cornerR
                            x = cx + Math.cos(a) * cornerR
                            y = cy + Math.sin(a) * cornerR
                            nx = -Math.cos(a)
                            ny = -Math.sin(a)
                        } else if ((s -= arcLen) < straightH) {
                            x = w - margin - cornerR - s
                            y = h - margin
                            nx = 0
                            ny = -1
                        } else if ((s -= straightH) < arcLen) {
                            const a = Math.PI * 0.5 + (s / arcLen) * (Math.PI * 0.5)
                            const cx = margin + cornerR
                            const cy = h - margin - cornerR
                            x = cx + Math.cos(a) * cornerR
                            y = cy + Math.sin(a) * cornerR
                            nx = -Math.cos(a)
                            ny = -Math.sin(a)
                        } else if ((s -= arcLen) < straightV) {
                            x = margin
                            y = h - margin - cornerR - s
                            nx = 1
                            ny = 0
                        } else {
                            s -= straightV
                            const a = Math.PI + (s / arcLen) * (Math.PI * 0.5)
                            const cx = margin + cornerR
                            const cy = margin + cornerR
                            x = cx + Math.cos(a) * cornerR
                            y = cy + Math.sin(a) * cornerR
                            nx = -Math.cos(a)
                            ny = -Math.sin(a)
                        }
                        pts.push({ x: x, y: y, nx: nx, ny: ny, u: u })
                    }
                    return pts
                }

                function strokeClosedPath(pts) {
                    ctx.beginPath()
                    ctx.moveTo(pts[0].x, pts[0].y)
                    for (let i = 1; i < pts.length; ++i)
                        ctx.lineTo(pts[i].x, pts[i].y)
                    ctx.closePath()
                    ctx.stroke()
                }

                function drawFuzzyRoundedAura(basePts, intensity) {
                    const grad = ctx.createLinearGradient(0, 0, w, h)
                    grad.addColorStop(0.0, root.purpleBloom.toString())
                    grad.addColorStop(0.35, root.blueBloom.toString())
                    grad.addColorStop(0.7, root.purpleArc.toString())
                    grad.addColorStop(1.0, root.blueArc.toString())

                    const layers = [
                        { width: 84, alpha: 0.055 * intensity },
                        { width: 62, alpha: 0.08 * intensity },
                        { width: 44, alpha: 0.12 * intensity },
                        { width: 28, alpha: 0.17 * intensity },
                        { width: 16, alpha: 0.24 * intensity }
                    ]
                    for (let i = 0; i < layers.length; ++i) {
                        const layer = layers[i]
                        ctx.save()
                        ctx.globalAlpha = layer.alpha
                        ctx.strokeStyle = grad
                        ctx.lineWidth = layer.width
                        ctx.lineJoin = "round"
                        ctx.lineCap = "round"
                        strokeClosedPath(basePts)
                        ctx.restore()
                    }
                }

                // Multi-harmonic rolling wave with angular lightning shaping.
                function buildRollingBolt(basePts, phase, seedOffset, amp, freqA, freqB) {
                    const pts = []
                    const twoPi = Math.PI * 2.0
                    for (let i = 0; i < basePts.length; ++i) {
                        const p = basePts[i]
                        const ang = p.u * twoPi
                        const w1 = Math.sin(ang * freqA - phase * 1.4 + seedOffset)
                        const w2 = 0.55 * Math.sin(ang * freqB + phase * 2.1 + seedOffset * 1.7)
                        const w3 = 0.32 * Math.sin(ang * (freqA + freqB) - phase * 0.9 + seedOffset * 2.3)
                        const raw = (w1 + w2 + w3) / 1.87
                        const kinked = (raw >= 0 ? 1 : -1) * Math.pow(Math.abs(raw), 0.72)
                        const offset = (0.35 + 0.65 * (0.5 + 0.5 * kinked)) * amp
                        pts.push({
                            x: p.x + p.nx * offset,
                            y: p.y + p.ny * offset
                        })
                    }
                    return pts
                }

                function drawThickPlasmaBolt(pts, closed, isBlue, intensity) {
                    if (pts.length < 2)
                        return
                    const bloomCol = isBlue ? root.blueBloom.toString() : root.purpleBloom.toString()
                    const arcCol = isBlue ? root.blueArc.toString() : root.purpleArc.toString()
                    const coreCol = isBlue ? root.blueCore.toString() : root.purpleCore.toString()

                    const passes = [
                        { color: bloomCol, width: 42.0, alpha: 0.11 * intensity },
                        { color: bloomCol, width: 26.0, alpha: 0.22 * intensity },
                        { color: bloomCol, width: 15.0, alpha: 0.44 * intensity },
                        { color: arcCol, width: 7.5, alpha: 0.80 * intensity },
                        { color: coreCol, width: 2.8, alpha: 0.96 * intensity }
                    ]
                    for (let p = 0; p < passes.length; ++p) {
                        const pass = passes[p]
                        ctx.save()
                        ctx.globalAlpha = pass.alpha
                        ctx.strokeStyle = pass.color
                        ctx.lineWidth = pass.width
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        ctx.beginPath()
                        ctx.moveTo(pts[0].x, pts[0].y)
                        for (let i = 1; i < pts.length; ++i)
                            ctx.lineTo(pts[i].x, pts[i].y)
                        if (closed)
                            ctx.closePath()
                        ctx.stroke()
                        ctx.restore()
                    }
                }

                function drawRollingTendril(basePts, uAnchor, phase, len, isBlue, intensity) {
                    const idx = Math.floor(((uAnchor % 1.0) + 1.0) % 1.0 * basePts.length)
                    const p = basePts[idx]
                    const fade = Math.sin(Math.PI * (((uAnchor * 3.0 + phase * 0.25) % 1.0 + 1.0) % 1.0))
                    const alphaScale = Math.max(0.25, Math.abs(fade)) * intensity
                    const segs = 7
                    const pts = []
                    let cx = p.x + p.nx * 6
                    let cy = p.y + p.ny * 6
                    pts.push({ x: cx, y: cy })
                    const perpX = -p.ny
                    const perpY = p.nx
                    for (let s = 1; s <= segs; ++s) {
                        const frac = s / segs
                        const stepIn = len * frac
                        const swing = Math.sin(frac * 5.2 + phase * 1.8 + uAnchor * 19.0) * 14.0 * frac
                        cx = p.x + p.nx * (6 + stepIn) + perpX * swing
                        cy = p.y + p.ny * (6 + stepIn) + perpY * swing
                        pts.push({ x: cx, y: cy })
                    }

                    const bloomCol = isBlue ? root.blueBloom.toString() : root.purpleBloom.toString()
                    const arcCol = isBlue ? root.blueArc.toString() : root.purpleArc.toString()
                    const coreCol = isBlue ? root.blueCore.toString() : root.purpleCore.toString()
                    const passes = [
                        { color: bloomCol, width: 24.0, alpha: 0.13 * alphaScale },
                        { color: bloomCol, width: 13.0, alpha: 0.28 * alphaScale },
                        { color: arcCol, width: 5.5, alpha: 0.65 * alphaScale },
                        { color: coreCol, width: 1.8, alpha: 0.92 * alphaScale }
                    ]
                    for (let k = 0; k < passes.length; ++k) {
                        const pass = passes[k]
                        ctx.save()
                        ctx.globalAlpha = pass.alpha
                        ctx.strokeStyle = pass.color
                        ctx.lineWidth = pass.width
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        ctx.beginPath()
                        ctx.moveTo(pts[0].x, pts[0].y)
                        for (let i = 1; i < pts.length; ++i)
                            ctx.lineTo(pts[i].x, pts[i].y)
                        ctx.stroke()
                        ctx.restore()
                    }
                }

                const intensity = 0.84 + 0.16 * root.pulse
                const basePts = sampleRoundedPerimeter(220)

                // Lush fuzzy rounded storm aura.
                drawFuzzyRoundedAura(basePts, intensity)

                // Three thick intertwined rolling plasma bolts around the rounded perimeter.
                const boltPurple = buildRollingBolt(basePts, root.rollPhase, 0.4, 20, 7, 13)
                const boltBlue = buildRollingBolt(basePts, -root.rollPhase * 0.85, 2.2, 18, 9, 15)
                const boltSurge = buildRollingBolt(basePts, root.rollPhase * 1.25, 4.1, 14, 11, 17)

                drawThickPlasmaBolt(boltPurple, true, false, intensity)
                drawThickPlasmaBolt(boltBlue, true, true, intensity * 0.94)
                drawThickPlasmaBolt(boltSurge, true, root.isTranscribing, intensity * 0.80)

                // Slow-drifting thick forked tendrils arcing inward from the rolling storm.
                for (let k = 0; k < 5; ++k) {
                    const u = (k / 5.0 + root.rollPhase * 0.035) % 1.0
                    const len = 28 + (k % 3) * 11
                    drawRollingTendril(basePts, u, root.rollPhase, len, k % 2 === 0, intensity * 0.88)
                }
            }
        }
    }
}
