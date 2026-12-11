import QtQuick

Item {
    id: effect
    required property string phase
    required property bool animating
    readonly property bool listening: phase === "listening"
    readonly property bool processing: phase === "transcribing"
    readonly property bool done: phase === "done"
    readonly property bool error: phase === "error"
    readonly property color accent: error ? "#ff6253" : done ? "#38ffbd" : "#26dfff"
    property real age: 0
    property real time: 0
    property real turns: 0
    property real voice: 0

    // Keep motion continuous across phase changes, including the final fade.
    onAnimatingChanged: {
        if (!animating) {
            age = 0
            time = 0
            turns = 0
            voice = 0
        }
    }

    FrameAnimation {
        id: clock
        running: effect.animating && !glow.reducedMotion
        property real pending: 0
        property real remainder: 0
        onRunningChanged: {
            pending = 0
            remainder = 0
        }
        onTriggered: {
            // Limit full-screen shader updates to 30 Hz, including on high-refresh displays.
            pending += frameTime
            if (pending + remainder < 1 / 30)
                return
            remainder = (pending + remainder) % (1 / 30)
            const dt = Math.min(0.08, pending)
            pending = 0
            effect.age += dt
            const target = glow.voiceLevel(effect.age)
            const response = target > effect.voice ? 16 : 5
            effect.voice += (target - effect.voice) * (1 - Math.exp(-dt * response))
            effect.time += dt * (effect.listening ? 0.78 + 0.68 * effect.voice : 0.54)
            effect.turns = (effect.turns + dt * glow.glowOrbitSpeed * (effect.listening ? 0.62 : 1)) % 1
        }
    }

    Rectangle {
        anchors.fill: parent
        visible: storm.previewBackdrop
        color: "#0c0d17"
    }

    ShaderEffect {
        objectName: "windowsLightning"
        anchors.fill: parent
        fragmentShader: "qrc:/shaders/storm.frag.qsb"

        property vector4d u_screen: Qt.vector4d(Math.max(1, width), Math.max(1, height), effect.time, effect.voice)
        property vector4d u_border: Qt.vector4d(glow.glowInset, glow.glowCornerRadius,
                                                 1 + (glow.glowBorderScale - 0.6) * 1.05, glow.glowIntensity)
        property vector4d u_badge: Qt.vector4d(pill.width / 2, pill.y + pill.height / 2, pill.height / 2, effect.turns)
        property vector4d u_state: Qt.vector4d(effect.processing ? 1 : 0, effect.done ? 1 : 0, effect.error ? 1 : 0,
                                                glow.reducedMotion ? 1 : Math.min(1, 0.32 + effect.age * 4.5))
    }

    Rectangle {
        id: pill
        objectName: "windowsBadge"
        anchors.horizontalCenter: parent.horizontalCenter
        y: glow.glowInset + 20
        width: status.width + 36
        height: Math.max(41, status.height + 20)
        radius: height / 2
        gradient: Gradient {
            orientation: Gradient.Horizontal
            GradientStop { position: 0; color: effect.error ? "#ff2470" : "#c136ff" }
            GradientStop { position: 0.5; color: effect.accent }
            GradientStop { position: 1; color: effect.error ? "#ff952a" : "#6864ff" }
        }

        Rectangle {
            anchors.fill: parent
            anchors.margins: 1
            color: "#f50b1020"
            radius: height / 2
        }

        Row {
            id: status
            anchors.centerIn: parent
            spacing: 10

            Item {
                width: 16
                height: 18
                anchors.verticalCenter: parent.verticalCenter

                Row {
                    visible: effect.listening || effect.processing
                    anchors.centerIn: parent
                    spacing: 1.5
                    height: 18
                    Repeater {
                        model: 5
                        delegate: Rectangle {
                            required property int index
                            anchors.verticalCenter: parent.verticalCenter
                            width: 1.5
                            height: [4, 10, 15, 8, 5][index] * (0.82 + 0.38 * effect.voice)
                            radius: width / 2
                            color: effect.accent
                        }
                    }
                }
                Text {
                    visible: effect.done || effect.error
                    anchors.centerIn: parent
                    text: effect.done ? "✓" : "!"
                    color: effect.accent
                    font.pixelSize: 17
                    font.bold: true
                }
            }

            Text {
                id: title
                anchors.verticalCenter: parent.verticalCenter
                text: effect.error ? qsTr("Error") : effect.done ? qsTr("Completed")
                      : effect.processing ? qsTr("Transcribing...") : qsTr("Listening")
                color: "#fafbff"
                font.pixelSize: 14
                font.bold: true
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: effect.error ? glow.message : effect.done ? "" : glow.modeName
                visible: text.length > 0
                textFormat: Text.PlainText
                width: Math.max(0, Math.min(implicitWidth, Math.min(620, effect.width - 32) - title.width - 72))
                wrapMode: effect.error ? Text.Wrap : Text.NoWrap
                maximumLineCount: effect.error ? 2 : 1
                elide: Text.ElideRight
                color: effect.error ? "#ffd5cf" : "#bcbfcc"
                font.pixelSize: 14
            }
        }
    }
}
