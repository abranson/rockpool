import QtQuick 2.6
import Sailfish.Silica 1.0
import RockPool 1.0

Page {
    id: root

    property alias storeSource: client.source
    property var pebble: null
    property bool showWatchApps: false
    property bool showWatchFaces: false
    property bool showPlugins: false
    property bool showCategories: false
    property bool enableCategories: true
    property string grpName: ""

    property string link: ""
    // To open a new page from the search field, see Component.onCompleted.
    property string search: ""

    AppStoreClient {
        id: client

        hardwarePlatform: pebble ? pebble.hardwarePlatform : ""
        enableCategories: root.enableCategories
    }

    function fetchHome() {
        if (showPlugins) {
            client.fetchHome(AppStoreClient.TypePlugin)
        } else if (showWatchApps) {
            client.fetchHome(AppStoreClient.TypeWatchapp)
        } else {
            client.fetchHome(AppStoreClient.TypeWatchface)
        }
    }

    Component.onCompleted: {
        if (root.link) {
            client.fetchLink(link)
        } else if (root.search) {
            client.search(root.search, root.showPlugins ? AppStoreClient.TypePlugin : root.showWatchApps ? AppStoreClient.TypeWatchapp : AppStoreClient.TypeWatchface);
        } else {
            root.fetchHome()
        }
    }

    SilicaListView {
        anchors.fill: parent
        PullDownMenu {
            MenuItem {
                text: qsTr("Use")+" "+(showCategories ? qsTr("Collections") : qsTr("Categories"))
                onClicked: showCategories=!showCategories
                enabled: client.enableCategories && showWatchApps && !showPlugins
                visible: enabled
            }
            MenuItem {
                text: qsTr("Search")
                onClicked: searchField.open=true
            }
        }

        header: PageHeader {
            title: root.grpName || (root.showPlugins ? qsTranslate("PluginsPage", "Plugins") : root.showCategories ? qsTr("Categories") : qsTr("Collections"))
            description: root.storeSource === AppStoreClient.CoreDevices ? "Core Devices" : "Rebble"
        }

        model: ApplicationsFilterModel {
            id: appsFilterModel
            model: client.model
            showCategories: (root.enableCategories ? root.showCategories : false)
            sortByGroupId: !grpName
            filterCompanion: false
        }
        clip: true

        section.property: "groupId"
        section.labelPositioning: ViewSection.InlineLabels | (grpName ? 0 : ViewSection.CurrentLabelAtStart)
        section.delegate: ListItem {
            height: section ? Theme.itemSizeMedium : 0
            width: parent.width
            contentHeight: height
            visible: section
            Rectangle {
                anchors.fill: parent
                color: Theme.highlightDimmerColor
                opacity: Theme.highlightBackgroundOpacity
            }
            Row {
                anchors.fill: parent
                Image {
                    id: groupIcon
                    anchors.verticalCenter: parent.verticalCenter
                    height: parent.height - Theme.paddingSmall
                    width: source.toString() ? height : Theme.paddingSmall
                    source: client.model.groupIcon(section)
                    sourceSize.height: height
                    sourceSize.width: height
                }
                Label {
                    id: label
                    anchors.verticalCenter: parent.verticalCenter
                    text: client.model.groupName(section)
                    font.pixelSize: Theme.fontSizeLarge
                    elide: Text.ElideRight
                    width: parent.width-groupIcon.width-seeAllBtn.width-seeAllLbl.width
                }
                Label {
                    id: seeAllLbl
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("See all")
                }
                IconButton {
                    id: seeAllBtn
                    anchors.verticalCenter: parent.verticalCenter
                    icon.source: "image://theme/icon-m-enter-accept"
                }
            }
            // Allow the complete header to be clicked instead of just the button.
            onClicked: {
                pageStack.push(Qt.resolvedUrl("AppStorePage.qml"), {
                                   pebble: root.pebble,
                                   storeSource: root.storeSource,
                                   showWatchApps: root.showWatchApps,
                                   showPlugins: root.showPlugins,
                                   link: client.model.groupLink(section),
                                   grpName: client.model.groupName(section),
                                   enableCategories: false
                               });
            }
        }

        footer: Item {
            height: client.model.links.length > 0 ? Theme.itemSizeSmall : 0
            width: root.width
            visible: height>0

            Row {
                anchors.fill: parent
                spacing: Theme.paddingSmall

                Repeater {
                    model: client.model.links
                    Button {
                        width: root.width/client.model.links.length - Theme.paddingSmall
                        text: client.model.linkName(client.model.links[index])
                        onClicked: {
                            // The page and query were set from the search to indicate an active search pagination.
                            var query = client.model.linkQuery(client.model.links[index]);
                            if (query) {
                                client.search(query, root.showPlugins ? AppStoreClient.TypePlugin : root.showWatchApps ? AppStoreClient.TypeWatchapp : AppStoreClient.TypeWatchface, client.model.linkPage(client.model.links[index]));
                            } else {
                                client.fetchLink(client.model.links[index]);
                            }
                        }
                    }
                }
            }
        }

        delegate: ListItem {
            contentHeight: Math.max(delegateColumn.height,appIcon.height) + Theme.paddingSmall*2

            Row {
                id: delegateRow
                anchors.fill: parent
                anchors.margins: Theme.paddingSmall
                spacing: Theme.paddingSmall

                AnimatedImage {
                    id: appIcon

                    width: Theme.iconSizeLarge
                    height: Theme.iconSizeLarge
                    fillMode: Image.PreserveAspectFit
                    anchors.verticalCenter: parent.verticalCenter
                    source: model.icon
                    asynchronous: true
                }

                Column {
                    id: delegateColumn

                    width: delegateRow.width - appIcon.width - delegateRow.spacing
                    Label {
                        width: parent.width
                        text: model.name
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Label {
                        width: parent.width
                        elide: Text.ElideRight
                        text: model.isPlugin ? qsTranslate("AppStoreDetailsPage", "Plugin") : showCategories ? (model.collection ? model.collection : qsTr("All Apps")) : model.category
                    }
                    Row {
                        spacing: Theme.paddingSmall
                        Image {
                            source: "image://theme/icon-s-like"
                        }
                        Label {
                            text: model.hearts
                        }
                        Image {
                            id: tickIcon
                            source: "image://theme/icon-s-installed"
                            visible: root.pebble && (root.pebble.installedApps.containsApp(model.storeId, model.uuid) || root.pebble.installedWatchfaces.containsApp(model.storeId, model.uuid))
                            Connections {
                                target: root.pebble ? root.pebble.installedApps : null
                                onChanged: {
                                    tickIcon.visible = root.pebble && (root.pebble.installedApps.containsApp(model.storeId, model.uuid) || root.pebble.installedWatchfaces.containsApp(model.storeId, model.uuid))
                                }
                            }

                            Connections {
                                target: root.pebble ? root.pebble.installedWatchfaces : null
                                onChanged: {
                                    tickIcon.visible = root.pebble && (root.pebble.installedApps.containsApp(model.storeId, model.uuid) || root.pebble.installedWatchfaces.containsApp(model.storeId, model.uuid))
                                }
                            }
                        }
                        Image {
                            source: "image://theme/icon-s-high-importance"
                            visible: model.companion && !model.isPlugin
                        }
                        Label {
                            text: qsTr("Needs companion")
                            visible: model.companion && !model.isPlugin
                        }
                    }
                    Separator {
                        width: parent.width
                        height: Theme.paddingSmall
                        color: Theme.secondaryHighlightColor
                    }
                }
            }

            onClicked: {
                client.fetchAppDetails(model.storeId);
                pageStack.push(Qt.resolvedUrl("AppStoreDetailsPage.qml"), {app: appsFilterModel.get(index), pebble: root.pebble})
            }
        }
    }
    BusyIndicator {
        anchors.centerIn: parent
        running: client.busy
        size: BusyIndicatorSize.Large
        visible: running
    }
    DockedTextField {
        id: searchField
        icon: "image://theme/icon-m-search"
        hint: qsTr("Search app or watchface")
        onSubmit: {
            // Open in a new page to be able to cancel the search.
            pageStack.push(Qt.resolvedUrl("AppStorePage.qml"), {
                               pebble: root.pebble,
                               storeSource: root.storeSource,
                               search: text,
                               showWatchApps: root.showWatchApps,
                               showPlugins: root.showPlugins,
                               grpName: qsTr("Search Results"),
                               enableCategories: false
                           });
        }
    }
}

