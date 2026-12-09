import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    property string displayedPhase: "listening"
    readonly property bool isTranscribing: displayedPhase === "transcribing"
    readonly property bool isDone: displayedPhase === "done"
    readonly property bool isError: displayedPhase === "error"
    readonly property bool isHidden: glow.phase === "hidden"

    property real phaseMix: isTranscribing ? 1.0 : 0.0
    property real cloudExpand: isError ? 1.0 : 0.0
    property real borderEnergy: isDone ? 0.82 : (isError ? 0.22 : 1.0)
    property real errorMix: isError ? 1.0 : 0.0
    property real connectMix: (isTranscribing || isDone) ? 1.0 : 0.0
    property real waveClock: 0.0

    Behavior on phaseMix {
        NumberAnimation { duration: 360; easing.type: Easing.InOutQuad }
    }
    Behavior on cloudExpand {
        NumberAnimation { duration: 320; easing.type: Easing.InOutQuad }
    }
    Behavior on borderEnergy {
        NumberAnimation { duration: 420; easing.type: Easing.InOutQuad }
    }
    Behavior on errorMix {
        NumberAnimation { duration: 280; easing.type: Easing.InOutQuad }
    }
    Behavior on connectMix {
        NumberAnimation { duration: 520; easing.type: Easing.InOutCubic }
    }

    onPhaseMixChanged: storm.phaseMix = phaseMix
    onCloudExpandChanged: storm.cloudExpand = cloudExpand
    onBorderEnergyChanged: storm.borderEnergy = borderEnergy
    onErrorMixChanged: storm.errorMix = errorMix
    onConnectMixChanged: storm.connectMix = connectMix

    // Keep the last status visible while the overlay fades out.
    Binding {
        root.displayedPhase: glow.phase
        when: !root.isHidden
        restoreMode: Binding.RestoreNone
    }

    Connections {
        target: glow
        function onGlowIntensityChanged() {
            storm.lightningStrength = glow.glowIntensity
        }
        function onGlowInsetChanged() {
            storm.inset = glow.glowInset
        }
        function onGlowCornerRadiusChanged() {
            storm.cornerRadius = glow.glowCornerRadius
        }
        function onGlowBorderScaleChanged() {
            storm.borderScale = glow.glowBorderScale
        }
    }

    FrameAnimation {
        id: frameAnim
        running: overlayLayer.opacity > 0.001 || !root.isHidden
        onTriggered: {
            const dt = Math.min(frameAnim.frameTime, 0.05)
            const noiseRate = root.isError ? 0.35 : ((root.isTranscribing || root.isDone) ? 0.32 : 0.85)
            root.waveClock = root.waveClock + dt
            storm.elapsedTime = storm.elapsedTime + dt * noiseRate
            if (root.connectMix > 0.001) {
                storm.orbitAngle = (storm.orbitAngle + dt * glow.glowOrbitSpeed * 6.2831853) % 6.2831853
            }
        }
    }

    Component.onCompleted: {
        storm.phaseMix = phaseMix
        storm.cloudExpand = cloudExpand
        storm.borderEnergy = borderEnergy
        storm.errorMix = errorMix
        storm.connectMix = connectMix
        storm.lightningStrength = glow.glowIntensity
        storm.inset = glow.glowInset
        storm.cornerRadius = glow.glowCornerRadius
        storm.borderScale = glow.glowBorderScale
        storm.intensity = overlayLayer.opacity
    }

    Item {
        id: overlayLayer
        anchors.fill: parent
        opacity: root.isHidden ? 0.0 : 1.0

        Behavior on opacity {
            NumberAnimation {
                duration: root.isHidden ? glow.glowFadeMs : 80
                easing.type: root.isHidden ? Easing.InOutSine : Easing.OutCubic
            }
        }

        onOpacityChanged: {
            storm.intensity = opacity
            if (root.isHidden && opacity === 0.0)
                glow.notifyFadeOutFinished()
        }

        // Native GPU StormItem is parented into stormHost by runGlowOverlay().
        // On Windows, render via QRhi/D3D11 ShaderEffect using compiled qsb shader.
        Item {
            id: stormHost
            objectName: "stormHost"
            anchors.fill: parent

            ShaderEffect {
                id: winStormShader
                anchors.fill: parent
                visible: Qt.platform.os === "windows" && overlayLayer.opacity > 0.001
                fragmentShader: Qt.platform.os === "windows" ? "qrc:/shaders/storm.frag.qsb" : ""

                property vector2d u_resolution: Qt.vector2d(Math.max(1, width), Math.max(1, height))
                property real u_dpr: 1.0
                property real u_time: storm.elapsedTime
                property real u_phase: storm.phaseMix
                property real u_intensity: 1.0
                property real u_lightningStrength: storm.lightningStrength
                property real u_cloudExpand: storm.cloudExpand
                property real u_borderEnergy: storm.borderEnergy
                property real u_errorMix: storm.errorMix
                property real u_previewBackdrop: storm.previewBackdrop ? 1.0 : 0.0
                property real u_inset: storm.inset
                property real u_cornerRadius: storm.cornerRadius
                property real u_borderScale: storm.borderScale
                property real u_orbitAngle: storm.orbitAngle
                property real u_connectMix: storm.connectMix
            }
        }

        // Center the status on the screen beneath the camera notch and top bar.
        Item {
            id: cloudHud
            anchors.top: parent.top
            anchors.topMargin: 48
            width: parent.width
            height: root.isError ? Math.max(54, errorRow.implicitHeight + 8) : 46

            Row {
                visible: !root.isError
                anchors.centerIn: parent
                spacing: 11

                Image {
                    anchors.verticalCenter: parent.verticalCenter
                    source: "qrc:/vox.svg"
                    width: 30
                    height: 30
                    sourceSize: Qt.size(64, 64)
                    smooth: true
                    scale: root.isDone ? 1.0 : 0.96 + 0.06 * Math.sin(root.waveClock * (root.isTranscribing ? 5.0 : 2.6))
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 1

                    Text {
                        text: {
                            if (root.isDone)
                                return qsTr("Completed")
                            return root.isTranscribing ? qsTr("Transcribing...") : qsTr("Listening")
                        }
                        color: root.isDone || root.isTranscribing ? "#E0F2FE" : "#F5F3FF"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.3
                    }

                    Text {
                        visible: !root.isDone && glow.modeName.length > 0
                        text: glow.modeName
                        textFormat: Text.PlainText
                        width: Math.min(implicitWidth, root.width * 0.45)
                        elide: Text.ElideRight
                        color: root.isTranscribing ? "#67E8F9" : "#C4B5FD"
                        font.pixelSize: 11
                        font.weight: Font.Medium
                    }
                }

                Row {
                    visible: !root.isDone
                    anchors.verticalCenter: parent.verticalCenter
                    height: 20
                    spacing: 3.5

                    Repeater {
                        model: 5

                        delegate: Rectangle {
                            required property int index

                            readonly property real rate: root.isTranscribing ? 8.2 : 4.2
                            readonly property real phase: index * 1.05
                            readonly property real wave: 0.5 + 0.5 * Math.sin(root.waveClock * rate + phase)

                            width: 3
                            height: 6 + wave * 14
                            radius: 1.5
                            anchors.verticalCenter: parent.verticalCenter
                            color: {
                                if (root.isTranscribing)
                                    return index % 2 === 0 ? "#22D3EE" : "#C084FC"
                                return index % 2 === 0 ? "#C084FC" : "#38BDF8"
                            }
                            opacity: 0.72 + wave * 0.28
                        }
                    }
                }
            }

            Row {
                id: errorRow
                visible: root.isError
                anchors.centerIn: parent
                spacing: 12

                Image {
                    anchors.verticalCenter: parent.verticalCenter
                    source: "qrc:/vox.svg"
                    width: 32
                    height: 32
                    sourceSize: Qt.size(64, 64)
                    smooth: true
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.min(360, root.width * 0.45)
                    spacing: 3

                    Text {
                        text: qsTr("Error")
                        color: "#FDA4AF"
                        font.pixelSize: 11
                        font.weight: Font.Bold
                    }

                    Text {
                        visible: glow.message.length > 0
                        width: parent.width
                        text: glow.message
                        textFormat: Text.PlainText
                        color: "#FFE4E6"
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        lineHeight: 1.18
                    }
                }
            }
        }
    }
}
