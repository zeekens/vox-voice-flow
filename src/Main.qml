import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

ApplicationWindow {
    id: win
    width: 1020
    height: 700
    minimumWidth: 740
    minimumHeight: 520
    visible: true
    title: "Vox"
    color: cyberWindowBg

    Material.theme: theme.light ? Material.Light : Material.Dark
    Material.accent: theme.accent
    Material.background: cyberWindowBg
    Material.foreground: theme.foreground

    readonly property bool rightToLeft: Qt.application.layoutDirection === Qt.RightToLeft

    // Cyberpunk storm palette adapting cleanly to both dark and light Omarchy themes.
    readonly property color cyberPurple: "#A855F7"
    readonly property color cyberBlue: "#38BDF8"
    readonly property color cyberCyan: "#00E5FF"
    readonly property color cyberRateText: theme.light ? "#0E7490" : win.cyberCyan
    readonly property color cyberWindowBg: theme.light ? theme.background : "#090A14"
    readonly property color cyberSidebarBg: theme.light
                                            ? Qt.rgba(0.94, 0.94, 0.97, 0.88)
                                            : Qt.rgba(0.065, 0.07, 0.13, 0.86)
    readonly property color cyberCardBg: theme.light
                                         ? Qt.rgba(0.96, 0.96, 0.99, 0.84)
                                         : Qt.rgba(0.085, 0.095, 0.17, 0.84)
    readonly property color cyberInnerBg: theme.light
                                          ? Qt.rgba(1.0, 1.0, 1.0, 0.72)
                                          : Qt.rgba(0.055, 0.06, 0.115, 0.86)
    readonly property color cyberBorder: theme.light
                                         ? Qt.rgba(0.45, 0.35, 0.75, 0.25)
                                         : Qt.rgba(0.62, 0.42, 0.98, 0.26)
    readonly property color cyberHoverBg: theme.light
                                          ? Qt.rgba(0.48, 0.35, 0.88, 0.12)
                                          : Qt.rgba(0.55, 0.36, 0.96, 0.20)
    readonly property int cardRadius: Math.max(8, theme.radius)

    property int section: 0
    property int selectedModeIndex: 0
    property bool showRawText: false
    property bool showOpenAiKey: false
    property bool showGeminiKey: false
    property bool showGlowCustom: false
    property bool minimizeToTrayOnClose: false
    readonly property var pttKeyModel: [
        { value: "rwin", label: qsTr("Right Win") },
        { value: "apps", label: qsTr("Menu / Apps") },
        { value: "rctrl", label: qsTr("Right Ctrl") },
        { value: "ralt", label: qsTr("Right Alt") },
        { value: "capslock", label: "Caps Lock" },
        { value: "mouse4", label: qsTr("Mouse 4 (Back)") },
        { value: "mouse5", label: qsTr("Mouse 5 (Forward)") },
        { value: "mouse3", label: qsTr("Mouse 3 (Middle)") },
        { value: "f13", label: "F13" },
        { value: "f14", label: "F14" },
        { value: "f15", label: "F15" },
        { value: "f16", label: "F16" },
        { value: "f17", label: "F17" },
        { value: "f18", label: "F18" },
        { value: "f19", label: "F19" },
        { value: "f20", label: "F20" },
        { value: "f21", label: "F21" },
        { value: "f22", label: "F22" },
        { value: "f23", label: "F23" },
        { value: "f24", label: "F24" },
        { value: "none", label: qsTr("Disabled") }
    ]
    readonly property var toggleHotkeyModel: [
        { value: "ctrl+alt+space", label: "Ctrl+Alt+Space" },
        { value: "alt+shift+space", label: "Alt+Shift+Space" },
        { value: "ctrl+alt+d", label: "Ctrl+Alt+D" },
        { value: "win+alt+space", label: "Win+Alt+Space" },
        { value: "win+shift+d", label: "Win+Shift+D" },
        { value: "none", label: qsTr("Disabled") }
    ]
    readonly property var openHotkeyModel: [
        { value: "win+alt+v", label: "Win+Alt+V" },
        { value: "ctrl+alt+v", label: "Ctrl+Alt+V" },
        { value: "alt+shift+v", label: "Alt+Shift+V" },
        { value: "win+shift+v", label: "Win+Shift+V" },
        { value: "none", label: qsTr("Disabled") }
    ]

    onClosing: function(close) {
        if (minimizeToTrayOnClose) {
            close.accepted = false
            win.hide()
        }
    }

    component GlowPositionControl: RowLayout {
        id: row
        property alias label: caption.text
        property alias sliderName: slider.objectName
        property alias value: slider.value
        property alias maximum: slider.to
        signal preview()
        signal commit()
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        spacing: 14

        Label {
            id: caption
            Layout.preferredWidth: 148
            Layout.minimumWidth: 100
            wrapMode: Text.Wrap
        }
        Slider {
            id: slider
            Layout.fillWidth: true
            Layout.minimumWidth: 80
            Accessible.name: caption.text
            from: 0
            stepSize: 1
            snapMode: Slider.SnapAlways
            onMoved: {
                row.preview()
                if (!pressed) row.commit()
            }
            onPressedChanged: if (!pressed) row.commit()
        }
        Label {
            Layout.preferredWidth: 56
            Layout.minimumWidth: 44
            horizontalAlignment: Text.AlignRight
            text: Math.round(slider.value) + " px"
            font.bold: true
            color: "#00E5FF"
        }
    }

    function commitMargins() {
        backend.setGlowMargins(topMarginControl.value, bottomMarginControl.value)
    }

    function pushLiveGlow() {
        backend.pushGlowPreviewLive(
            glowIntensitySlider.value,
            glowInsetControl.value,
            topMarginControl.value,
            bottomMarginControl.value,
            glowCornerSlider.value,
            glowThicknessSlider.value,
            glowOrbitSlider.value,
            Math.round(glowFadeSlider.value)
        )
    }

    readonly property bool typing: (win.activeFocusItem instanceof TextInput)
                                   || (win.activeFocusItem instanceof TextEdit)
                                   || help.opened || modeDialog.opened || rerunDialog.opened || testDialog.opened

    readonly property var selectedHistoryItem: (backend.selectedHistoryIndex >= 0
                                                && backend.selectedHistoryIndex < backend.history.length)
                                               ? backend.history[backend.selectedHistoryIndex]
                                               : null

    readonly property var selectedModeItem: (win.selectedModeIndex >= 0
                                             && win.selectedModeIndex < backend.modes.length)
                                            ? backend.modes[win.selectedModeIndex]
                                            : null

    onSelectedModeIndexChanged: syncModeEditor()

    Connections {
        target: backend
        function onConfigChanged() {
            if (win.selectedModeIndex >= backend.modes.length)
                win.selectedModeIndex = Math.max(0, backend.modes.length - 1)
            win.syncModeEditor()
        }
    }

    Connections {
        target: theme
        function onChanged() {
            cloudCanopy.requestPaint()
        }
    }

    Component.onCompleted: syncModeEditor()

    function syncModeEditor() {
        if (win.selectedModeItem) {
            modeNameEdit.text = win.selectedModeItem.name
            modePromptEdit.text = win.selectedModeItem.prompt
        } else {
            modeNameEdit.text = ""
            modePromptEdit.text = ""
        }
    }

    function formatDuration(seconds) {
        const mins = Math.floor(seconds / 60)
        const secs = seconds % 60
        return mins + ":" + (secs < 10 ? "0" + secs : secs)
    }

    function formatTokens(count) {
        const n = Number(count || 0)
        if (n >= 1000000)
            return (n / 1000000).toFixed(1) + "M"
        if (n >= 10000)
            return Math.round(n / 1000) + "k"
        if (n >= 1000)
            return (n / 1000).toFixed(1) + "k"
        return String(Math.round(n))
    }

    function formatAudioTime(seconds) {
        const total = Math.round(Number(seconds || 0))
        if (total < 60)
            return total + "s"
        const mins = Math.floor(total / 60)
        const rem = total % 60
        return mins + "m " + rem + "s"
    }

    function maxModelTokens() {
        let best = 1
        const list = backend.modelUsage || []
        for (let i = 0; i < list.length; ++i) {
            const t = Number(list[i].totalTokens || 0)
            if (t > best)
                best = t
        }
        return best
    }

    function phaseLabel(phase) {
        if (phase === "recording")
            return qsTr("Recording %1").arg(formatDuration(backend.elapsedSeconds))
        if (phase === "transcribing")
            return qsTr("Transcribing...")
        if (phase === "processing")
            return qsTr("Processing...")
        if (phase === "error")
            return qsTr("Error")
        return qsTr("Idle")
    }

    function languageLabel(code) {
        if (code === "en")
            return qsTr("English")
        if (code === "sv")
            return qsTr("Swedish")
        return qsTr("Auto (EN / SV)")
    }

    function backendLabel(code) {
        if (code === "gemini")
            return "Gemini"
        if (code === "openai")
            return "OpenAI"
        if (code === "agy")
            return "agy"
        if (code === "codex")
            return "codex"
        if (code === "superwhisper")
            return "Superwhisper"
        if (code === "custom")
            return qsTr("Custom")
        return qsTr("Combined")
    }

    function pipelineSummary() {
        const stt = backendLabel(backend.transcriptionBackend)
        if (backend.postProcessBackend === "none")
            return stt
        return stt + " -> " + backendLabel(backend.postProcessBackend)
    }

    Shortcut { sequence: "?"; enabled: !win.typing; onActivated: help.opened ? help.close() : help.open() }
    Shortcut { sequence: "F1"; onActivated: help.opened ? help.close() : help.open() }
    Shortcut { sequence: "Ctrl+?"; onActivated: help.opened ? help.close() : help.open() }
    Shortcut { sequence: "Q"; enabled: !win.typing; onActivated: Qt.quit() }
    Shortcut { sequence: "Ctrl+Q"; onActivated: Qt.quit() }
    Shortcut { sequence: "Space"; enabled: !win.typing; onActivated: backend.toggleRecording() }
    Shortcut { sequence: "Ctrl+R"; onActivated: backend.toggleRecording() }
    Shortcut {
        sequence: "Escape"
        enabled: !help.opened && !modeDialog.opened && !rerunDialog.opened && !testDialog.opened
                 && (backend.recording || backend.busy)
        onActivated: backend.cancelOperation()
    }
    Shortcut { sequence: "1"; enabled: !win.typing; onActivated: win.section = 0 }
    Shortcut { sequence: "2"; enabled: !win.typing; onActivated: win.section = 1 }
    Shortcut { sequence: "3"; enabled: !win.typing; onActivated: win.section = 2 }
    Shortcut { sequence: "4"; enabled: !win.typing; onActivated: win.section = 3 }
    Shortcut { sequence: "5"; enabled: !win.typing; onActivated: win.section = 4 }
    Shortcut { sequence: "Ctrl+1"; onActivated: win.section = 0 }
    Shortcut { sequence: "Ctrl+2"; onActivated: win.section = 1 }
    Shortcut { sequence: "Ctrl+3"; onActivated: win.section = 2 }
    Shortcut { sequence: "Ctrl+4"; onActivated: win.section = 3 }
    Shortcut { sequence: "Ctrl+5"; onActivated: win.section = 4 }
    Shortcut {
        sequence: "Up"
        enabled: !win.typing && win.section === 0
        onActivated: backend.setSelectedHistoryIndex(backend.selectedHistoryIndex - 1)
    }
    Shortcut {
        sequence: "Down"
        enabled: !win.typing && win.section === 0
        onActivated: backend.setSelectedHistoryIndex(backend.selectedHistoryIndex + 1)
    }
    Shortcut {
        sequence: "C"
        enabled: !win.typing && win.section === 0 && backend.historyCount > 0
        onActivated: backend.copyHistoryText(backend.selectedHistoryIndex, win.showRawText)
    }

    Item {
        anchors.fill: parent
        LayoutMirroring.enabled: win.rightToLeft
        LayoutMirroring.childrenInherit: true

        // Top thundercloud canopy with glowing purple/blue underside and emerging lightning bolts.
        Canvas {
            id: cloudCanopy
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: 158
            onWidthChanged: requestPaint()
            onAvailableChanged: {
                if (available)
                    requestPaint()
            }

            onPaint: {
                const ctx = getContext("2d")
                const w = cloudCanopy.width
                const h = cloudCanopy.height
                ctx.clearRect(0, 0, w, h)
                if (w <= 0 || h <= 0)
                    return

                // Atmospheric storm sky gradient at the top of the window.
                const sky = ctx.createLinearGradient(0, 0, w * 0.7, h)
                if (theme.light) {
                    sky.addColorStop(0.0, "rgba(139, 92, 246, 0.22)")
                    sky.addColorStop(0.5, "rgba(56, 189, 248, 0.14)")
                    sky.addColorStop(1.0, "rgba(0, 0, 0, 0.0)")
                } else {
                    sky.addColorStop(0.0, "rgba(124, 58, 237, 0.34)")
                    sky.addColorStop(0.45, "rgba(37, 99, 235, 0.24)")
                    sky.addColorStop(1.0, "rgba(9, 10, 20, 0.0)")
                }
                ctx.fillStyle = sky
                ctx.fillRect(0, 0, w, h)

                // Soft glowing storm puffs billowing down from the upper border.
                const puffs = [
                    { x: 0.08, y: 18, rx: 145, ry: 54, col: "rgba(168, 85, 247, 0.18)" },
                    { x: 0.25, y: 12, rx: 170, ry: 62, col: "rgba(56, 189, 248, 0.16)" },
                    { x: 0.45, y: 20, rx: 185, ry: 58, col: "rgba(124, 58, 237, 0.20)" },
                    { x: 0.67, y: 10, rx: 165, ry: 60, col: "rgba(37, 99, 235, 0.18)" },
                    { x: 0.88, y: 16, rx: 160, ry: 55, col: "rgba(168, 85, 247, 0.19)" }
                ]
                for (let i = 0; i < puffs.length; ++i) {
                    const pf = puffs[i]
                    const cx = w * pf.x
                    const rg = ctx.createRadialGradient(cx, pf.y, 8, cx, pf.y, pf.rx)
                    rg.addColorStop(0.0, pf.col)
                    rg.addColorStop(0.55, pf.col)
                    rg.addColorStop(1.0, "rgba(0, 0, 0, 0.0)")
                    ctx.save()
                    ctx.fillStyle = rg
                    ctx.beginPath()
                    ctx.ellipse(cx - pf.rx, pf.y - pf.ry, pf.rx * 2, pf.ry * 2)
                    ctx.fill()
                    ctx.restore()
                }

                // Soft billowing cumulus storm-cloud silhouette along the top edge.
                ctx.save()
                ctx.beginPath()
                ctx.moveTo(0, 0)
                ctx.lineTo(w, 0)
                ctx.lineTo(w, 20)
                const puffCount = 11
                for (let i = puffCount - 1; i >= 0; --i) {
                    const xCenter = (w / puffCount) * (i + 0.5)
                    const radius = (w / puffCount) * (i % 2 === 0 ? 0.62 : 0.52)
                    const yCenter = (i % 2 === 0) ? 14 : 18
                    ctx.arc(xCenter, yCenter, radius, 0, Math.PI, false)
                }
                ctx.lineTo(0, 0)
                ctx.closePath()
                const cloudFill = ctx.createLinearGradient(0, 0, w, 54)
                if (theme.light) {
                    cloudFill.addColorStop(0.0, "rgba(109, 40, 217, 0.14)")
                    cloudFill.addColorStop(0.5, "rgba(59, 130, 246, 0.12)")
                    cloudFill.addColorStop(1.0, "rgba(139, 92, 246, 0.14)")
                } else {
                    cloudFill.addColorStop(0.0, "rgba(28, 18, 58, 0.88)")
                    cloudFill.addColorStop(0.5, "rgba(16, 26, 56, 0.84)")
                    cloudFill.addColorStop(1.0, "rgba(30, 18, 60, 0.88)")
                }
                ctx.fillStyle = cloudFill
                ctx.fill()
                ctx.restore()

                // Soft glowing neon lightning tendrils descending from the cloud.
                function drawTendril(pts, bloom, core) {
                    const passes = [
                        { c: bloom, lw: 9.0, a: 0.12 },
                        { c: bloom, lw: 3.4, a: 0.36 },
                        { c: core, lw: 1.1, a: 0.65 }
                    ]
                    for (let p = 0; p < passes.length; ++p) {
                        const pass = passes[p]
                        ctx.save()
                        ctx.globalAlpha = pass.a
                        ctx.strokeStyle = pass.c
                        ctx.lineWidth = pass.lw
                        ctx.lineCap = "round"
                        ctx.lineJoin = "round"
                        ctx.beginPath()
                        ctx.moveTo(pts[0][0], pts[0][1])
                        for (let j = 1; j < pts.length; ++j)
                            ctx.lineTo(pts[j][0], pts[j][1])
                        ctx.stroke()
                        ctx.restore()
                    }
                }

                drawTendril([[w * 0.43, 28], [w * 0.422, 48], [w * 0.434, 64], [w * 0.425, 86]],
                            "#A855F7", "#F5D0FE")
                drawTendril([[w * 0.61, 26], [w * 0.602, 46], [w * 0.616, 62], [w * 0.606, 84]],
                            "#38BDF8", "#ECFEFF")
            }
        }

        RowLayout {
            anchors.fill: parent
            spacing: 0

            // Left storm-glass sidebar.
            Rectangle {
                Layout.preferredWidth: 254
                Layout.fillHeight: true
                color: win.cyberSidebarBg

                // Right-side subtle neon divider line.
                Rectangle {
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    anchors.right: parent.right
                    width: 1
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: win.cyberPurple }
                        GradientStop { position: 0.5; color: win.cyberBlue }
                        GradientStop { position: 1.0; color: "transparent" }
                    }
                    opacity: 0.45
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 18
                    spacing: 14

                    // Brand hero + live status pill.
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        Rectangle {
                            Layout.preferredWidth: 42
                            Layout.preferredHeight: 42
                            radius: 11
                            color: "transparent"
                            border.width: 1.5
                            border.color: win.cyberPurple

                            Image {
                                anchors.fill: parent
                                anchors.margins: 2
                                source: "qrc:/vox.svg"
                                fillMode: Image.PreserveAspectFit
                                smooth: true
                            }
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0

                            Label {
                                text: "VOX"
                                font.pixelSize: 20
                                font.bold: true
                                font.letterSpacing: 1.5
                            }
                            Label {
                                text: "STORM VOICE"
                                font.pixelSize: 9
                                font.bold: true
                                font.letterSpacing: 1.2
                                color: win.cyberBlue
                            }
                        }

                        Rectangle {
                            Layout.preferredHeight: 24
                            Layout.preferredWidth: statusRow.implicitWidth + 14
                            radius: Math.max(12, theme.radius)
                            color: backend.recording
                                   ? (theme.colors.red || win.cyberPurple)
                                   : (backend.busy ? win.cyberBlue : win.cyberInnerBg)
                            border.width: 1
                            border.color: backend.recording || backend.busy ? "transparent" : win.cyberBorder

                            RowLayout {
                                id: statusRow
                                anchors.centerIn: parent
                                spacing: 5

                                Rectangle {
                                    Layout.preferredWidth: 6
                                    Layout.preferredHeight: 6
                                    radius: 3
                                    color: backend.recording
                                           ? "#FFFFFF"
                                           : (backend.busy ? "#FFFFFF" : win.cyberCyan)
                                }

                                Label {
                                    id: statusText
                                    objectName: "statusLabel"
                                    text: win.phaseLabel(backend.statusPhase)
                                    font.pixelSize: 11
                                    font.bold: true
                                    color: (backend.recording || backend.busy) ? theme.accentForeground : theme.foreground
                                }
                            }
                        }
                    }

                    // Neon-framed Dictate CTA button.
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: recordButton.implicitHeight + 4
                        radius: Math.max(8, theme.radius + 2)
                        gradient: Gradient {
                            orientation: Gradient.Horizontal
                            GradientStop { position: 0.0; color: win.cyberPurple }
                            GradientStop { position: 1.0; color: win.cyberBlue }
                        }

                        Button {
                            id: recordButton
                            objectName: "recordButton"
                            anchors.fill: parent
                            anchors.margins: 2
                            topInset: 0
                            bottomInset: 0
                            text: backend.recording
                                  ? qsTr("Stop recording")
                                  : (backend.busy ? qsTr("Working...") : qsTr("Dictate"))
                            highlighted: true
                            enabled: !backend.busy
                            Material.roundedScale: theme.radius
                            font.bold: true
                            focusPolicy: Qt.NoFocus
                            onClicked: backend.toggleRecording()
                            contentItem: Label {
                                text: recordButton.text
                                font: recordButton.font
                                color: theme.accentForeground
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                            }
                        }
                    }

                    Button {
                        Layout.fillWidth: true
                        visible: backend.recording || backend.busy
                        text: qsTr("Cancel")
                        Material.roundedScale: theme.radius
                        focusPolicy: Qt.NoFocus
                        onClicked: backend.cancelOperation()
                    }

                    // Section navigation with neon indicator bar.
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 5

                        Repeater {
                            model: [
                                { index: 0, label: qsTr("History"), badge: backend.historyCount > 0 ? String(backend.historyCount) : "" },
                                { index: 1, label: qsTr("Modes"), badge: String(backend.modeCount) },
                                { index: 2, label: qsTr("Vocabulary"), badge: "" },
                                { index: 3, label: qsTr("Settings"), badge: "" },
                                { index: 4, label: qsTr("Usage"), badge: backend.totalTokensUsed > 0 ? win.formatTokens(backend.totalTokensUsed) : "" }
                            ]
                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 40
                                radius: Math.max(6, theme.radius)
                                color: win.section === modelData.index ? win.cyberHoverBg : "transparent"
                                border.width: win.section === modelData.index ? 1 : 0
                                border.color: win.cyberBorder

                                Rectangle {
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.topMargin: 8
                                    anchors.bottomMargin: 8
                                    width: 3
                                    radius: 2
                                    visible: win.section === modelData.index
                                    gradient: Gradient {
                                        GradientStop { position: 0.0; color: win.cyberPurple }
                                        GradientStop { position: 1.0; color: win.cyberCyan }
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData.label
                                        font.bold: win.section === modelData.index
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        visible: modelData.badge !== ""
                                        Layout.preferredHeight: 20
                                        Layout.preferredWidth: badgeLbl.implicitWidth + 12
                                        radius: 10
                                        color: win.cyberInnerBg
                                        border.width: 1
                                        border.color: win.cyberBorder

                                        Label {
                                            id: badgeLbl
                                            anchors.centerIn: parent
                                            text: modelData.badge
                                            font.pixelSize: 11
                                            color: win.cyberBlue
                                        }
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: win.section = modelData.index
                                }
                            }
                        }
                    }

                    Item { Layout.fillHeight: true }

                    // Storm-glass telemetry card.
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: summaryColumn.implicitHeight + 28
                        radius: win.cardRadius
                        color: win.cyberCardBg
                        border.width: 1
                        border.color: win.cyberBorder

                        Rectangle {
                            anchors.top: parent.top
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            height: 2
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: win.cyberPurple }
                                GradientStop { position: 1.0; color: win.cyberCyan }
                            }
                        }

                        ColumnLayout {
                            id: summaryColumn
                            anchors.fill: parent
                            anchors.margins: 14
                            spacing: 5

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Active mode")
                                font.pixelSize: 10
                                color: theme.colors.muted || theme.foreground
                            }
                            Label {
                                objectName: "activeModeSummary"
                                Layout.fillWidth: true
                                text: backend.activeModeName
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Language")
                                font.pixelSize: 10
                                color: theme.colors.muted || theme.foreground
                            }
                            Label {
                                Layout.fillWidth: true
                                text: win.languageLabel(backend.language)
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Pipeline")
                                font.pixelSize: 10
                                color: theme.colors.muted || theme.foreground
                            }
                            Label {
                                Layout.fillWidth: true
                                text: win.pipelineSummary()
                                font.bold: true
                                color: win.cyberBlue
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Tokens") + ": " + win.formatTokens(backend.totalTokensUsed)
                                font.pixelSize: 11
                                font.bold: backend.totalTokensUsed > 0
                                color: win.cyberCyan
                                elide: Text.ElideRight

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: win.section = 4
                                }
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Hotkey: %1").arg(backend.shortcutHint)
                                font.pixelSize: 11
                                color: win.cyberPurple
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
            }

            // Right workspace pages.
            StackLayout {
                id: pageStack
                objectName: "pageStack"
                Layout.fillWidth: true
                Layout.fillHeight: true
                currentIndex: win.section

                // Page 0: History
                Item {
                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 24
                        spacing: 14

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 12

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Dictation History")
                                font.pixelSize: 22
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Label {
                                text: qsTr("%Ln entries", "", backend.historyCount)
                                color: theme.colors.muted || theme.foreground
                            }

                            Button {
                                objectName: "testPromptButton"
                                text: qsTr("Test prompt")
                                Material.roundedScale: theme.radius
                                focusPolicy: Qt.NoFocus
                                onClicked: testDialog.open()
                            }

                            Button {
                                text: qsTr("Clear")
                                enabled: backend.historyCount > 0
                                Material.roundedScale: theme.radius
                                focusPolicy: Qt.NoFocus
                                onClicked: backend.clearHistory()
                            }
                        }

                        // Glowing horizon hairline.
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 2
                            opacity: 0.65
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: win.cyberPurple }
                                GradientStop { position: 0.45; color: win.cyberBlue }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                        }

                        // Error banner.
                        Rectangle {
                            Layout.fillWidth: true
                            visible: backend.errorMessage !== ""
                            Layout.preferredHeight: errorRow.implicitHeight + 16
                            radius: win.cardRadius
                            color: win.cyberCardBg
                            border.width: 1
                            border.color: theme.colors.red || win.cyberPurple

                            RowLayout {
                                id: errorRow
                                anchors.fill: parent
                                anchors.margins: 8
                                spacing: 10

                                Label {
                                    Layout.fillWidth: true
                                    text: backend.errorMessage
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    color: theme.colors.red || theme.foreground
                                }

                                Button {
                                    text: qsTr("Dismiss")
                                    Material.roundedScale: theme.radius
                                    focusPolicy: Qt.NoFocus
                                    onClicked: backend.clearError()
                                }
                            }
                        }

                        // Hero lightning-cloud empty state.
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: backend.historyCount === 0

                            ColumnLayout {
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 48, 460)
                                spacing: 14

                                Item {
                                    Layout.alignment: Qt.AlignHCenter
                                    Layout.preferredWidth: 118
                                    Layout.preferredHeight: 118

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 116
                                        height: 116
                                        radius: 58
                                        color: Qt.rgba(0.66, 0.33, 0.97, 0.14)
                                        border.width: 1
                                        border.color: Qt.rgba(0.22, 0.74, 0.97, 0.32)
                                    }

                                    Rectangle {
                                        anchors.centerIn: parent
                                        width: 96
                                        height: 96
                                        radius: 48
                                        color: Qt.rgba(0.22, 0.74, 0.97, 0.12)
                                    }

                                    Image {
                                        anchors.centerIn: parent
                                        width: 82
                                        height: 82
                                        source: "qrc:/vox.svg"
                                        fillMode: Image.PreserveAspectFit
                                        smooth: true
                                    }
                                }

                                Label {
                                    Layout.fillWidth: true
                                    horizontalAlignment: Text.AlignHCenter
                                    text: qsTr("No dictations yet")
                                    font.pixelSize: 20
                                    font.bold: true
                                }

                                Label {
                                    Layout.fillWidth: true
                                    horizontalAlignment: Text.AlignHCenter
                                    wrapMode: Text.Wrap
                                    color: theme.colors.muted || theme.foreground
                                    text: qsTr("Press Space or %1 to dictate, or click Test prompt to process text with agy or Codex.")
                                              .arg(backend.shortcutHint)
                                }
                            }
                        }

                        // Split history list and detail pane.
                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: backend.historyCount > 0
                            spacing: 16

                            Rectangle {
                                Layout.preferredWidth: 280
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                ListView {
                                    id: historyList
                                    objectName: "historyList"
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    clip: true
                                    spacing: 5
                                    model: backend.history
                                    currentIndex: backend.selectedHistoryIndex

                                    delegate: Rectangle {
                                        required property int index
                                        required property var modelData
                                        width: ListView.view.width
                                        height: 64
                                        radius: Math.max(6, theme.radius)
                                        color: backend.selectedHistoryIndex === index
                                               ? win.cyberHoverBg
                                               : "transparent"
                                        border.width: backend.selectedHistoryIndex === index ? 1 : 0
                                        border.color: win.cyberBorder

                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.top: parent.top
                                            anchors.bottom: parent.bottom
                                            anchors.topMargin: 10
                                            anchors.bottomMargin: 10
                                            width: 3
                                            radius: 2
                                            visible: backend.selectedHistoryIndex === index
                                            gradient: Gradient {
                                                GradientStop { position: 0.0; color: win.cyberPurple }
                                                GradientStop { position: 1.0; color: win.cyberCyan }
                                            }
                                        }

                                        ColumnLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 12
                                            anchors.rightMargin: 10
                                            anchors.topMargin: 8
                                            anchors.bottomMargin: 8
                                            spacing: 3

                                            Label {
                                                Layout.fillWidth: true
                                                text: modelData.finalText || modelData.rawText || ""
                                                textFormat: Text.PlainText
                                                elide: Text.ElideRight
                                                font.bold: backend.selectedHistoryIndex === index
                                            }

                                            RowLayout {
                                                Layout.fillWidth: true
                                                spacing: 6

                                                Label {
                                                    Layout.fillWidth: true
                                                    text: modelData.modeName || ""
                                                    font.pixelSize: 11
                                                    color: theme.colors.muted || theme.foreground
                                                    elide: Text.ElideRight
                                                }

                                                Label {
                                                    text: modelData.postProcessBackend && modelData.postProcessBackend !== "none"
                                                          ? modelData.postProcessBackend
                                                          : (modelData.transcriptionBackend || "")
                                                    font.pixelSize: 11
                                                    font.bold: true
                                                    color: win.cyberBlue
                                                }
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: backend.setSelectedHistoryIndex(index)
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 14
                                    height: 2
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0.0; color: win.cyberPurple }
                                        GradientStop { position: 1.0; color: win.cyberCyan }
                                    }
                                }

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 18
                                    spacing: 12
                                    visible: win.selectedHistoryItem !== null

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        Label {
                                            Layout.fillWidth: true
                                            text: win.selectedHistoryItem
                                                  ? (win.selectedHistoryItem.modeName + "  •  "
                                                     + win.languageLabel(win.selectedHistoryItem.language))
                                                  : ""
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }

                                        Button {
                                            text: win.showRawText ? qsTr("Show processed") : qsTr("Show raw")
                                            visible: win.selectedHistoryItem
                                                     && win.selectedHistoryItem.rawText !== ""
                                                     && win.selectedHistoryItem.rawText !== win.selectedHistoryItem.finalText
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: win.showRawText = !win.showRawText
                                        }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: win.selectedHistoryItem
                                              ? qsTr("Backends: %1 -> %2  •  %3")
                                                    .arg(win.selectedHistoryItem.transcriptionBackend || "")
                                                    .arg(win.selectedHistoryItem.postProcessBackend || "none")
                                                    .arg(win.selectedHistoryItem.timestamp || "")
                                              : ""
                                        font.pixelSize: 12
                                        color: theme.colors.muted || theme.foreground
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        visible: win.selectedHistoryItem !== null && Number(win.selectedHistoryItem.totalTokens || 0) > 0
                                        text: win.selectedHistoryItem
                                              ? qsTr("Tokens: %1 total (%2 in / %3 out)")
                                                    .arg(win.formatTokens(win.selectedHistoryItem.totalTokens))
                                                    .arg(win.formatTokens(win.selectedHistoryItem.inputTokens))
                                                    .arg(win.formatTokens(win.selectedHistoryItem.outputTokens))
                                              : ""
                                        font.pixelSize: 12
                                        font.bold: true
                                        color: win.cyberCyan
                                        elide: Text.ElideRight
                                    }

                                    ScrollView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true

                                        TextArea {
                                            readOnly: true
                                            textFormat: TextEdit.PlainText
                                            wrapMode: TextEdit.Wrap
                                            text: win.selectedHistoryItem
                                                  ? (win.showRawText && win.selectedHistoryItem.rawText !== ""
                                                     ? win.selectedHistoryItem.rawText
                                                     : win.selectedHistoryItem.finalText)
                                                  : ""
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        Button {
                                            id: copyHistoryButton
                                            text: qsTr("Copy")
                                            highlighted: true
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: backend.copyHistoryText(backend.selectedHistoryIndex,
                                                                               win.showRawText)
                                            contentItem: Label {
                                                text: copyHistoryButton.text
                                                font: copyHistoryButton.font
                                                color: theme.accentForeground
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }
                                        }

                                        Button {
                                            text: qsTr("Re-run")
                                            enabled: !backend.busy && !backend.recording
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: rerunDialog.open()
                                        }

                                        Item { Layout.fillWidth: true }

                                        Button {
                                            text: qsTr("Delete")
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: backend.deleteHistory(backend.selectedHistoryIndex)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Page 1: Modes
                Item {
                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 24
                        spacing: 14

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 12

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Prompt Modes")
                                font.pixelSize: 22
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Button {
                                text: qsTr("Reset defaults")
                                Material.roundedScale: theme.radius
                                focusPolicy: Qt.NoFocus
                                onClicked: backend.resetDefaultModes()
                            }

                            Button {
                                id: newModeButton
                                objectName: "newModeButton"
                                text: qsTr("New mode")
                                highlighted: true
                                Material.roundedScale: theme.radius
                                focusPolicy: Qt.NoFocus
                                onClicked: modeDialog.open()
                                contentItem: Label {
                                    text: newModeButton.text
                                    font: newModeButton.font
                                    color: theme.accentForeground
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 2
                            opacity: 0.65
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: win.cyberPurple }
                                GradientStop { position: 0.45; color: win.cyberBlue }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 16

                            Rectangle {
                                Layout.preferredWidth: 260
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                ListView {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    clip: true
                                    spacing: 4
                                    model: backend.modes

                                    delegate: Rectangle {
                                        required property int index
                                        required property var modelData
                                        width: ListView.view.width
                                        height: 44
                                        radius: Math.max(6, theme.radius)
                                        color: win.selectedModeIndex === index ? win.cyberHoverBg : "transparent"
                                        border.width: win.selectedModeIndex === index ? 1 : 0
                                        border.color: win.cyberBorder

                                        RowLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: 12
                                            anchors.rightMargin: 12
                                            spacing: 8

                                            Label {
                                                Layout.fillWidth: true
                                                text: modelData.name
                                                font.bold: win.selectedModeIndex === index
                                                elide: Text.ElideRight
                                            }

                                            Label {
                                                visible: modelData.active
                                                text: qsTr("Active")
                                                font.pixelSize: 11
                                                color: win.cyberCyan
                                                font.bold: true
                                            }
                                        }

                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: win.selectedModeIndex = index
                                            onDoubleClicked: backend.selectMode(modelData.id)
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 18
                                    spacing: 12
                                    visible: win.selectedModeItem !== null

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 12

                                        TextField {
                                            id: modeNameEdit
                                            Layout.fillWidth: true
                                            placeholderText: qsTr("Mode name")
                                        }

                                        Button {
                                            id: setActiveModeButton
                                            text: (win.selectedModeItem && win.selectedModeItem.active)
                                                  ? qsTr("Active mode")
                                                  : qsTr("Set active")
                                            highlighted: !(win.selectedModeItem && win.selectedModeItem.active)
                                            enabled: !(win.selectedModeItem && win.selectedModeItem.active)
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: {
                                                if (win.selectedModeItem)
                                                    backend.selectMode(win.selectedModeItem.id)
                                            }
                                            contentItem: Label {
                                                text: setActiveModeButton.text
                                                font: setActiveModeButton.font
                                                color: setActiveModeButton.highlighted
                                                       ? theme.accentForeground
                                                       : theme.foreground
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }
                                        }
                                    }

                                    ScrollView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true

                                        TextArea {
                                            id: modePromptEdit
                                            wrapMode: TextEdit.Wrap
                                            placeholderText: qsTr("Instructions sent to agy or Codex")
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        Button {
                                            id: saveModeButton
                                            text: qsTr("Save mode")
                                            highlighted: true
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: {
                                                if (win.selectedModeItem)
                                                    backend.saveMode(win.selectedModeItem.id, modeNameEdit.text,
                                                                     modePromptEdit.text)
                                            }
                                            contentItem: Label {
                                                text: saveModeButton.text
                                                font: saveModeButton.font
                                                color: theme.accentForeground
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }
                                        }

                                        Item { Layout.fillWidth: true }

                                        Button {
                                            text: qsTr("Delete mode")
                                            visible: win.selectedModeItem && !win.selectedModeItem.builtin
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: {
                                                if (win.selectedModeItem)
                                                    backend.deleteMode(win.selectedModeItem.id)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Page 2: Vocabulary
                Item {
                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 24
                        spacing: 14

                        Label {
                            Layout.fillWidth: true
                            text: qsTr("Vocabulary & Replacements")
                            font.pixelSize: 22
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 2
                            opacity: 0.65
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: win.cyberPurple }
                                GradientStop { position: 0.45; color: win.cyberBlue }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 16

                            // Recognized terms column.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Recognized terms")
                                        font.bold: true
                                        color: win.cyberBlue
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Passed to agy and Codex so names, Swedish terms, and jargon are spelled accurately.")
                                        font.pixelSize: 12
                                        wrapMode: Text.Wrap
                                        color: theme.colors.muted || theme.foreground
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        TextField {
                                            id: termField
                                            objectName: "termField"
                                            Layout.fillWidth: true
                                            placeholderText: qsTr("Add word or name")
                                            onAccepted: {
                                                if (text.trim() !== "") {
                                                    backend.addVocabularyTerm(text)
                                                    text = ""
                                                }
                                            }
                                        }

                                        Button {
                                            id: addTermButton
                                            objectName: "addTermButton"
                                            text: qsTr("Add")
                                            highlighted: true
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: {
                                                if (termField.text.trim() !== "") {
                                                    backend.addVocabularyTerm(termField.text)
                                                    termField.text = ""
                                                }
                                            }
                                            contentItem: Label {
                                                text: addTermButton.text
                                                font: addTermButton.font
                                                color: theme.accentForeground
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }
                                        }
                                    }

                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        spacing: 5
                                        model: backend.vocabularyTerms

                                        delegate: Rectangle {
                                            required property string modelData
                                            width: ListView.view.width
                                            height: 44
                                            radius: Math.max(6, theme.radius)
                                            color: win.cyberInnerBg
                                            border.width: 1
                                            border.color: win.cyberBorder

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 8

                                                Label {
                                                    Layout.fillWidth: true
                                                    text: modelData
                                                    elide: Text.ElideRight
                                                }

                                                Button {
                                                    text: qsTr("Remove")
                                                    Material.roundedScale: theme.radius
                                                    focusPolicy: Qt.NoFocus
                                                    onClicked: backend.removeVocabularyTerm(modelData)
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Word replacements column.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Word replacements")
                                        font.bold: true
                                        color: win.cyberPurple
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Deterministic rewrites applied after the backend responds.")
                                        font.pixelSize: 12
                                        wrapMode: Text.Wrap
                                        color: theme.colors.muted || theme.foreground
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        TextField {
                                            id: replaceFromField
                                            Layout.fillWidth: true
                                            placeholderText: qsTr("Heard phrase")
                                        }

                                        TextField {
                                            id: replaceToField
                                            Layout.fillWidth: true
                                            placeholderText: qsTr("Replace with")
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 8

                                        CheckBox {
                                            id: replaceCaseCheck
                                            text: qsTr("Case sensitive")
                                        }

                                        Item { Layout.fillWidth: true }

                                        Button {
                                            id: addReplacementButton
                                            text: qsTr("Add rule")
                                            highlighted: true
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: {
                                                if (replaceFromField.text.trim() !== ""
                                                    && replaceToField.text.trim() !== "") {
                                                    backend.addReplacement(replaceFromField.text, replaceToField.text,
                                                                           replaceCaseCheck.checked)
                                                    replaceFromField.text = ""
                                                    replaceToField.text = ""
                                                    replaceCaseCheck.checked = false
                                                }
                                            }
                                            contentItem: Label {
                                                text: addReplacementButton.text
                                                font: addReplacementButton.font
                                                color: theme.accentForeground
                                                horizontalAlignment: Text.AlignHCenter
                                                verticalAlignment: Text.AlignVCenter
                                            }
                                        }
                                    }

                                    ListView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true
                                        spacing: 5
                                        model: backend.replacements

                                        delegate: Rectangle {
                                            required property int index
                                            required property var modelData
                                            width: ListView.view.width
                                            height: 44
                                            radius: Math.max(6, theme.radius)
                                            color: win.cyberInnerBg
                                            border.width: 1
                                            border.color: win.cyberBorder

                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: 12
                                                anchors.rightMargin: 8
                                                spacing: 8

                                                Label {
                                                    Layout.fillWidth: true
                                                    text: modelData.from + "  ->  " + modelData.to
                                                    elide: Text.ElideRight
                                                }

                                                Button {
                                                    text: qsTr("Remove")
                                                    Material.roundedScale: theme.radius
                                                    focusPolicy: Qt.NoFocus
                                                    onClicked: backend.removeReplacement(index)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Page 3: Settings
                Item {
                    ScrollView {
                        anchors.fill: parent
                        anchors.margins: 24
                        clip: true
                        contentWidth: availableWidth

                        ColumnLayout {
                            width: parent.width
                            spacing: 14

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Settings")
                                font.pixelSize: 22
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: 2
                                opacity: 0.65
                                gradient: Gradient {
                                    orientation: Gradient.Horizontal
                                    GradientStop { position: 0.0; color: win.cyberPurple }
                                    GradientStop { position: 0.45; color: win.cyberBlue }
                                    GradientStop { position: 1.0; color: "transparent" }
                                }
                            }

                            // Language & Backends card.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: backendSettingsCol.implicitHeight + 36
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder
                                clip: true

                                Rectangle {
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 14
                                    anchors.rightMargin: 14
                                    height: 2
                                    gradient: Gradient {
                                        orientation: Gradient.Horizontal
                                        GradientStop { position: 0.0; color: win.cyberPurple }
                                        GradientStop { position: 1.0; color: win.cyberCyan }
                                    }
                                }

                                ColumnLayout {
                                    id: backendSettingsCol
                                    anchors.fill: parent
                                    anchors.margins: 18
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Backends & Language")
                                        font.bold: true
                                        color: win.cyberBlue
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Spoken language")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: languageCombo
                                            objectName: "languageCombo"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: [
                                                { value: "auto", label: qsTr("Auto (English / Swedish)") },
                                                { value: "en", label: qsTr("English") },
                                                { value: "sv", label: qsTr("Swedish") }
                                            ]
                                            currentIndex: backend.language === "en" ? 1 : (backend.language === "sv" ? 2 : 0)
                                            onActivated: backend.setLanguage(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Transcription (Stage 1)")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: sttCombo
                                            objectName: "sttCombo"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: [
                                                { value: "gemini", label: qsTr("Google Gemini API (fast combined STT)") },
                                                { value: "openai", label: qsTr("OpenAI API (fast direct STT)") },
                                                { value: "agy", label: qsTr("Antigravity CLI (agy, zero local models)") },
                                                { value: "superwhisper", label: qsTr("Superwhisper CLI") },
                                                { value: "custom", label: qsTr("Custom command") }
                                            ]
                                            currentIndex: backend.transcriptionBackend === "gemini"
                                                          ? 0
                                                          : (backend.transcriptionBackend === "openai"
                                                             ? 1
                                                             : (backend.transcriptionBackend === "agy"
                                                                ? 2
                                                                : (backend.transcriptionBackend === "superwhisper" ? 3 : 4)))
                                            onActivated: backend.setTranscriptionBackend(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("OpenAI API key")
                                            wrapMode: Text.Wrap
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 8

                                            TextField {
                                                id: openaiKeyField
                                                objectName: "openaiKeyField"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 100
                                                text: backend.openaiApiKey
                                                echoMode: win.showOpenAiKey ? TextInput.Normal : TextInput.Password
                                                placeholderText: backend.openaiKeyFromEnv
                                                                 ? qsTr("Using OPENAI_API_KEY env var")
                                                                 : qsTr("Paste API key")
                                                onEditingFinished: backend.setOpenaiApiKey(text)
                                            }

                                            Button {
                                                text: win.showOpenAiKey ? qsTr("Hide") : qsTr("Show")
                                                Material.roundedScale: theme.radius
                                                focusPolicy: Qt.NoFocus
                                                onClicked: win.showOpenAiKey = !win.showOpenAiKey
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("OpenAI model")
                                            wrapMode: Text.Wrap
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 4

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                spacing: 8

                                                ComboBox {
                                                    id: openaiModelCombo
                                                    objectName: "openaiModelCombo"
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 90
                                                    editable: true
                                                    Material.roundedScale: theme.radius
                                                    model: backend.openaiModels
                                                    currentIndex: Math.max(0, backend.openaiModels.indexOf(backend.openaiModel))
                                                    Component.onCompleted: editText = backend.openaiModel
                                                    onActivated: backend.setOpenaiModel(currentText)
                                                    onAccepted: backend.setOpenaiModel(editText)
                                                    onActiveFocusChanged: {
                                                        if (!activeFocus && editText.trim() !== ""
                                                            && editText.trim() !== backend.openaiModel)
                                                            backend.setOpenaiModel(editText)
                                                    }
                                                    Connections {
                                                        target: backend
                                                        function onConfigChanged() {
                                                            if (!openaiModelCombo.activeFocus)
                                                                openaiModelCombo.editText = backend.openaiModel
                                                        }
                                                        function onModelProbeChanged() {
                                                            if (!openaiModelCombo.activeFocus)
                                                                openaiModelCombo.editText = backend.openaiModel
                                                        }
                                                    }
                                                }

                                                Button {
                                                    objectName: "probeOpenaiButton"
                                                    text: backend.probingOpenaiModels ? qsTr("Probing...") : qsTr("Probe")
                                                    enabled: !backend.probingOpenaiModels
                                                    Material.roundedScale: theme.radius
                                                    focusPolicy: Qt.NoFocus
                                                    onClicked: backend.probeOpenaiModels(openaiKeyField.text,
                                                                                         openaiBaseUrlField.text)
                                                }
                                            }

                                            Label {
                                                objectName: "openaiPriceHintLabel"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                visible: backend.openaiModelPriceHint !== ""
                                                text: qsTr("Est. rate: %1").arg(backend.openaiModelPriceHint)
                                                textFormat: Text.PlainText
                                                font.pixelSize: 11
                                                color: win.cyberRateText
                                                wrapMode: Text.Wrap
                                            }

                                            Label {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                visible: backend.openaiProbeStatus !== ""
                                                text: backend.openaiProbeStatus
                                                textFormat: Text.PlainText
                                                font.pixelSize: 11
                                                color: theme.colors.muted || theme.foreground
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Transcription URL")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            id: openaiBaseUrlField
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            text: backend.openaiBaseUrl
                                            onEditingFinished: backend.setOpenaiBaseUrl(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "gemini"
                                                 || backend.postProcessBackend === "gemini"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Google API key")
                                            wrapMode: Text.Wrap
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 8

                                            TextField {
                                                id: geminiKeyField
                                                objectName: "geminiKeyField"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 100
                                                text: backend.geminiApiKey
                                                echoMode: win.showGeminiKey ? TextInput.Normal : TextInput.Password
                                                placeholderText: backend.geminiKeyFromEnv
                                                                 ? qsTr("Using GEMINI_API_KEY env var")
                                                                 : qsTr("Paste API key")
                                                onEditingFinished: backend.setGeminiApiKey(text)
                                            }

                                            Button {
                                                text: win.showGeminiKey ? qsTr("Hide") : qsTr("Show")
                                                Material.roundedScale: theme.radius
                                                focusPolicy: Qt.NoFocus
                                                onClicked: win.showGeminiKey = !win.showGeminiKey
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "gemini"
                                                 || backend.postProcessBackend === "gemini"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Gemini model")
                                            wrapMode: Text.Wrap
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 4

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                spacing: 8

                                                ComboBox {
                                                    id: geminiModelCombo
                                                    objectName: "geminiModelCombo"
                                                    Layout.fillWidth: true
                                                    Layout.minimumWidth: 90
                                                    editable: true
                                                    Material.roundedScale: theme.radius
                                                    model: backend.geminiModels
                                                    currentIndex: Math.max(0, backend.geminiModels.indexOf(backend.geminiModel))
                                                    Component.onCompleted: editText = backend.geminiModel
                                                    onActivated: backend.setGeminiModel(currentText)
                                                    onAccepted: backend.setGeminiModel(editText)
                                                    onActiveFocusChanged: {
                                                        if (!activeFocus && editText.trim() !== ""
                                                            && editText.trim() !== backend.geminiModel)
                                                            backend.setGeminiModel(editText)
                                                    }
                                                    Connections {
                                                        target: backend
                                                        function onConfigChanged() {
                                                            if (!geminiModelCombo.activeFocus)
                                                                geminiModelCombo.editText = backend.geminiModel
                                                        }
                                                        function onModelProbeChanged() {
                                                            if (!geminiModelCombo.activeFocus)
                                                                geminiModelCombo.editText = backend.geminiModel
                                                        }
                                                    }
                                                }

                                                Button {
                                                    objectName: "probeGeminiButton"
                                                    text: backend.probingGeminiModels ? qsTr("Probing...") : qsTr("Probe")
                                                    enabled: !backend.probingGeminiModels
                                                    Material.roundedScale: theme.radius
                                                    focusPolicy: Qt.NoFocus
                                                    onClicked: backend.probeGeminiModels(geminiKeyField.text)
                                                }
                                            }

                                            Label {
                                                objectName: "geminiPriceHintLabel"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                visible: backend.geminiModelPriceHint !== ""
                                                text: qsTr("Est. rate: %1").arg(backend.geminiModelPriceHint)
                                                textFormat: Text.PlainText
                                                font.pixelSize: 11
                                                color: win.cyberRateText
                                                wrapMode: Text.Wrap
                                            }

                                            Label {
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 0
                                                visible: backend.geminiProbeStatus !== ""
                                                text: backend.geminiProbeStatus
                                                textFormat: Text.PlainText
                                                font.pixelSize: 11
                                                color: theme.colors.muted || theme.foreground
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.transcriptionBackend === "custom"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Custom STT command")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            text: backend.customSttCommand
                                            placeholderText: qsTr("e.g. whisper-cli -f {audio}")
                                            onEditingFinished: backend.setCustomSttCommand(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Post-processor (Stage 2)")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: postCombo
                                            objectName: "postCombo"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: [
                                                { value: "none", label: qsTr("None / Combined in Stage 1") },
                                                { value: "gemini", label: qsTr("Google Gemini API (gemini)") },
                                                { value: "agy", label: qsTr("Antigravity CLI (agy)") },
                                                { value: "codex", label: qsTr("Codex CLI (codex)") }
                                            ]
                                            currentIndex: backend.postProcessBackend === "gemini"
                                                          ? 1
                                                          : (backend.postProcessBackend === "agy"
                                                             ? 2
                                                             : (backend.postProcessBackend === "codex" ? 3 : 0))
                                            onActivated: backend.setPostProcessBackend(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Antigravity model")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            text: backend.agyModel
                                            onEditingFinished: backend.setAgyModel(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Codex model")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            text: backend.codexModel
                                            placeholderText: qsTr("Default Codex model")
                                            onEditingFinished: backend.setCodexModel(text)
                                        }
                                    }
                                }
                            }

                            // Behavior & Shortcuts card.
                            Rectangle {
                                objectName: "behaviorCard"
                                Layout.fillWidth: true
                                Layout.preferredHeight: behaviorCol.implicitHeight + 36
                                radius: win.cardRadius
                                color: win.cyberCardBg
                                border.width: 1
                                border.color: win.cyberBorder
                                clip: true

                                ColumnLayout {
                                    id: behaviorCol
                                    anchors.fill: parent
                                    anchors.margins: 18
                                    spacing: 10

                                    Label {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: qsTr("Delivery & Shortcuts")
                                        font.bold: true
                                        color: win.cyberPurple
                                    }

                                    Switch {
                                        id: autoPasteSwitch
                                        objectName: "autoPasteSwitch"
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: qsTr("Auto-paste dictated text into the focused window")
                                        onToggled: backend.setAutoPaste(checked)

                                        Binding {
                                            target: autoPasteSwitch
                                            property: "checked"
                                            value: backend.autoPaste
                                            restoreMode: Binding.RestoreNone
                                        }
                                    }

                                    Switch {
                                        id: notifyOnEventsSwitch
                                        objectName: "notifyOnEventsSwitch"
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: qsTr("Show desktop notifications when recording or transcribing")
                                        onToggled: backend.setNotifyOnEvents(checked)

                                        Binding {
                                            target: notifyOnEventsSwitch
                                            property: "checked"
                                            value: backend.notifyOnEvents
                                            restoreMode: Binding.RestoreNone
                                        }
                                    }

                                    Switch {
                                        id: borderGlowSwitch
                                        objectName: "borderGlowSwitch"
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        text: qsTr("Show full-screen cyberpunk border glow while listening")
                                        onToggled: backend.setBorderGlow(checked)

                                        Binding {
                                            target: borderGlowSwitch
                                            property: "checked"
                                            value: backend.borderGlow
                                            restoreMode: Binding.RestoreNone
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: 14
                                        enabled: backend.borderGlow
                                        opacity: backend.borderGlow ? 1.0 : 0.45

                                        Label {
                                            Layout.preferredWidth: 148
                                            Layout.minimumWidth: 100
                                            text: qsTr("Lightning intensity")
                                            wrapMode: Text.Wrap
                                        }

                                        Slider {
                                            id: glowIntensitySlider
                                            objectName: "glowIntensitySlider"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 80
                                            from: 0.1
                                            to: 1.0
                                            stepSize: 0.05
                                            value: backend.glowIntensity
                                            onMoved: {
                                                win.pushLiveGlow()
                                                if (!pressed) backend.setGlowIntensity(value)
                                            }
                                            onPressedChanged: if (!pressed) backend.setGlowIntensity(value)
                                        }

                                        Label {
                                            Layout.preferredWidth: 56
                                            Layout.minimumWidth: 44
                                            horizontalAlignment: Text.AlignRight
                                            text: Math.round(glowIntensitySlider.value * 100) + "%"
                                            font.bold: true
                                            color: win.cyberCyan
                                        }
                                    }

                                    Flow {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        Layout.preferredHeight: implicitHeight
                                        spacing: 10
                                        enabled: backend.borderGlow
                                        opacity: backend.borderGlow ? 1.0 : 0.45

                                        Button {
                                            id: customizeGlowBtn
                                            objectName: "customizeGlowButton"
                                            text: (win.showGlowCustom ? "▾ " : "▸ ") + qsTr("Customize glow")
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: win.showGlowCustom = !win.showGlowCustom
                                        }

                                        Switch {
                                            id: glowPreviewSwitch
                                            objectName: "glowPreviewSwitch"
                                            height: Math.max(customizeGlowBtn.implicitHeight, implicitHeight)
                                            text: qsTr("Preview glow")
                                            onToggled: backend.setGlowPreviewActive(checked)

                                            Binding {
                                                target: glowPreviewSwitch
                                                property: "checked"
                                                value: backend.glowPreviewActive
                                                restoreMode: Binding.RestoreNone
                                            }
                                        }
                                    }

                                    Flow {
                                        id: glowPreviewPhaseFlow
                                        objectName: "glowPreviewPhaseFlow"
                                        visible: backend.glowPreviewActive && backend.borderGlow
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        Layout.preferredHeight: implicitHeight
                                        spacing: 8

                                        Button {
                                            objectName: "previewListeningButton"
                                            text: qsTr("Listening")
                                            highlighted: backend.glowPreviewPhase === "listening"
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: backend.setGlowPreviewPhase("listening")
                                        }

                                        Button {
                                            objectName: "previewTranscribingButton"
                                            text: qsTr("Transcribing")
                                            highlighted: backend.glowPreviewPhase === "transcribing"
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: backend.setGlowPreviewPhase("transcribing")
                                        }

                                        Button {
                                            objectName: "previewDoneButton"
                                            text: qsTr("Completed")
                                            highlighted: backend.glowPreviewPhase === "done"
                                            Material.roundedScale: theme.radius
                                            focusPolicy: Qt.NoFocus
                                            onClicked: backend.setGlowPreviewPhase("done")
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: win.showGlowCustom && backend.borderGlow
                                        spacing: 8

                                        GlowPositionControl {
                                            id: topMarginControl
                                            label: qsTr("Top margin")
                                            sliderName: "glowTopMarginSlider"
                                            maximum: backend.maxGlowMargin
                                            value: backend.glowTopMargin
                                            onPreview: win.pushLiveGlow()
                                            onCommit: win.commitMargins()
                                        }

                                        GlowPositionControl {
                                            id: bottomMarginControl
                                            label: qsTr("Bottom margin")
                                            sliderName: "glowBottomMarginSlider"
                                            maximum: backend.maxGlowMargin
                                            value: backend.glowBottomMargin
                                            onPreview: win.pushLiveGlow()
                                            onCommit: win.commitMargins()
                                        }

                                        GlowPositionControl {
                                            id: glowInsetControl
                                            label: qsTr("Edge inset")
                                            sliderName: "glowInsetSlider"
                                            maximum: 40
                                            value: backend.glowInset
                                            onPreview: win.pushLiveGlow()
                                            onCommit: backend.setGlowInset(value)
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            wrapMode: Text.Wrap
                                            text: qsTr("Leave space for the taskbar or desktop panels. Edge inset applies inside these margins.")
                                            color: theme.colors.muted || theme.foreground
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 14

                                            Label {
                                                Layout.preferredWidth: 148
                                                Layout.minimumWidth: 100
                                                text: qsTr("Corner rounding")
                                                wrapMode: Text.Wrap
                                            }

                                            Slider {
                                                id: glowCornerSlider
                                                objectName: "glowCornerSlider"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 80
                                                from: 0
                                                to: 120
                                                stepSize: 2
                                                value: backend.glowCornerRadius
                                                onMoved: {
                                                    win.pushLiveGlow()
                                                    if (!pressed) backend.setGlowCornerRadius(value)
                                                }
                                                onPressedChanged: if (!pressed) backend.setGlowCornerRadius(value)
                                            }

                                            Label {
                                                Layout.preferredWidth: 56
                                                Layout.minimumWidth: 44
                                                horizontalAlignment: Text.AlignRight
                                                text: Math.round(glowCornerSlider.value) + " px"
                                                font.bold: true
                                                color: win.cyberCyan
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 14

                                            Label {
                                                Layout.preferredWidth: 148
                                                Layout.minimumWidth: 100
                                                text: qsTr("Border thickness")
                                                wrapMode: Text.Wrap
                                            }

                                            Slider {
                                                id: glowThicknessSlider
                                                objectName: "glowThicknessSlider"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 80
                                                from: 0.30
                                                to: 1.30
                                                stepSize: 0.05
                                                value: backend.glowBorderScale
                                                onMoved: {
                                                    win.pushLiveGlow()
                                                    if (!pressed) backend.setGlowBorderScale(value)
                                                }
                                                onPressedChanged: if (!pressed) backend.setGlowBorderScale(value)
                                            }

                                            Label {
                                                Layout.preferredWidth: 56
                                                Layout.minimumWidth: 44
                                                horizontalAlignment: Text.AlignRight
                                                text: Math.round(glowThicknessSlider.value * 100) + "%"
                                                font.bold: true
                                                color: win.cyberCyan
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 14

                                            Label {
                                                Layout.preferredWidth: 148
                                                Layout.minimumWidth: 100
                                                text: qsTr("Orbit speed")
                                                wrapMode: Text.Wrap
                                            }

                                            Slider {
                                                id: glowOrbitSlider
                                                objectName: "glowOrbitSlider"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 80
                                                from: 0.05
                                                to: 1.50
                                                stepSize: 0.05
                                                value: backend.glowOrbitSpeed
                                                onMoved: {
                                                    win.pushLiveGlow()
                                                    if (!pressed) backend.setGlowOrbitSpeed(value)
                                                }
                                                onPressedChanged: if (!pressed) backend.setGlowOrbitSpeed(value)
                                            }

                                            Label {
                                                Layout.preferredWidth: 56
                                                Layout.minimumWidth: 44
                                                horizontalAlignment: Text.AlignRight
                                                text: glowOrbitSlider.value.toFixed(2) + "x"
                                                font.bold: true
                                                color: win.cyberCyan
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0
                                            spacing: 14

                                            Label {
                                                Layout.preferredWidth: 148
                                                Layout.minimumWidth: 100
                                                text: qsTr("Fade-out duration")
                                                wrapMode: Text.Wrap
                                            }

                                            Slider {
                                                id: glowFadeSlider
                                                objectName: "glowFadeSlider"
                                                Layout.fillWidth: true
                                                Layout.minimumWidth: 80
                                                from: 200
                                                to: 2500
                                                stepSize: 50
                                                value: backend.glowFadeMs
                                                onMoved: {
                                                    win.pushLiveGlow()
                                                    if (!pressed) backend.setGlowFadeMs(Math.round(value))
                                                }
                                                onPressedChanged: if (!pressed) backend.setGlowFadeMs(Math.round(value))
                                            }

                                            Label {
                                                Layout.preferredWidth: 56
                                                Layout.minimumWidth: 44
                                                horizontalAlignment: Text.AlignRight
                                                text: Math.round(glowFadeSlider.value) + " ms"
                                                font.bold: true
                                                color: win.cyberCyan
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 0

                                            Item { Layout.fillWidth: true }

                                            Button {
                                                objectName: "resetGlowDefaultsButton"
                                                text: qsTr("Reset defaults")
                                                Material.roundedScale: theme.radius
                                                focusPolicy: Qt.NoFocus
                                                onClicked: backend.resetGlowDefaults()
                                            }
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: backend.isWindows
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 160
                                            text: qsTr("Push-to-talk key")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: pttKeyCombo
                                            objectName: "pttKeyCombo"
                                            Layout.fillWidth: true
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: win.pttKeyModel
                                            currentIndex: {
                                                for (let i = 0; i < win.pttKeyModel.length; ++i) {
                                                    if (win.pttKeyModel[i].value === backend.pttKey)
                                                        return i
                                                }
                                                return 0
                                            }
                                            onActivated: backend.setPttKey(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: backend.isWindows
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 160
                                            text: qsTr("Second push-to-talk key")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: pttKey2Combo
                                            objectName: "pttKey2Combo"
                                            Layout.fillWidth: true
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: win.pttKeyModel
                                            currentIndex: {
                                                for (let i = 0; i < win.pttKeyModel.length; ++i) {
                                                    if (win.pttKeyModel[i].value === backend.pttKey2)
                                                        return i
                                                }
                                                return win.pttKeyModel.length - 1
                                            }
                                            onActivated: backend.setPttKey2(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.isWindows
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Toggle dictation hotkey")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: toggleHotkeyCombo
                                            objectName: "toggleHotkeyCombo"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: win.toggleHotkeyModel
                                            currentIndex: {
                                                for (let i = 0; i < win.toggleHotkeyModel.length; ++i) {
                                                    if (win.toggleHotkeyModel[i].value === backend.toggleHotkey)
                                                        return i
                                                }
                                                return 0
                                            }
                                            onActivated: backend.setToggleHotkey(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        visible: backend.isWindows
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 170
                                            Layout.minimumWidth: 110
                                            text: qsTr("Open window hotkey")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: openHotkeyCombo
                                            objectName: "openHotkeyCombo"
                                            Layout.fillWidth: true
                                            Layout.minimumWidth: 100
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: win.openHotkeyModel
                                            currentIndex: {
                                                for (let i = 0; i < win.openHotkeyModel.length; ++i) {
                                                    if (win.openHotkeyModel[i].value === backend.openHotkey)
                                                        return i
                                                }
                                                return 0
                                            }
                                            onActivated: backend.setOpenHotkey(currentValue)
                                        }
                                    }

                                    Label {
                                        id: hotkeyWarningLabel
                                        objectName: "hotkeyWarningLabel"
                                        visible: backend.isWindows && backend.hotkeyWarning.length > 0
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        wrapMode: Text.Wrap
                                        color: theme.colors.orange || theme.colors.red
                                        font.pixelSize: 12
                                        text: backend.hotkeyWarning
                                    }

                                    Switch {
                                        visible: backend.traySupported
                                        Layout.fillWidth: true
                                        text: qsTr("Start Vox minimized to system tray on sign-in")
                                        checked: backend.launchAtStartup
                                        onToggled: backend.setLaunchAtStartup(checked)
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        wrapMode: Text.Wrap
                                        color: theme.colors.muted || theme.foreground
                                        font.pixelSize: 12
                                        text: backend.isWindows
                                              ? qsTr("Global toggle: %1  •  Open Vox window: %2").arg(backend.shortcutHint).arg(backend.openHotkeyDisplay)
                                              : qsTr("Global Hyprland toggle: %1  •  Open Vox window: Super+Alt+V").arg(backend.shortcutHint)
                                    }
                                }
                            }
                        }
                    }
                }

                // Page 4: Token Usage
                Item {
                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 24
                        spacing: 14

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 12

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Token Usage")
                                font.pixelSize: 22
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Label {
                                text: qsTr("%Ln requests", "", backend.totalRequests)
                                color: theme.colors.muted || theme.foreground
                            }

                            Button {
                                objectName: "resetUsageButton"
                                text: qsTr("Reset")
                                enabled: backend.modelUsage.length > 0
                                Material.roundedScale: theme.radius
                                focusPolicy: Qt.NoFocus
                                onClicked: backend.resetUsage()
                            }
                        }

                        // Glowing horizon hairline.
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.preferredHeight: 2
                            opacity: 0.65
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: win.cyberPurple }
                                GradientStop { position: 0.45; color: win.cyberBlue }
                                GradientStop { position: 1.0; color: "transparent" }
                            }
                        }

                        // KPI summary cards.
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 12

                            Repeater {
                                model: [
                                    { label: qsTr("Total tokens"), val: win.formatTokens(backend.totalTokensUsed), accent: win.cyberCyan },
                                    { label: qsTr("Input tokens"), val: win.formatTokens(backend.totalInputTokens), accent: win.cyberPurple },
                                    { label: qsTr("Output tokens"), val: win.formatTokens(backend.totalOutputTokens), accent: win.cyberBlue }
                                ]
                                delegate: Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.preferredHeight: 84
                                    radius: win.cardRadius
                                    color: win.cyberCardBg
                                    border.width: 1
                                    border.color: win.cyberBorder

                                    Rectangle {
                                        anchors.top: parent.top
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.leftMargin: 12
                                        anchors.rightMargin: 12
                                        height: 2
                                        color: modelData.accent
                                    }

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 14
                                        spacing: 4

                                        Label {
                                            text: modelData.label
                                            font.pixelSize: 11
                                            color: theme.colors.muted || theme.foreground
                                        }

                                        Label {
                                            text: modelData.val
                                            font.pixelSize: 22
                                            font.bold: true
                                            color: modelData.accent
                                        }
                                    }
                                }
                            }
                        }

                        // Per-model usage breakdown card.
                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            radius: win.cardRadius
                            color: win.cyberCardBg
                            border.width: 1
                            border.color: win.cyberBorder

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 18
                                spacing: 12

                                Label {
                                    Layout.fillWidth: true
                                    text: qsTr("Per-model breakdown")
                                    font.bold: true
                                    color: win.cyberBlue
                                }

                                // Empty state.
                                Item {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    visible: backend.modelUsage.length === 0

                                    ColumnLayout {
                                        anchors.centerIn: parent
                                        width: Math.min(parent.width - 32, 420)
                                        spacing: 10

                                        Label {
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignHCenter
                                            text: qsTr("No token usage recorded yet")
                                            font.pixelSize: 16
                                            font.bold: true
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            horizontalAlignment: Text.AlignHCenter
                                            wrapMode: Text.Wrap
                                            color: theme.colors.muted || theme.foreground
                                            text: qsTr("Usage counts per model appear here automatically when dictations run through the OpenAI API, Codex, or agy.")
                                        }
                                    }
                                }

                                ScrollView {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    visible: backend.modelUsage.length > 0
                                    clip: true

                                    ColumnLayout {
                                        width: parent.width
                                        spacing: 10

                                        Repeater {
                                            model: backend.modelUsage
                                            delegate: Rectangle {
                                                required property var modelData
                                                readonly property real share: Math.max(
                                                    0.04,
                                                    Math.min(1.0, Number(modelData.totalTokens || 0) / win.maxModelTokens()))

                                                Layout.fillWidth: true
                                                Layout.preferredHeight: modelUsageCol.implicitHeight + 24
                                                radius: Math.max(6, theme.radius)
                                                color: win.cyberInnerBg
                                                border.width: 1
                                                border.color: win.cyberBorder

                                                ColumnLayout {
                                                    id: modelUsageCol
                                                    anchors.fill: parent
                                                    anchors.margins: 12
                                                    spacing: 7

                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        spacing: 8

                                                        Label {
                                                            text: modelData.model || ""
                                                            font.bold: true
                                                            font.pixelSize: 14
                                                            elide: Text.ElideRight
                                                        }

                                                        Rectangle {
                                                            Layout.preferredHeight: 20
                                                            Layout.preferredWidth: backendTag.implicitWidth + 12
                                                            radius: 10
                                                            color: win.cyberHoverBg
                                                            border.width: 1
                                                            border.color: win.cyberBorder

                                                            Label {
                                                                id: backendTag
                                                                anchors.centerIn: parent
                                                                text: modelData.backend || ""
                                                                font.pixelSize: 10
                                                                font.bold: true
                                                                color: win.cyberBlue
                                                            }
                                                        }

                                                        Item { Layout.fillWidth: true }

                                                        Label {
                                                            text: win.formatTokens(modelData.totalTokens)
                                                            font.bold: true
                                                            font.pixelSize: 15
                                                            color: win.cyberCyan
                                                        }
                                                    }

                                                    Rectangle {
                                                        Layout.fillWidth: true
                                                        Layout.preferredHeight: 5
                                                        radius: 2.5
                                                        color: win.cyberHoverBg

                                                        Rectangle {
                                                            width: Math.max(8, parent.width * share)
                                                            height: parent.height
                                                            radius: 2.5
                                                            gradient: Gradient {
                                                                orientation: Gradient.Horizontal
                                                                GradientStop { position: 0.0; color: win.cyberPurple }
                                                                GradientStop { position: 1.0; color: win.cyberCyan }
                                                            }
                                                        }
                                                    }

                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        spacing: 14

                                                        Label {
                                                            text: qsTr("In %1  •  Out %2")
                                                                      .arg(win.formatTokens(modelData.inputTokens))
                                                                      .arg(win.formatTokens(modelData.outputTokens))
                                                            font.pixelSize: 11
                                                            color: theme.colors.muted || theme.foreground
                                                        }

                                                        Label {
                                                            visible: Number(modelData.audioInputTokens || 0) > 0
                                                                     || Number(modelData.textInputTokens || 0) > 0
                                                            text: qsTr("Audio %1  •  Text %2")
                                                                      .arg(win.formatTokens(modelData.audioInputTokens))
                                                                      .arg(win.formatTokens(modelData.textInputTokens))
                                                            font.pixelSize: 11
                                                            color: win.cyberPurple
                                                        }

                                                        Item { Layout.fillWidth: true }

                                                        Label {
                                                            visible: Number(modelData.audioSeconds || 0) > 0
                                                            text: qsTr("%1 audio").arg(win.formatAudioTime(modelData.audioSeconds))
                                                            font.pixelSize: 11
                                                            color: theme.colors.muted || theme.foreground
                                                        }

                                                        Label {
                                                            text: qsTr("%1 req").arg(String(modelData.requests || 0))
                                                            font.pixelSize: 11
                                                            font.bold: true
                                                            color: win.cyberBlue
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Keyboard shortcuts popup.
    Popup {
        id: help
        objectName: "help"
        anchors.centerIn: Overlay.overlay
        modal: true
        focus: true
        padding: 24
        background: Rectangle {
            color: win.cyberWindowBg
            border.color: win.cyberPurple
            border.width: 1
            radius: win.cardRadius

            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 12
                anchors.rightMargin: 12
                height: 2
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: win.cyberPurple }
                    GradientStop { position: 1.0; color: win.cyberCyan }
                }
            }
        }

        ColumnLayout {
            spacing: 8
            LayoutMirroring.enabled: win.rightToLeft
            LayoutMirroring.childrenInherit: true

            Label {
                text: qsTr("Keyboard Shortcuts")
                font.bold: true
                font.pixelSize: 16
            }

            Repeater {
                model: [
                    { keys: "Space / Ctrl+R", action: qsTr("Start or stop dictation") },
                    { keys: "Escape", action: qsTr("Cancel active recording or job") },
                    { keys: "1 - 5", action: qsTr("Switch between History, Modes, Vocabulary, Settings, Usage") },
                    { keys: "Up / Down", action: qsTr("Select history entry") },
                    { keys: "C", action: qsTr("Copy selected entry") },
                    { keys: "? / F1", action: qsTr("Show or hide the shortcuts") },
                    { keys: "Q / Ctrl+Q", action: qsTr("Quit") }
                ]
                delegate: RowLayout {
                    required property var modelData
                    spacing: 24

                    Label {
                        Layout.preferredWidth: 130
                        text: modelData.keys
                        color: win.cyberBlue
                        font.bold: true
                    }
                    Label { text: modelData.action }
                }
            }
        }
    }

    // Create new mode dialog.
    Dialog {
        id: modeDialog
        objectName: "modeDialog"
        anchors.centerIn: Overlay.overlay
        modal: true
        title: qsTr("New Mode")
        Material.roundedScale: theme.radius
        background: Rectangle {
            color: win.cyberWindowBg
            border.color: win.cyberPurple
            border.width: 1
            radius: win.cardRadius
        }
        standardButtons: Dialog.Ok | Dialog.Cancel
        onOpened: {
            newModeName.text = ""
            newModePrompt.text = ""
            newModeName.forceActiveFocus()
        }
        onAccepted: {
            if (newModeName.text.trim() !== "") {
                backend.saveMode("", newModeName.text, newModePrompt.text)
                win.selectedModeIndex = Math.max(0, backend.modes.length - 1)
            }
        }

        ColumnLayout {
            implicitWidth: 380
            spacing: 10
            LayoutMirroring.enabled: win.rightToLeft
            LayoutMirroring.childrenInherit: true

            TextField {
                id: newModeName
                Layout.fillWidth: true
                placeholderText: qsTr("Mode name")
            }

            TextArea {
                id: newModePrompt
                Layout.fillWidth: true
                Layout.preferredHeight: 110
                wrapMode: TextEdit.Wrap
                placeholderText: qsTr("Instructions sent to agy or Codex")
            }
        }
    }

    // Re-run history item dialog.
    Dialog {
        id: rerunDialog
        objectName: "rerunDialog"
        anchors.centerIn: Overlay.overlay
        modal: true
        title: qsTr("Re-run Dictation")
        Material.roundedScale: theme.radius
        background: Rectangle {
            color: win.cyberWindowBg
            border.color: win.cyberPurple
            border.width: 1
            radius: win.cardRadius
        }
        standardButtons: Dialog.Ok | Dialog.Cancel
        onOpened: rerunModeCombo.forceActiveFocus()
        onAccepted: {
            backend.rerunHistory(backend.selectedHistoryIndex, rerunModeCombo.currentValue,
                                 rerunBackendCombo.currentValue)
        }

        ColumnLayout {
            implicitWidth: 380
            spacing: 10
            LayoutMirroring.enabled: win.rightToLeft
            LayoutMirroring.childrenInherit: true

            Label {
                Layout.fillWidth: true
                text: qsTr("Mode")
            }

            ComboBox {
                id: rerunModeCombo
                Layout.fillWidth: true
                Material.roundedScale: theme.radius
                textRole: "name"
                valueRole: "id"
                model: backend.modes
            }

            Label {
                Layout.fillWidth: true
                text: qsTr("Backend")
            }

            ComboBox {
                id: rerunBackendCombo
                Layout.fillWidth: true
                Material.roundedScale: theme.radius
                textRole: "label"
                valueRole: "value"
                model: [
                    { value: "gemini", label: qsTr("Google Gemini API (gemini)") },
                    { value: "agy", label: qsTr("Antigravity CLI (agy)") },
                    { value: "codex", label: qsTr("Codex CLI (codex)") }
                ]
            }
        }
    }

    // Test prompt dialog.
    Dialog {
        id: testDialog
        objectName: "testDialog"
        anchors.centerIn: Overlay.overlay
        modal: true
        title: qsTr("Test Prompt Pipeline")
        Material.roundedScale: theme.radius
        background: Rectangle {
            color: win.cyberWindowBg
            border.color: win.cyberPurple
            border.width: 1
            radius: win.cardRadius
        }
        standardButtons: Dialog.Ok | Dialog.Cancel
        onOpened: testInput.forceActiveFocus()
        onAccepted: {
            if (testInput.text.trim() !== "")
                backend.processTestText(testInput.text, testModeCombo.currentValue, testBackendCombo.currentValue)
        }

        ColumnLayout {
            implicitWidth: 420
            spacing: 10
            LayoutMirroring.enabled: win.rightToLeft
            LayoutMirroring.childrenInherit: true

            TextArea {
                id: testInput
                Layout.fillWidth: true
                Layout.preferredHeight: 100
                wrapMode: TextEdit.Wrap
                placeholderText: qsTr("Enter sample speech text in English or Swedish")
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 10

                ComboBox {
                    id: testModeCombo
                    Layout.fillWidth: true
                    Material.roundedScale: theme.radius
                    textRole: "name"
                    valueRole: "id"
                    model: backend.modes
                }

                ComboBox {
                    id: testBackendCombo
                    Layout.fillWidth: true
                    Material.roundedScale: theme.radius
                    textRole: "label"
                    valueRole: "value"
                    model: [
                        { value: "gemini", label: "Gemini" },
                        { value: "agy", label: "agy" },
                        { value: "codex", label: "codex" }
                    ]
                }
            }
        }
    }
}
