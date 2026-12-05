import QtQuick

Item {
    id: root
    width: 1280
    height: 720

    readonly property bool isTranscribing: glow.phase === "transcribing"
    readonly property bool isHidden: glow.phase === "hidden"

    // Cyberpunk neon purple/blue palette, shifting cooler electric cyan when transcribing.
    readonly property color primaryColor: isTranscribing ? "#00E5FF" : "#9D4EDD"
    readonly property color secondaryColor: isTranscribing ? "#8B5CF6" : "#3A86FF"
    readonly property color highlightColor: isTranscribing ? "#7DF9FF" : "#E0AAFF"

    property real pulse: 0.0
    property real sweep: 0.0

    SequentialAnimation on pulse {
        running: !root.isHidden
        loops: Animation.Infinite
        NumberAnimation {
            from: 0.0
            to: 1.0
            duration: root.isTranscribing ? 520 : 1100
            easing.type: Easing.InOutSine
        }
        NumberAnimation {
            from: 1.0
            to: 0.0
            duration: root.isTranscribing ? 520 : 1100
            easing.type: Easing.InOutSine
        }
    }

    NumberAnimation on sweep {
        running: !root.isHidden
        loops: Animation.Infinite
        from: 0.0
        to: 1.0
        duration: root.isTranscribing ? 1400 : 2800
    }

    // Optional dark backdrop only in offscreen screenshot captures.
    Rectangle {
        anchors.fill: parent
        visible: glow.previewBackdrop
        color: "#090b12"
    }

    Item {
        id: glowLayer
        anchors.fill: parent
        opacity: root.isHidden ? 0.0 : 1.0

        Behavior on opacity {
            NumberAnimation {
                duration: 220
                easing.type: Easing.InOutQuad
            }
        }

        onOpacityChanged: {
            if (root.isHidden && opacity === 0.0)
                glow.notifyFadeOutFinished()
        }

        readonly property real breathOpacity: 0.62 + 0.38 * root.pulse
        readonly property int outerDepth: Math.round(52 + 16 * root.pulse)
        readonly property int midDepth: Math.round(16 + 6 * root.pulse)

        // Wide atmospheric edge bloom (top, bottom, left, right).
        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: glowLayer.outerDepth
            opacity: 0.42 * glowLayer.breathOpacity
            gradient: Gradient {
                GradientStop { position: 0.0; color: root.primaryColor }
                GradientStop { position: 0.35; color: Qt.rgba(root.secondaryColor.r, root.secondaryColor.g, root.secondaryColor.b, 0.35) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: glowLayer.outerDepth
            opacity: 0.42 * glowLayer.breathOpacity
            gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.65; color: Qt.rgba(root.primaryColor.r, root.primaryColor.g, root.primaryColor.b, 0.35) }
                GradientStop { position: 1.0; color: root.secondaryColor }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            width: glowLayer.outerDepth
            opacity: 0.42 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: root.secondaryColor }
                GradientStop { position: 0.35; color: Qt.rgba(root.primaryColor.r, root.primaryColor.g, root.primaryColor.b, 0.35) }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: glowLayer.outerDepth
            opacity: 0.42 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.65; color: Qt.rgba(root.secondaryColor.r, root.secondaryColor.g, root.secondaryColor.b, 0.35) }
                GradientStop { position: 1.0; color: root.primaryColor }
            }
        }

        // Intense inner neon edge aura.
        Rectangle {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            height: glowLayer.midDepth
            opacity: 0.72 * glowLayer.breathOpacity
            gradient: Gradient {
                GradientStop { position: 0.0; color: root.highlightColor }
                GradientStop { position: 0.35; color: root.primaryColor }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            anchors.right: parent.right
            height: glowLayer.midDepth
            opacity: 0.72 * glowLayer.breathOpacity
            gradient: Gradient {
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.65; color: root.secondaryColor }
                GradientStop { position: 1.0; color: root.highlightColor }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.left: parent.left
            width: glowLayer.midDepth
            opacity: 0.72 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: root.highlightColor }
                GradientStop { position: 0.35; color: root.secondaryColor }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: parent.right
            width: glowLayer.midDepth
            opacity: 0.72 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.65; color: root.primaryColor }
                GradientStop { position: 1.0; color: root.highlightColor }
            }
        }

        // Sweeping neon highlights racing along opposing edges.
        Rectangle {
            y: 0
            x: (parent.width + width) * root.sweep - width
            width: Math.max(220, parent.width * 0.28)
            height: 6
            opacity: 0.9 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.5; color: root.highlightColor }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        Rectangle {
            y: parent.height - height
            x: parent.width - (parent.width + width) * root.sweep
            width: Math.max(220, parent.width * 0.28)
            height: 6
            opacity: 0.9 * glowLayer.breathOpacity
            gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0.0; color: "transparent" }
                GradientStop { position: 0.5; color: root.secondaryColor }
                GradientStop { position: 1.0; color: "transparent" }
            }
        }

        // Crisp 2px outer neon hairline border.
        Rectangle {
            anchors.fill: parent
            color: "transparent"
            border.width: 2
            border.color: root.highlightColor
            opacity: 0.78 * glowLayer.breathOpacity
        }
    }
}
