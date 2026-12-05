import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    readonly property bool isTranscribing: glow.phase === "transcribing"
    readonly property bool isHidden: glow.phase === "hidden"

    property real phaseMix: isTranscribing ? 1.0 : 0.0
    property real waveClock: 0.0

    Behavior on phaseMix {
        NumberAnimation {
            duration: 360
            easing.type: Easing.InOutQuad
        }
    }

    onPhaseMixChanged: storm.phaseMix = phaseMix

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

        // Cloud HUD integrated seamlessly into the top storm cloud belly (no hard box/border).
        Item {
            id: cloudHud
            anchors.top: parent.top
            anchors.topMargin: 12
            anchors.horizontalCenter: parent.horizontalCenter
            implicitWidth: hudRow.implicitWidth + 12
            implicitHeight: Math.max(46, hudRow.implicitHeight)

            Row {
                id: hudRow
                anchors.centerIn: parent
                spacing: 11

                Image {
                    id: logoMark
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
        }
    }
}
