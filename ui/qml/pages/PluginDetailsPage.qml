import QtQuick 2.6
import Sailfish.Silica 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property var plugin
    property var allPlugins: []
    property string errorText
    property bool descriptionExpanded
    property bool advancedExpanded

    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
    }
    function readableName(name) {
        var text = name.replace(/_/g, " ")
        return text.charAt(0).toUpperCase() + text.slice(1)
    }
    function actionTitle(action) {
        if (action.name === "send_to_agent") return qsTr("Send a message")
        if (action.name === "start_codex_cloud_task") return qsTr("Start a Codex Cloud task")
        return readableName(action.name)
    }
    function actionSummary(action) {
        if (action.name === "send_to_agent") return qsTr("Send to a chat or the destination chosen in settings.")
        if (action.name === "start_codex_cloud_task") return qsTr("Start work in a cloud coding environment.")
        return action.description || ""
    }
    function sourceRows() {
        var rows = []
        var sources = root.plugin.sources || []
        for (var i = 0; i < sources.length; ++i)
            for (var j = 0; j < (sources[i].items || []).length; ++j)
                rows.push({category: sources[i].category, item: sources[i].items[j]})
        return rows
    }
    function sourceChoices(row) {
        var choices = [{uuid: "", name: qsTr("Automatic")}]
        for (var i = 0; i < root.allPlugins.length; ++i) {
            var candidate = root.allPlugins[i]
            var sources = candidate.sources || []
            for (var j = 0; j < sources.length; ++j) {
                if (sources[j].category === row.category && (sources[j].items || []).indexOf(row.item) >= 0) {
                    choices.push({uuid: candidate.uuid, name: candidate.name})
                    break
                }
            }
        }
        return choices
    }
    function preferredIndex(row, choices) {
        var preferred = (root.plugin.preferredSources || {})[row.category + "/" + row.item] || ""
        for (var i = 0; i < choices.length; ++i)
            if (choices[i].uuid === preferred) return i
        return 0
    }
    Component.onCompleted: manager.typedCall("ListPlugins", [], function(reply) {
        try { root.allPlugins = JSON.parse(reply) } catch (_) { root.allPlugins = [] }
    })
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: column.height
        PullDownMenu {
            visible: !root.plugin.builtin || root.plugin.configurable

            MenuItem {
                text: qsTranslate("InstalledAppDelegate", "Permissions")
                visible: !root.plugin.builtin
                onClicked: pageStack.push(Qt.resolvedUrl("AppPermissionsPage.qml"), {
                    appUuid: root.plugin.uuid, appName: root.plugin.name
                })
            }
            MenuItem {
                text: qsTranslate("MainMenuPage", "Settings")
                visible: root.plugin.configurable
                onClicked: pageStack.push(Qt.resolvedUrl("PluginSettingsPage.qml"), {
                    appUuid: root.plugin.uuid, appName: root.plugin.name
                })
            }
        }
        Column {
            id: column

            width: parent.width
            spacing: Theme.paddingMedium
            PageHeader { title: root.plugin.name }
            Label {
                id: description

                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.plugin.description
                visible: text.length > 0
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
                maximumLineCount: root.descriptionExpanded ? 2147483647 : 3
                elide: Text.ElideRight
            }
            BackgroundItem {
                width: parent.width
                height: Theme.itemSizeExtraSmall
                visible: description.truncated || root.descriptionExpanded
                onClicked: root.descriptionExpanded = !root.descriptionExpanded
                Label {
                    x: Theme.horizontalPageMargin
                    anchors.verticalCenter: parent.verticalCenter
                    text: root.descriptionExpanded ? qsTr("Show less") : qsTr("Read more")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.highlightColor
                }
            }
            TextSwitch {
                visible: root.plugin.builtin
                text: qsTr("Enabled")
                checked: root.plugin.enabled !== false
                onClicked: {
                    var wanted = checked
                    manager.typedCall("SetPluginEnabled", [
                        {type: "s", value: root.plugin.uuid}, {type: "b", value: wanted}
                    ], function(ok) {
                        if (ok) root.plugin.enabled = wanted
                        else { checked = !wanted; root.errorText = qsTr("Could not change plugin state.") }
                    }, function() { checked = !wanted; root.errorText = qsTr("Could not change plugin state.") })
                }
            }
            SectionHeader { text: qsTr("Actions"); visible: root.plugin.actions.length > 0 }
            Repeater {
                model: root.plugin.actions
                delegate: BackgroundItem {
                    id: actionItem

                    width: parent.width
                    height: Math.max(Theme.itemSizeLarge, actionLabels.height + 2 * Theme.paddingMedium)
                    Column {
                        id: actionLabels

                        x: Theme.horizontalPageMargin
                        width: parent.width - 2 * x - actionArrow.width - Theme.paddingMedium
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.paddingSmall
                        Label {
                            width: parent.width
                            text: root.actionTitle(modelData)
                            color: actionItem.highlighted ? Theme.highlightColor : Theme.primaryColor
                            wrapMode: Text.Wrap
                        }
                        Label {
                            width: parent.width
                            text: root.actionSummary(modelData)
                            visible: text.length > 0
                            font.pixelSize: Theme.fontSizeSmall
                            color: actionItem.highlighted ? Theme.secondaryHighlightColor : Theme.secondaryColor
                            wrapMode: Text.Wrap
                            maximumLineCount: 2
                            elide: Text.ElideRight
                        }
                    }
                    Icon {
                        id: actionArrow

                        anchors.right: parent.right
                        anchors.rightMargin: Theme.horizontalPageMargin
                        anchors.verticalCenter: parent.verticalCenter
                        source: "image://theme/icon-m-right"
                        highlighted: actionItem.highlighted
                    }
                    onClicked: pageStack.push(Qt.resolvedUrl("PluginActionPage.qml"), {
                        plugin: root.plugin, action: modelData, displayTitle: root.actionTitle(modelData)
                    })
                }
            }
            BackgroundItem {
                id: advancedItem

                width: parent.width
                visible: root.sourceRows().length > 0
                onClicked: root.advancedExpanded = !root.advancedExpanded
                Label {
                    x: Theme.horizontalPageMargin
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("Advanced")
                    color: advancedItem.highlighted ? Theme.highlightColor : Theme.primaryColor
                }
                Icon {
                    anchors.right: parent.right
                    anchors.rightMargin: Theme.horizontalPageMargin
                    anchors.verticalCenter: parent.verticalCenter
                    source: "image://theme/icon-m-right"
                    rotation: root.advancedExpanded ? 90 : 0
                    highlighted: advancedItem.highlighted
                }
            }
            Column {
                width: parent.width
                visible: root.advancedExpanded
                SectionHeader { text: qsTr("Source preferences") }
                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - 2 * x
                    text: qsTr("Choose which plugin provides each type of information.")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.secondaryColor
                    wrapMode: Text.Wrap
                }
                Repeater {
                    model: root.sourceRows()
                    delegate: ComboBox {
                        property var row: modelData
                        property var choices: root.sourceChoices(modelData)
                        property int oldIndex: root.preferredIndex(modelData, choices)
                        width: parent.width
                        label: root.readableName(modelData.category) + " · " + root.readableName(modelData.item)
                        currentIndex: oldIndex
                        menu: ContextMenu {
                            Repeater {
                                model: choices
                                MenuItem {
                                    text: modelData.name
                                    onClicked: {
                                        var next = index
                                        manager.typedCall("SetPreferredPluginSource", [
                                            {type: "s", value: row.category},
                                            {type: "s", value: row.item},
                                            {type: "s", value: choices[next].uuid}
                                        ], function(ok) {
                                            if (ok) oldIndex = next
                                            else { currentIndex = oldIndex; root.errorText = qsTr("Could not change source preference.") }
                                        }, function() { currentIndex = oldIndex; root.errorText = qsTr("Could not change source preference.") })
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.errorText
                visible: text.length > 0
                color: Theme.errorColor
                wrapMode: Text.Wrap
            }
        }
        VerticalScrollDecorator {}
    }
}
