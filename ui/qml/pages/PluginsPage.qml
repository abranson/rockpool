import QtQuick 2.6
import Sailfish.Silica 1.0
import RockPool 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property var pebble
    property var plugins: rockPool.pluginCatalog.plugins
    property bool busy: rockPool.pluginCatalog.busy
    property string removeError
    property string errorText: removeError || rockPool.pluginCatalog.errorText

    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
    }
    onStatusChanged: if (status === PageStatus.Active) reload()
    function reload() {
        rockPool.pluginCatalog.refresh()
    }
    function builtinIcon(plugin) {
        if (plugin.builtin) {
            switch (plugin.uuid) {
            case "00000000-0000-0000-0001-000000000001": return "icon-m-device"
            case "00000000-0000-0000-0001-000000000004": return "icon-m-date"
            case "00000000-0000-0000-0001-000000000006": return "icon-m-setting"
            case "00000000-0000-0000-0001-000000000007": return "icon-m-watch"
            case "00000000-0000-0000-0001-000000000008": return "icon-m-search"
            }
        }
        return ""
    }
    function remove(plugin) {
        removeError = ""
        manager.typedCall("RemovePlugin", [{type: "s", value: plugin.uuid}], function(ok) {
            if (!ok) root.removeError = qsTr("Could not remove plugin.")
            root.reload()
        }, function() { root.removeError = qsTr("Could not remove plugin.") })
    }
    SilicaListView {
        anchors.fill: parent
        model: root.plugins
        PullDownMenu {
            MenuItem {
                text: qsTr("Add plugin")
                onClicked: pageStack.push(Qt.resolvedUrl("AppStorePage.qml"), {
                    pebble: root.pebble, storeSource: AppStoreClient.CoreDevices, showPlugins: true
                })
            }
        }
        header: Column {
            width: parent.width
            PageHeader { title: qsTr("Plugins") }
            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.errorText
                visible: text.length > 0
                wrapMode: Text.Wrap
                color: Theme.errorColor
            }
        }
        delegate: ListItem {
            id: item

            contentHeight: Theme.itemSizeMedium
            onClicked: pageStack.push(Qt.resolvedUrl("PluginDetailsPage.qml"), {plugin: modelData})
            menu: ContextMenu {
                MenuItem {
                    text: qsTr("Remove")
                    visible: modelData.phoneOnly
                    onClicked: item.remorseAction(qsTr("Removing plugin"), function() { root.remove(modelData) })
                }
            }
            Image {
                id: pluginArtwork

                x: Theme.horizontalPageMargin
                anchors.verticalCenter: parent.verticalCenter
                width: Theme.iconSizeMedium
                height: width
                source: rockPool.pluginCatalog.iconFor(modelData)
                fillMode: Image.PreserveAspectFit
                asynchronous: true
                visible: status === Image.Ready
            }
            Icon {
                x: pluginArtwork.x
                anchors.verticalCenter: parent.verticalCenter
                width: pluginArtwork.width
                height: width
                source: root.builtinIcon(modelData) ? "image://theme/" + root.builtinIcon(modelData)
                                                  : Qt.resolvedUrl("../images/icon-m-plugin.svg")
                visible: pluginArtwork.status !== Image.Ready
                highlighted: item.highlighted
            }
            Column {
                x: pluginArtwork.x + pluginArtwork.width + Theme.paddingMedium
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - x - Theme.horizontalPageMargin
                Label { text: modelData.name; width: parent.width; truncationMode: TruncationMode.Fade }
                Label {
                    text: modelData.builtin ? (modelData.enabled ? qsTr("Built in") : qsTranslate("HealthSettingsDialog", "Disabled"))
                                           : modelData.phoneOnly ? qsTr("Phone plugin") : qsTr("Included with watch app")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.secondaryColor
                }
            }
        }
        ViewPlaceholder {
            enabled: rockPool.pluginCatalog.ready && !root.busy && !root.errorText && !root.plugins.length
            text: qsTr("No plugins installed")
            hintText: qsTr("Pull down to add a plugin.")
        }
    }
    BusyIndicator { anchors.centerIn: parent; running: root.busy && !root.plugins.length; size: BusyIndicatorSize.Large }
}
