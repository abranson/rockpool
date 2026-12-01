import QtQuick 2.6
import Sailfish.Silica 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property string dictationState: "loading"
    property string detail
    property int requestGeneration

    DBusInterface {
        id: bus

        service: "org.freedesktop.DBus"
        path: "/org/freedesktop/DBus"
        iface: "org.freedesktop.DBus"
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
                    if (hasModel && busy)
                        root.detail = qsTr("Speech Note is currently busy.")
                    else if (hasModel)
                        root.detail = qsTr("Speech Note is ready. Audio is processed on this phone.")
                    else
                        root.detail = qsTr("Download a speech model in Speech Note to enable dictation.")
                }, function() { fail(generation) })
                if (!modelsSent) fail(generation)
            }, function() { fail(generation) })
            if (!taskSent) fail(generation)
        }, function() { fail(generation) })
        if (!stateSent) fail(generation)
    }

    function load() {
        var generation = ++root.requestGeneration
        root.dictationState = "loading"
        root.detail = ""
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

    function openSpeechNote() {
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

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                wrapMode: Text.Wrap
                text: {
                    if (root.dictationState === "loading")
                        return qsTr("Checking Speech Note…")
                    return root.detail
                }
                color: root.dictationState === "missing" ? Theme.secondaryColor : Theme.primaryColor
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: root.dictationState === "missing" || root.dictationState === "model"
                         || root.dictationState === "ready"
                text: {
                    if (root.dictationState === "missing")
                        return qsTr("Install Speech Note")
                    return qsTr("Open Speech Note")
                }
                onClicked: {
                    if (root.dictationState === "missing")
                        Qt.openUrlExternally("https://openrepos.net/content/mkiol/speech-note")
                    else
                        root.openSpeechNote()
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: root.dictationState !== "loading"
                text: qsTr("Check again")
                onClicked: root.load()
            }
        }
    }
}
