import QtQuick
import QtQuick.Controls
import QtQuick.Controls.Material
import QtQuick.Layouts

ApplicationWindow {
    id: win
    width: 980
    height: 680
    minimumWidth: 720
    minimumHeight: 500
    visible: true
    title: "Vox"
    color: theme.background

    Material.theme: theme.light ? Material.Light : Material.Dark
    Material.accent: theme.accent
    Material.background: theme.background
    Material.foreground: theme.foreground

    readonly property bool rightToLeft: Qt.application.layoutDirection === Qt.RightToLeft
    property int section: 0
    property int selectedModeIndex: 0
    property bool showRawText: false
    property bool showOpenAiKey: false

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
    Shortcut { sequence: "Ctrl+1"; onActivated: win.section = 0 }
    Shortcut { sequence: "Ctrl+2"; onActivated: win.section = 1 }
    Shortcut { sequence: "Ctrl+3"; onActivated: win.section = 2 }
    Shortcut { sequence: "Ctrl+4"; onActivated: win.section = 3 }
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

        RowLayout {
            anchors.fill: parent
            spacing: 0

            // Left navigation sidebar.
            Rectangle {
                Layout.preferredWidth: 236
                Layout.fillHeight: true
                color: theme.colors.lighter_background || theme.background

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 16
                    spacing: 14

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10

                        Label {
                            text: "Vox"
                            font.pixelSize: 22
                            font.bold: true
                        }

                        Item { Layout.fillWidth: true }

                        Rectangle {
                            Layout.preferredHeight: 24
                            Layout.preferredWidth: statusText.implicitWidth + 16
                            radius: Math.min(4, theme.radius)
                            color: backend.recording
                                   ? (theme.colors.red || theme.accent)
                                   : (backend.busy ? theme.accent : (theme.colors.selection || theme.background))

                            Label {
                                id: statusText
                                objectName: "statusLabel"
                                anchors.centerIn: parent
                                text: win.phaseLabel(backend.statusPhase)
                                font.pixelSize: 11
                                font.bold: true
                                color: (backend.recording || backend.busy) ? theme.accentForeground : theme.foreground
                            }
                        }
                    }

                    Button {
                        id: recordButton
                        objectName: "recordButton"
                        Layout.fillWidth: true
                        text: backend.recording
                              ? qsTr("Stop recording")
                              : (backend.busy ? qsTr("Working...") : qsTr("Dictate"))
                        highlighted: true
                        enabled: !backend.busy
                        Material.roundedScale: theme.radius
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

                    Button {
                        Layout.fillWidth: true
                        visible: backend.recording || backend.busy
                        text: qsTr("Cancel")
                        Material.roundedScale: theme.radius
                        focusPolicy: Qt.NoFocus
                        onClicked: backend.cancelOperation()
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 4

                        Repeater {
                            model: [
                                { index: 0, label: qsTr("History"), badge: backend.historyCount > 0 ? String(backend.historyCount) : "" },
                                { index: 1, label: qsTr("Modes"), badge: String(backend.modeCount) },
                                { index: 2, label: qsTr("Vocabulary"), badge: "" },
                                { index: 3, label: qsTr("Settings"), badge: "" }
                            ]
                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredHeight: 38
                                radius: Math.min(4, theme.radius)
                                color: win.section === modelData.index ? (theme.colors.selection || theme.accent) : "transparent"

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12
                                    anchors.rightMargin: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: modelData.label
                                        font.bold: win.section === modelData.index
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        visible: modelData.badge !== ""
                                        text: modelData.badge
                                        font.pixelSize: 12
                                        color: theme.colors.muted || theme.foreground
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

                    // Active pipeline summary card.
                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: summaryColumn.implicitHeight + 24
                        radius: theme.radius
                        color: theme.background
                        border.color: theme.colors.selection || theme.foreground

                        ColumnLayout {
                            id: summaryColumn
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 6

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Active mode")
                                font.pixelSize: 11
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
                                font.pixelSize: 11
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
                                font.pixelSize: 11
                                color: theme.colors.muted || theme.foreground
                            }
                            Label {
                                Layout.fillWidth: true
                                text: win.pipelineSummary()
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Hotkey: %1").arg(backend.shortcutHint)
                                font.pixelSize: 11
                                color: theme.accent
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
                        spacing: 16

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

                        // Error banner.
                        Rectangle {
                            Layout.fillWidth: true
                            visible: backend.errorMessage !== ""
                            Layout.preferredHeight: errorRow.implicitHeight + 16
                            radius: theme.radius
                            color: theme.colors.lighter_background || theme.background
                            border.color: theme.colors.red || theme.accent

                            RowLayout {
                                id: errorRow
                                anchors.fill: parent
                                anchors.margins: 8
                                spacing: 10

                                Label {
                                    Layout.fillWidth: true
                                    text: backend.errorMessage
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

                        // Empty state when no dictations exist yet.
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            visible: backend.historyCount === 0

                            ColumnLayout {
                                anchors.centerIn: parent
                                width: Math.min(parent.width - 48, 440)
                                spacing: 12

                                Label {
                                    Layout.fillWidth: true
                                    horizontalAlignment: Text.AlignHCenter
                                    text: qsTr("No dictations yet")
                                    font.pixelSize: 18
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
                                Layout.preferredWidth: 270
                                Layout.fillHeight: true
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ListView {
                                    id: historyList
                                    objectName: "historyList"
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    clip: true
                                    spacing: 4
                                    model: backend.history
                                    currentIndex: backend.selectedHistoryIndex

                                    delegate: Rectangle {
                                        required property int index
                                        required property var modelData
                                        width: ListView.view.width
                                        height: 62
                                        radius: Math.min(4, theme.radius)
                                        color: backend.selectedHistoryIndex === index
                                               ? (theme.colors.selection || theme.accent)
                                               : "transparent"

                                        ColumnLayout {
                                            anchors.fill: parent
                                            anchors.margins: 10
                                            spacing: 2

                                            Label {
                                                Layout.fillWidth: true
                                                text: modelData.finalText || modelData.rawText || ""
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
                                                    color: theme.accent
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
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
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

                                    ScrollView {
                                        Layout.fillWidth: true
                                        Layout.fillHeight: true
                                        clip: true

                                        TextArea {
                                            readOnly: true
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
                        spacing: 16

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

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 16

                            Rectangle {
                                Layout.preferredWidth: 260
                                Layout.fillHeight: true
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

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
                                        radius: Math.min(4, theme.radius)
                                        color: win.selectedModeIndex === index
                                               ? (theme.colors.selection || theme.accent)
                                               : "transparent"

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
                                                color: theme.accent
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
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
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
                        spacing: 16

                        Label {
                            Layout.fillWidth: true
                            text: qsTr("Vocabulary & Replacements")
                            font.pixelSize: 22
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            spacing: 16

                            // Recognized terms column.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.fillHeight: true
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Recognized terms")
                                        font.bold: true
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
                                        spacing: 4
                                        model: backend.vocabularyTerms

                                        delegate: Rectangle {
                                            required property string modelData
                                            width: ListView.view.width
                                            height: 44
                                            radius: Math.min(4, theme.radius)
                                            color: theme.background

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
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Word replacements")
                                        font.bold: true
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
                                        spacing: 4
                                        model: backend.replacements

                                        delegate: Rectangle {
                                            required property int index
                                            required property var modelData
                                            width: ListView.view.width
                                            height: 44
                                            radius: Math.min(4, theme.radius)
                                            color: theme.background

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
                            spacing: 16

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Settings")
                                font.pixelSize: 22
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            // Language & Backends card.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: backendSettingsCol.implicitHeight + 32
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    id: backendSettingsCol
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 12

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Backends & Language")
                                        font.bold: true
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Spoken language")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: languageCombo
                                            objectName: "languageCombo"
                                            Layout.fillWidth: true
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
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Transcription (Stage 1)")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: sttCombo
                                            objectName: "sttCombo"
                                            Layout.fillWidth: true
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: [
                                                { value: "openai", label: qsTr("OpenAI API (fast direct STT)") },
                                                { value: "agy", label: qsTr("Antigravity CLI (agy, zero local models)") },
                                                { value: "superwhisper", label: qsTr("Superwhisper CLI") },
                                                { value: "custom", label: qsTr("Custom command") }
                                            ]
                                            currentIndex: backend.transcriptionBackend === "openai"
                                                          ? 0
                                                          : (backend.transcriptionBackend === "agy"
                                                             ? 1
                                                             : (backend.transcriptionBackend === "superwhisper" ? 2 : 3))
                                            onActivated: backend.setTranscriptionBackend(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("OpenAI API key")
                                            wrapMode: Text.Wrap
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: 8

                                            TextField {
                                                objectName: "openaiKeyField"
                                                Layout.fillWidth: true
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
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("OpenAI model")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            text: backend.openaiModel
                                            onEditingFinished: backend.setOpenaiModel(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: backend.transcriptionBackend === "openai"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Transcription URL")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            text: backend.openaiBaseUrl
                                            onEditingFinished: backend.setOpenaiBaseUrl(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        visible: backend.transcriptionBackend === "custom"
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Custom STT command")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            text: backend.customSttCommand
                                            placeholderText: qsTr("e.g. whisper-cli -f {audio}")
                                            onEditingFinished: backend.setCustomSttCommand(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Post-processor (Stage 2)")
                                            wrapMode: Text.Wrap
                                        }

                                        ComboBox {
                                            id: postCombo
                                            objectName: "postCombo"
                                            Layout.fillWidth: true
                                            Material.roundedScale: theme.radius
                                            textRole: "label"
                                            valueRole: "value"
                                            model: [
                                                { value: "none", label: qsTr("None / Combined in Stage 1") },
                                                { value: "agy", label: qsTr("Antigravity CLI (agy)") },
                                                { value: "codex", label: qsTr("Codex CLI (codex)") }
                                            ]
                                            currentIndex: backend.postProcessBackend === "agy"
                                                          ? 1
                                                          : (backend.postProcessBackend === "codex" ? 2 : 0)
                                            onActivated: backend.setPostProcessBackend(currentValue)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Antigravity model")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            text: backend.agyModel
                                            onEditingFinished: backend.setAgyModel(text)
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 16

                                        Label {
                                            Layout.preferredWidth: 200
                                            text: qsTr("Codex model")
                                            wrapMode: Text.Wrap
                                        }

                                        TextField {
                                            Layout.fillWidth: true
                                            text: backend.codexModel
                                            placeholderText: qsTr("Default Codex model")
                                            onEditingFinished: backend.setCodexModel(text)
                                        }
                                    }
                                }
                            }

                            // Behavior & Shortcuts card.
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: behaviorCol.implicitHeight + 32
                                radius: theme.radius
                                color: theme.colors.lighter_background || theme.background

                                ColumnLayout {
                                    id: behaviorCol
                                    anchors.fill: parent
                                    anchors.margins: 16
                                    spacing: 10

                                    Label {
                                        Layout.fillWidth: true
                                        text: qsTr("Delivery & Shortcuts")
                                        font.bold: true
                                    }

                                    Switch {
                                        Layout.fillWidth: true
                                        text: qsTr("Auto-paste dictated text into the focused window")
                                        checked: backend.autoPaste
                                        onToggled: backend.setAutoPaste(checked)
                                    }

                                    Switch {
                                        Layout.fillWidth: true
                                        text: qsTr("Show desktop notifications when recording or transcribing")
                                        checked: backend.notifyOnEvents
                                        onToggled: backend.setNotifyOnEvents(checked)
                                    }

                                    Switch {
                                        objectName: "borderGlowSwitch"
                                        Layout.fillWidth: true
                                        text: qsTr("Show full-screen cyberpunk border glow while listening")
                                        checked: backend.borderGlow
                                        onToggled: backend.setBorderGlow(checked)
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        wrapMode: Text.Wrap
                                        color: theme.colors.muted || theme.foreground
                                        font.pixelSize: 12
                                        text: qsTr("Global Hyprland toggle: %1  •  Open Vox window: Super+Alt+V").arg(backend.shortcutHint)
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
            color: theme.background
            border.color: theme.colors.selection || theme.foreground
            radius: theme.radius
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
                    { keys: "1 - 4", action: qsTr("Switch between History, Modes, Vocabulary, Settings") },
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
                        color: theme.accent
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
            color: theme.background
            border.color: theme.colors.selection || theme.foreground
            radius: theme.radius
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
            color: theme.background
            border.color: theme.colors.selection || theme.foreground
            radius: theme.radius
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
            color: theme.background
            border.color: theme.colors.selection || theme.foreground
            radius: theme.radius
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
                        { value: "agy", label: "agy" },
                        { value: "codex", label: "codex" }
                    ]
                }
            }
        }
    }
}
