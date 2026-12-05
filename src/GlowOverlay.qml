import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    readonly property bool isTranscribing: glow.phase === "transcribing"
    readonly property bool isHidden: glow.phase === "hidden"

    // Cyberpunk purple / electric blue palette; shifts hotter cyan-violet when transcribing.
    readonly property color purpleBloom: isTranscribing ? "#7C3AED" : "#9D4EDD"
    readonly property color purpleArc: isTranscribing ? "#A855F7" : "#C77DFF"
    readonly property color purpleCore: "#F5D0FE"
    readonly property color blueBloom: isTranscribing ? "#00E5FF" : "#2563EB"
    readonly property color blueArc: isTranscribing ? "#67E8F9" : "#38BDF8"
    readonly property color blueCore: "#ECFEFF"

    property real pulse: 0.0
    property int frameTick: 0

    SequentialAnimation on pulse {
        running: !root.isHidden
        loops: Animation.Infinite
        NumberAnimation {
            from: 0.0
            to: 1.0
            duration: root.isTranscribing ? 450 : 950
            easing.type: Easing.InOutSine
        }
        NumberAnimation {
            from: 1.0
            to: 0.0
            duration: root.isTranscribing ? 450 : 950
            easing.type: Easing.InOutSine
        }
    }

    Timer {
        interval: root.isTranscribing ? 48 : 75
        running: !root.isHidden
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.frameTick = root.frameTick + 1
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
                duration: 200
                easing.type: Easing.InOutQuad
            }
        }

        onOpacityChanged: {
            if (root.isHidden && opacity === 0.0)
                glow.notifyFadeOutFinished()
        }

        readonly property real ambientAlpha: 0.28 + 0.16 * root.pulse

        // Subtle atmospheric perimeter wash so the lightning illuminates the screen edges.
        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 38
            opacity: overlayLayer.ambientAlpha
            gradient: Gradient {
                GradientStop { position: 0.0; color: root.purpleBloom }
                GradientStop { position: 0.45; color: Qt.rgba(root.blueBloom.r, root.blueBloom.g, root.blueBloom.b, 0.28) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: 38
            opacity: overlayLayer.ambientAlpha
            gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.55; color: Qt.rgba(root.purpleBloom.r, root.purpleBloom.g, root.purpleBloom.b, 0.28) }
                GradientStop { position: 1.0; color: root.blueBloom }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            width: 38
            opacity: overlayLayer.ambientAlpha
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: root.blueBloom }
                GradientStop { position: 0.45; color: Qt.rgba(root.purpleBloom.r, root.purpleBloom.g, root.purpleBloom.b, 0.28) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: 38
            opacity: overlayLayer.ambientAlpha
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.55; color: Qt.rgba(root.blueBloom.r, root.blueBloom.g, root.blueBloom.b, 0.28) }
                GradientStop { position: 1.0; color: root.purpleBloom }
            }
        }

        Canvas {
            id: lightningCanvas
            anchors.fill: parent
            renderStrategy: Canvas.Threaded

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

                let seed = (root.frameTick * 1664525 + 1013904223) >>> 0
                function rand() {
                    seed = (seed * 1664525 + 1013904223) >>> 0
                    return seed / 4294967296.0
                }

                // Recursive midpoint displacement biased inward from the edge so bolts stay visible.
                function buildBolt(x1, y1, x2, y2, disp, depth, inX, inY) {
                    let pts = [{ x: x1, y: y1 }, { x: x2, y: y2 }]
                    let curDisp = disp
                    for (let d = 0; d < depth; ++d) {
                        const next = [pts[0]]
                        for (let i = 0; i < pts.length - 1; ++i) {
                            const a = pts[i]
                            const b = pts[i + 1]
                            let mx = (a.x + b.x) * 0.5
                            let my = (a.y + b.y) * 0.5
                            const jitter = (rand() - 0.35) * curDisp
                            const lat = (rand() - 0.5) * curDisp * 0.45
                            if (inX !== 0) {
                                mx += inX * jitter
                                my += lat
                            } else if (inY !== 0) {
                                my += inY * jitter
                                mx += lat
                            } else {
                                mx += (rand() - 0.5) * curDisp
                                my += (rand() - 0.5) * curDisp
                            }
                            mx = Math.max(2, Math.min(w - 2, mx))
                            my = Math.max(2, Math.min(h - 2, my))
                            next.push({ x: mx, y: my })
                            next.push(b)
                        }
                        pts = next
                        curDisp *= 0.58
                    }
                    return pts
                }

                function strokePolyline(pts, color, lineWidth, alpha) {
                    if (pts.length < 2)
                        return
                    ctx.save()
                    ctx.globalAlpha = alpha
                    ctx.strokeStyle = color
                    ctx.lineWidth = lineWidth
                    ctx.lineCap = "round"
                    ctx.lineJoin = "round"
                    ctx.beginPath()
                    ctx.moveTo(pts[0].x, pts[0].y)
                    for (let i = 1; i < pts.length; ++i)
                        ctx.lineTo(pts[i].x, pts[i].y)
                    ctx.stroke()
                    ctx.restore()
                }

                function drawNeonBolt(pts, isBlue, intensity) {
                    const bloomCol = isBlue ? root.blueBloom.toString() : root.purpleBloom.toString()
                    const arcCol = isBlue ? root.blueArc.toString() : root.purpleArc.toString()
                    const coreCol = isBlue ? root.blueCore.toString() : root.purpleCore.toString()
                    strokePolyline(pts, bloomCol, 11.0, 0.22 * intensity)
                    strokePolyline(pts, arcCol, 3.6, 0.70 * intensity)
                    strokePolyline(pts, coreCol, 1.35, 0.96 * intensity)
                }

                function drawEdgeWithForks(x1, y1, x2, y2, disp, depth, inX, inY, isBlue, intensity) {
                    const pts = buildBolt(x1, y1, x2, y2, disp, depth, inX, inY)
                    drawNeonBolt(pts, isBlue, intensity)

                    // 2-3 forked inward discharges along the edge.
                    const forks = 2 + Math.floor(rand() * 2)
                    for (let f = 0; f < forks; ++f) {
                        const idx = 2 + Math.floor(rand() * Math.max(1, pts.length - 4))
                        const origin = pts[idx]
                        const len = 18 + rand() * 32
                        const dx = (inX !== 0 ? inX * len : (rand() - 0.5) * len * 1.4)
                        const dy = (inY !== 0 ? inY * len : (rand() - 0.5) * len * 1.4)
                        const forkPts = buildBolt(origin.x, origin.y,
                                                  Math.max(2, Math.min(w - 2, origin.x + dx)),
                                                  Math.max(2, Math.min(h - 2, origin.y + dy)),
                                                  12, 3, 0, 0)
                        drawNeonBolt(forkPts, !isBlue, intensity * 0.78)
                    }
                }

                const boost = 0.85 + 0.15 * root.pulse
                const m = 6

                // Top edge: dual counter-colored lightning arcs.
                drawEdgeWithForks(m, m, w - m, m, 18, 5, 0, 1, false, boost)
                drawEdgeWithForks(w * 0.12, m + 3, w * 0.88, m + 3, 15, 4, 0, 1, true, boost * 0.88)

                // Bottom edge.
                drawEdgeWithForks(m, h - m, w - m, h - m, 18, 5, 0, -1, true, boost)
                drawEdgeWithForks(w * 0.10, h - m - 3, w * 0.90, h - m - 3, 15, 4, 0, -1, false, boost * 0.88)

                // Left edge.
                drawEdgeWithForks(m, m, m, h - m, 18, 4, 1, 0, true, boost)
                drawEdgeWithForks(m + 3, h * 0.12, m + 3, h * 0.88, 14, 4, 1, 0, false, boost * 0.85)

                // Right edge.
                drawEdgeWithForks(w - m, m, w - m, h - m, 18, 4, -1, 0, false, boost)
                drawEdgeWithForks(w - m - 3, h * 0.14, w - m - 3, h * 0.86, 14, 4, -1, 0, true, boost * 0.85)

                // Corner high-voltage arcs bridging adjacent edges.
                var c = 42
                drawNeonBolt(buildBolt(m, c, c, m, 12, 3, 1, 1), true, boost * 0.95)
                drawNeonBolt(buildBolt(w - c, m, w - m, c, 12, 3, -1, 1), false, boost * 0.95)
                drawNeonBolt(buildBolt(m, h - c, c, h - m, 12, 3, 1, -1), false, boost * 0.95)
                drawNeonBolt(buildBolt(w - c, h - m, w - m, h - c, 12, 3, -1, -1), true, boost * 0.95)
            }
        }
    }
}
