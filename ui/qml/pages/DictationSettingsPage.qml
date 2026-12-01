import QtQuick 2.6
import Sailfish.Silica 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property string dictationState: "loading"
    property string detail
    property int requestGeneration
    property bool dictationEnabled: true
    property bool settingsLoaded
    property bool saving
    property string speechLanguage
    property string speechModel

    DBusInterface {
        id: bus

        service: "org.freedesktop.DBus"
        path: "/org/freedesktop/DBus"
        iface: "org.freedesktop.DBus"
        propertiesEnabled: false
        signalsEnabled: false
    }

    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
        signalsEnabled: false
    }

    function hasName(names, name) {
        return Array.isArray(names) && names.indexOf(name) >= 0
    }

    function hasModels(models) {
        if (!models)
            return false
        if (Array.isArray(models))
            return models.length > 0
        if (typeof models === "object")
            return Object.keys(models).length > 0
        return false
    }

    DBusInterface {
        id: speech

        service: "org.mkiol.Speech"
        path: "/"
        iface: "org.freedesktop.DBus.Properties"
        propertiesEnabled: false
        signalsEnabled: false
    }

    DBusInterface {
        id: speechApplication

        service: "org.mkiol.dsnote"
        path: "/org/mkiol/dsnote"
        iface: "org.freedesktop.Application"
        propertiesEnabled: false
        signalsEnabled: false
    }

    function current(generation) {
        return generation === root.requestGeneration && root.status === PageStatus.Active
    }

    function fail(generation) {
        if (current(generation)) {
            root.dictationState = "error"
            root.detail = qsTr("Could not check Speech Note.")
        }
    }

    function missing(generation) {
        if (current(generation)) {
            root.dictationState = "missing"
            root.detail = qsTr("Install Speech Note to use offline dictation.")
        }
    }

    function entryDisplay(entries, id) {
        if (!id || !entries || typeof entries !== "object")
            return id || ""
        var entry = entries[id]
        return Array.isArray(entry) && entry.length > 1 && entry[1] ? entry[1] : id
    }

    function readSpeechProperties(generation, models) {
        if (!current(generation)) return
        var languageSent = speech.typedCall("Get", [
            {type: "s", value: "org.mkiol.Speech"},
            {type: "s", value: "DefaultSttLang"}
        ], function(language) {
            if (!current(generation)) return
            var modelSent = speech.typedCall("Get", [
                {type: "s", value: "org.mkiol.Speech"},
                {type: "s", value: "DefaultSttModel"}
            ], function(model) {
                if (!current(generation)) return
                var languagesSent = speech.typedCall("Get", [
                    {type: "s", value: "org.mkiol.Speech"},
                    {type: "s", value: "SttLangs"}
                ], function(languages) {
                    if (!current(generation)) return
                    root.speechLanguage = entryDisplay(languages, String(language))
                    root.speechModel = entryDisplay(models, String(model))
                }, function() { fail(generation) })
                if (!languagesSent) fail(generation)
            }, function() { fail(generation) })
            if (!modelSent) fail(generation)
        }, function() { fail(generation) })
        if (!languageSent) fail(generation)
    }

    function readSpeech(generation) {
        if (!current(generation)) return
        // Do not call GetAll here. Speech Note can abort while its model map is empty.
        var stateSent = speech.typedCall("Get", [
            {type: "s", value: "org.mkiol.Speech"},
            {type: "s", value: "State"}
        ], function(serviceState) {
            if (!current(generation)) return
            var taskSent = speech.typedCall("Get", [
                {type: "s", value: "org.mkiol.Speech"},
                {type: "s", value: "CurrentTask"}
            ], function(currentTask) {
                if (!current(generation)) return
                var modelsSent = speech.typedCall("Get", [
                    {type: "s", value: "org.mkiol.Speech"},
                    {type: "s", value: "SttModels"}
                ], function(models) {
                    if (!current(generation)) return
                    var hasModel = hasModels(models)
                    var busy = Number(serviceState) !== 3 || Number(currentTask) >= 0
                    root.dictationState = hasModel ? (busy ? "busy" : "ready") : "model"
                    root.speechLanguage = ""
                    root.speechModel = ""
                    if (hasModel && busy)
                        root.detail = qsTr("Speech Note is currently busy.")
                    else if (hasModel)
                        root.detail = qsTr("Speech Note is ready. Audio is processed on this phone.")
                    else
                        root.detail = qsTr("Download a speech model in Speech Note to enable dictation.")
                    if (hasModel)
                        readSpeechProperties(generation, models)
                }, function() { fail(generation) })
                if (!modelsSent) fail(generation)
            }, function() { fail(generation) })
            if (!taskSent) fail(generation)
        }, function() { fail(generation) })
        if (!stateSent) fail(generation)
    }

    function load() {
        var generation = ++root.requestGeneration
        root.settingsLoaded = false
        root.saving = false
        root.dictationState = "loading"
        root.detail = ""
        root.speechLanguage = ""
        root.speechModel = ""
        var sent = manager.typedCall("GetDictationEnabled", [], function(enabled) {
            if (!current(generation)) return
            root.dictationEnabled = enabled === true
            root.settingsLoaded = true
            checkSpeech(generation)
        }, function() {
            if (current(generation)) {
                root.dictationState = "error"
                root.detail = qsTr("Could not read the dictation setting.")
            }
        })
        if (!sent) {
            root.dictationState = "error"
            root.detail = qsTr("Could not read the dictation setting.")
        }
    }

    function checkSpeech(generation) {
        if (!current(generation)) return
        if (!root.dictationEnabled) {
            root.dictationState = "disabled"
            root.detail = qsTr("Dictation is disabled.")
            root.speechLanguage = ""
            root.speechModel = ""
            return
        }
        var sent = bus.typedCall("ListActivatableNames", [], function(names) {
            if (!current(generation)) return
            if (hasName(names, "org.mkiol.Speech")) {
                readSpeech(generation)
                return
            }
            var namesSent = bus.typedCall("ListNames", [], function(activeNames) {
                if (!current(generation)) return
                if (hasName(activeNames, "org.mkiol.Speech"))
                    readSpeech(generation)
                else
                    missing(generation)
            }, function() { fail(generation) })
            if (!namesSent) fail(generation)
        }, function() { fail(generation) })
        if (!sent) fail(generation)
    }

    function setDictationEnabled(enabled) {
        if (!root.settingsLoaded || root.saving || root.status !== PageStatus.Active)
            return
        var generation = ++root.requestGeneration
        root.saving = true
        var sent = manager.typedCall("SetDictationEnabled", [{type: "b", value: enabled}], function(success) {
            if (!current(generation)) return
            root.saving = false
            if (success === true) {
                root.dictationEnabled = enabled
                root.dictationState = "loading"
                checkSpeech(generation)
            } else {
                root.dictationState = "error"
                root.detail = qsTr("Could not change dictation setting.")
            }
        }, function() {
            if (current(generation)) {
                root.saving = false
                root.dictationState = "error"
                root.detail = qsTr("Could not change dictation setting.")
            }
        })
        if (!sent) {
            root.saving = false
            root.dictationState = "error"
            root.detail = qsTr("Could not change dictation setting.")
        }
    }

    function openSpeechNote() {
        if (!root.dictationEnabled)
            return
        // The application D-Bus service is present in the service-enabled build.
        function failed() {
            if (root.status === PageStatus.Active) {
                root.dictationState = "error"
                root.detail = qsTr("Could not open Speech Note.")
            }
        }
        var sent = speechApplication.typedCall("Activate", [{type: "a{sv}", value: {}}], function() {}, failed)
        if (!sent) failed()
    }

    onStatusChanged: {
        if (status === PageStatus.Active)
            load()
        else
            ++requestGeneration
    }

    Connections {
        target: Qt.application
        onActiveChanged: {
            if (Qt.application.active && root.status === PageStatus.Active)
                root.load()
        }
    }

    SilicaFlickable {
        anchors.fill: parent
        contentHeight: content.height + Theme.paddingLarge

        PullDownMenu {
            MenuItem {
                text: qsTr("Open Speech Note")
                enabled: root.dictationEnabled && (root.dictationState === "ready"
                         || root.dictationState === "model" || root.dictationState === "busy")
                onClicked: root.openSpeechNote()
            }
            MenuItem {
                text: qsTr("Check again")
                enabled: root.dictationState !== "loading" && !root.saving
                onClicked: root.load()
            }
        }

        VerticalScrollDecorator {}

        Column {
            id: content

            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader { title: qsTr("Dictation") }

            SectionHeader { text: qsTr("Offline voice input") }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                wrapMode: Text.Wrap
                text: qsTr("Notification replies and watch apps use Speech Note for offline dictation. Speech recognition runs entirely on this phone.")
                color: Theme.primaryColor
            }

            TextSwitch {
                width: parent.width
                text: qsTr("Dictation")
                description: qsTr("Use Speech Note for notification replies and watch apps.")
                enabled: root.settingsLoaded && !root.saving
                automaticCheck: false
                checked: root.dictationEnabled
                onClicked: root.setDictationEnabled(!root.dictationEnabled)
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                visible: root.speechLanguage.length > 0 && root.dictationEnabled
                text: qsTr("Language: %1").arg(root.speechLanguage)
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                visible: root.speechModel.length > 0 && root.dictationEnabled
                text: qsTr("Model: %1").arg(root.speechModel)
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                wrapMode: Text.Wrap
                text: {
                    if (root.dictationState === "loading")
                        return qsTr("Checking Speech Note…")
                    return root.detail
                }
                color: root.dictationState === "ready" ? Theme.highlightColor : Theme.secondaryColor
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: root.dictationEnabled && (root.dictationState === "missing" || root.dictationState === "model")
                text: {
                    if (root.dictationState === "missing")
                        return qsTr("Get Speech Note")
                    return qsTr("Download a model")
                }
                onClicked: {
                    if (root.dictationState === "missing")
                        Qt.openUrlExternally("https://openrepos.net/content/mkiol/speech-note")
                    else
                        root.openSpeechNote()
                }
            }
        }
    }
}
