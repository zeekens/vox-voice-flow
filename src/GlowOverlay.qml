import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    readonly property bool isTranscribing: glow.phase === "transcribing"
    readonly property bool isDone: glow.phase === "done"
    readonly property bool isError: glow.phase === "error"
    readonly property bool isHidden: glow.phase === "hidden"
    readonly property bool showPreview: (isDone || isError) && glow.message.length > 0

    property real phaseMix: isTranscribing ? 1.0 : 0.0
    property real cloudExpand: (isDone || isError) ? 1.0 : 0.0
    property real borderEnergy: isDone ? 0.14 : (isError ? 0.22 : 1.0)
    property real errorMix: isError ? 1.0 : 0.0
    property real waveClock: 0.0

    Behavior on phaseMix {
        NumberAnimation { duration: 360; easing.type: Easing.InOutQuad }
    }
    Behavior on cloudExpand {
        NumberAnimation { duration: 320; easing.type: Easing.InOutQuad }
    }
    Behavior on borderEnergy {
        NumberAnimation { duration: 380; easing.type: Easing.InOutQuad }
    }
    Behavior on errorMix {
        NumberAnimation { duration: 280; easing.type: Easing.InOutQuad }
    }

    onPhaseMixChanged: storm.phaseMix = phaseMix
    onCloudExpandChanged: storm.cloudExpand = cloudExpand
    onBorderEnergyChanged: storm.borderEnergy = borderEnergy
    onErrorMixChanged: storm.errorMix = errorMix

    Connections {
        target: glow
        function onGlowIntensityChanged() {
            storm.lightningStrength = glow.glowIntensity
        }
    }

    FrameAnimation {
        id: frameAnim
        running: overlayLayer.opacity > 0.001 || !root.isHidden
        onTriggered: {
            const dt = Math.min(frameAnim.frameTime, 0.05)
            root.waveClock = root.waveClock + dt
            storm.elapsedTime = storm.elapsedTime + dt
        }
    }

    Component.onCompleted: {
        storm.phaseMix = phaseMix
        storm.cloudExpand = cloudExpand
        storm.borderEnergy = borderEnergy
        storm.errorMix = errorMix
        storm.lightningStrength = glow.glowIntensity
        storm.intensity = overlayLayer.opacity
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
            storm.intensity = opacity
            if (root.isHidden && opacity === 0.0)
                glow.notifyFadeOutFinished()
        }

        // Native GPU StormItem is parented into stormHost by runGlowOverlay().
        Item {
            id: stormHost
            objectName: "stormHost"
            anchors.fill: parent
        }

        // Storm-cloud HUD shifted below the MacBook camera notch / top bar (32px).
        Item {
            id: cloudHud
            anchors.top: parent.top
            anchors.topMargin: 42
            anchors.horizontalCenter: parent.horizontalCenter
            implicitWidth: root.showPreview ? previewRow.implicitWidth + 16 : activeRow.implicitWidth + 12
            implicitHeight: root.showPreview ? Math.max(54, previewRow.implicitHeight + 8)
                                             : Math.max(46, activeRow.implicitHeight)

            // Active listening / transcribing layout inside cloud belly.
            Row {
                id: activeRow
                visible: !root.showPreview
                anchors.centerIn: parent
                spacing: 11

                Image {
                    anchors.verticalCenter: parent.verticalCenter
                    source: "qrc:/vox.svg"
                    width: 30
                    height: 30
                    sourceSize: Qt.size(64, 64)
                    smooth: true
                    scale: 0.96 + 0.06 * Math.sin(root.waveClock * (root.isTranscribing ? 5.0 : 2.6))
                }

                Column {
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 1

                    Text {
                        text: root.isTranscribing ? qsTr("Transcribing...") : qsTr("Listening")
                        color: root.isTranscribing ? "#E0F2FE" : "#F5F3FF"
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        font.letterSpacing: 0.3
                    }

                    Text {
                        visible: glow.modeName.length > 0
                        text: glow.modeName
                        color: root.isTranscribing ? "#67E8F9" : "#C4B5FD"
                        font.pixelSize: 11
                        font.weight: Font.Medium
                    }
                }

                Row {
                    anchors.verticalCenter: parent.verticalCenter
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

            // Baked-in completion / error preview inside the expanded dark storm cloud.
            Row {
                id: previewRow
                visible: root.showPreview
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

                    Row {
                        width: parent.width
                        spacing: 8

                        Text {
                            text: root.isError ? qsTr("Error") : qsTr("Pasted")
                            color: root.isError ? "#FDA4AF" : "#67E8F9"
                            font.pixelSize: 11
                            font.weight: Font.Bold
                        }

                        Text {
                            visible: glow.modeName.length > 0 && !root.isError
                            text: glow.modeName
                            color: "#C4B5FD"
                            font.pixelSize: 11
                        }

                        Text {
                            visible: glow.tokens > 0 && !root.isError
                            text: qsTr("%1 tok").arg(String(glow.tokens))
                            color: "#38BDF8"
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                        }
                    }

                    Text {
                        width: parent.width
                        text: glow.message
                        color: root.isError ? "#FFE4E6" : "#F8FAFC"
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
