import QtQuick 2.6
import Sailfish.Silica 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property var plugin
    property var action
    property string displayTitle: action.name.replace(/_/g, " ")
    property var fields: []
    property var values: ({})
    property string inputArg
    property bool busy
    property string resultText
    property bool watchRequest

    Component.onCompleted: {
        var properties = (action.parameters || {}).properties || {}
        fields = Object.keys(properties).map(function(key) {
            var field = properties[key]
            var type = Array.isArray(field.type) ? field.type.filter(function(t) { return t !== "null" })[0] : field.type
            return {name: key, type: type, description: field.description || "",
                    required: ((root.action.parameters || {}).required || []).indexOf(key) >= 0,
                    choices: field.enum || []}
        })
        var textFields = fields.filter(function(field) { return field.type === "string" && field.required })
        if (textFields.length === 1) inputArg = textFields[0].name
    }
    function argumentsFor(watch) {
        var result = {}
        for (var i = 0; i < fields.length; ++i) {
            var field = fields[i]
            if (watch && field.name === inputArg) continue
            var value = values[field.name]
            if (value === undefined || value === "") {
                if (field.required) throw new Error(qsTr("Enter %1.").arg(field.name.replace(/_/g, " ")))
                continue
            }
            if (field.type === "number" || field.type === "integer") {
                value = Number(value)
                if (!isFinite(value) || (field.type === "integer" && Math.floor(value) !== value))
                    throw new Error(qsTr("Enter a valid number."))
            } else if (field.type !== "string" && field.type !== "boolean") {
                throw new Error(qsTr("This action needs settings that are not supported by this form."))
            }
            result[field.name] = value
        }
        return result
    }
    function request(watch) {
        try { argumentsFor(watch) } catch (error) { resultText = error.message; return }
        watchRequest = watch
        if (action.destructive || action.requiresConfirmation) {
            var dialog = pageStack.push(confirmDialog)
            dialog.accepted.connect(function() { root.run(root.watchRequest) })
        } else run(watch)
    }
    function run(watch) {
        if (busy) return
        var args
        try { args = argumentsFor(watch) } catch (error) { resultText = error.message; return }
        busy = true
        resultText = ""
        var parameters = [{type: "s", value: plugin.uuid}, {type: "s", value: action.name},
                          {type: "s", value: JSON.stringify(args)}]
        if (watch) parameters.push({type: "s", value: inputArg})
        manager.typedCall(watch ? "SendPluginActionToWatch" : "InvokePluginAction", parameters,
            function(reply) {
                root.busy = false
                if (watch) {
                    root.resultText = reply ? qsTr("Action sent to your connected watches. Open the notification to reply.")
                                            : qsTr("Could not send the action to a watch.")
                    return
                }
                try {
                    var result = JSON.parse(reply)
                    root.resultText = result.ok ? (result.text || result.semanticResult || qsTr("Done"))
                                               : (result.message || result.error && (result.error.message || result.error) || qsTr("The action failed."))
                } catch (_) { root.resultText = qsTr("Could not read the action result.") }
            }, function() {
                root.busy = false
                root.resultText = qsTr("No result was received. The action may have completed; check before sending again.")
            })
    }
    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
    }
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: column.height
        Column {
            id: column

            width: parent.width
            spacing: Theme.paddingMedium
            PageHeader { title: root.displayTitle; description: root.plugin.name }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.action.description
                wrapMode: Text.Wrap
            }
            Repeater {
                model: root.fields
                delegate: Column {
                    width: parent.width
                    TextField {
                        width: parent.width
                        visible: modelData.type !== "boolean"
                        enabled: !root.busy
                        label: modelData.name.replace(/_/g, " ") + (modelData.required ? " *" : "")
                        placeholderText: label
                        description: modelData.description
                        onTextChanged: {
                            if (modelData.type !== "boolean")
                                root.values[modelData.name] = text
                        }
                    }
                    TextSwitch {
                        visible: modelData.type === "boolean"
                        enabled: !root.busy
                        text: modelData.name.replace(/_/g, " ")
                        description: modelData.description
                        onCheckedChanged: {
                            if (modelData.type === "boolean")
                                root.values[modelData.name] = checked
                        }
                        Component.onCompleted: {
                            if (modelData.type === "boolean")
                                root.values[modelData.name] = checked
                        }
                    }
                }
            }
            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("Run action")
                enabled: !root.busy
                onClicked: root.request(false)
            }
            SectionHeader { text: qsTr("Use on watch") }
            ComboBox {
                width: parent.width
                label: qsTr("Ask on watch")
                currentIndex: {
                    for (var i = 0; i < root.fields.length; ++i)
                        if (root.fields[i].name === root.inputArg) return i + 1
                    return 0
                }
                menu: ContextMenu {
                    MenuItem { text: qsTr("No text input"); onClicked: root.inputArg = "" }
                    Repeater {
                        model: root.fields
                        MenuItem {
                            text: modelData.name.replace(/_/g, " ")
                            enabled: modelData.type === "string"
                            onClicked: root.inputArg = modelData.name
                        }
                    }
                }
            }
            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("Send action to watch")
                enabled: !root.busy
                onClicked: root.request(true)
            }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: qsTr("Open the notification on your watch to run this action. Text input uses the watch’s available reply methods.")
                wrapMode: Text.Wrap
                color: Theme.secondaryColor
                font.pixelSize: Theme.fontSizeSmall
            }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.resultText
                wrapMode: Text.Wrap
                color: Theme.highlightColor
            }
            BusyIndicator { anchors.horizontalCenter: parent.horizontalCenter; running: root.busy }
        }
        VerticalScrollDecorator {}
    }
    Component {
        id: confirmDialog

        Dialog {
            Column {
                width: parent.width
                DialogHeader { title: root.watchRequest ? qsTr("Make action available on watch?") : qsTr("Run this action?") }
                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - 2 * x
                    text: root.action.description
                    wrapMode: Text.Wrap
                }
            }
        }
    }
}
