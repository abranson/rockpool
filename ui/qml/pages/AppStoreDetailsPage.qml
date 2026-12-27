import QtQuick 2.6
import Sailfish.Silica 1.0
import QtGraphicalEffects 1.0
import RockPool 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property var pebble: null
    property var app: null
    property bool appMutationsAllowed: rockPool.knownPebbleCount === 1
    property bool appInstallationAllowed: app && (app.isPlugin || (appMutationsAllowed && pebble && pebble.connected))

    readonly property bool coreListing: app && app.storeId.indexOf("core:") === 0
    readonly property string companionMessage: {
        if (!app) return ""
        if (app.isPlugin) return ""
        switch (app.companionRequirement) {
        case AppItem.ClassicAndroid: return appSupportInstalled ? "" : qsTr("Needs Android AppSupport")
        case AppItem.UnsupportedAndroid: return qsTr("Needs PebbleKit 2")
        case AppItem.IosOnly: return qsTr("Needs an iOS companion")
        case AppItem.UnknownCompanion: return qsTr("Companion details unavailable")
        default: return ""
        }
    }
    readonly property bool companionBlocked: companionMessage.length > 0
    readonly property bool accountAuthenticated: coreListing ? rockPool.coreAccount.signedIn
                                                             : pebble && pebble.accountAuthenticated
    readonly property bool accountBusy: coreListing ? rockPool.coreAccount.busy
                                                    : pebble && pebble.accountTokenPending

    property bool pluginInstalled
    property string pluginError
    property string pluginOperation
    DBusInterface {
        id: pluginManager
        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
        signalsEnabled: true
        function pluginInstallChanged(operation, status, result) {
            if (!root.app || !root.app.isPlugin || operation !== root.pluginOperation)
                return
            root.checkPluginInstall(operation)
        }
    }
    function completePluginInstall(result) {
        root.pluginOperation = ""
        installMenuItem.installing = false
        var completed
        try { completed = JSON.parse(result) } catch (_) {}
        if (!completed || !completed.ok)
            root.pluginError = completed && completed.error ? completed.error.message || completed.error : qsTr("Could not install plugin.")
        root.refreshPlugin()
    }
    function checkPluginInstall(operation) {
        pluginManager.typedCall("GetPluginInstallStatus", [{type: "s", value: operation}], function(reply) {
            var status
            try { status = JSON.parse(reply) } catch (_) { status = null }
            if (status && status.pending)
                return
            if (root.pluginOperation === operation)
                root.completePluginInstall(reply)
        }, function() { if (root.pluginOperation === operation) root.completePluginInstall("{\"ok\":false}") })
    }
    function refreshPlugin() {
        if (!app || !app.isPlugin) return
        pluginManager.typedCall("ListPlugins", [], function(reply) {
            try {
                var uuid = root.app.uuid.toString().replace(/[{}]/g, "").toLowerCase()
                root.pluginInstalled = JSON.parse(reply).some(function(plugin) { return plugin.uuid === uuid })
            } catch (_) { root.pluginError = qsTr("Could not read plugin state.") }
        }, function() { root.pluginError = qsTr("Could not read plugin state.") })
    }
    onStatusChanged: if (status === PageStatus.Active) refreshPlugin()

    AppStoreClient {
        id: voteClient
    }

    // An account change can emit several signals in the same event loop turn.
    Timer {
        id: voteRefresh

        interval: 0
        onTriggered: {
            if (root.app && root.accountAuthenticated && !root.accountBusy)
                voteClient.fetchVote(root.app)
        }
    }

    function refreshVote() {
        voteClient.resetVote()
        voteRefresh.restart()
    }

    Component.onCompleted: refreshVote()
    onAppChanged: refreshVote()
    Connections {
        target: root.coreListing ? rockPool.coreAccount : null
        onAccountChanged: root.refreshVote()
    }
    Connections {
        target: root.coreListing ? null : root.pebble
        onAccountAuthenticatedChanged: root.refreshVote()
        onAccountTokenPendingChanged: root.refreshVote()
        onAccountNameChanged: root.refreshVote()
        onAccountEmailChanged: root.refreshVote()
    }

    SilicaFlickable {
        anchors.fill: parent
        contentHeight: contentColumn.height
        clip: true

        PullDownMenu {
            MenuItem {
                visible: appSupportInstalled && root.app && root.app.androidCompanionMarketUrl.length > 0
                text: qsTr("Get Android companion")
                onClicked: Qt.openUrlExternally(root.app.androidCompanionMarketUrl)
            }
            MenuItem {
                visible: root.app && root.app.isPlugin && root.pluginInstalled
                text: qsTr("Plugin settings")
                onClicked: pageStack.push(Qt.resolvedUrl("PluginSettingsPage.qml"), {
                    appUuid: root.app.uuid.toString().replace(/[{}]/g, ""), appName: root.app.name
                })
            }
            MenuItem {
                id: installMenuItem

                enabled: root.appInstallationAllowed && !installed && !installing && !root.companionBlocked
                text: installing && !installed ? qsTr("Installing...")
                                               : (root.companionBlocked ? root.companionMessage
                                                                     : (installed ? qsTr("Installed") : qsTr("Install")))
                property bool installing
                property bool installed: root.app.isPlugin ? root.pluginInstalled : root.pebble && (root.pebble.installedApps.containsApp(root.app.storeId, root.app.uuid) || root.pebble.installedWatchfaces.containsApp(root.app.storeId, root.app.uuid))
                Connections {
                    target: root.pebble ? root.pebble.installedApps : null
                    onChanged: {
                        installMenuItem.installed = root.app.isPlugin ? root.pluginInstalled : root.pebble && (root.pebble.installedApps.containsApp(root.app.storeId, root.app.uuid) || root.pebble.installedWatchfaces.containsApp(root.app.storeId, root.app.uuid))
                    }
                }

                Connections {
                    target: root.pebble ? root.pebble.installedWatchfaces : null
                    onChanged: {
                        installMenuItem.installed = root.app.isPlugin ? root.pluginInstalled : root.pebble && (root.pebble.installedApps.containsApp(root.app.storeId, root.app.uuid) || root.pebble.installedWatchfaces.containsApp(root.app.storeId, root.app.uuid))
                    }
                }

                onClicked: {
                    if (!root.appInstallationAllowed)
                        return

                    installMenuItem.installing = true
                    if (root.app.isPlugin) {
                        root.pluginError = ""
                        pluginManager.typedCall("InstallPlugin", [{type: "s", value: root.app.storeId}], function(reply) {
                            var result
                            try { result = JSON.parse(reply) } catch (_) {}
                            if (result && result.ok && result.operation) {
                                root.pluginOperation = result.operation
                                root.checkPluginInstall(result.operation)
                                return
                            }
                            installMenuItem.installing = false
                            root.pluginError = result && result.error ? result.error.message || result.error : qsTr("Could not start plugin installation.")
                        }, function() {
                            installMenuItem.installing = false
                            root.pluginError = qsTr("Installation did not return a result. Check Plugins before trying again.")
                            root.refreshPlugin()
                        })
                    } else root.pebble.installApp(root.app.storeId)
                }
            }
        }

        Column {
            id: contentColumn

            width: parent.width
            height: childrenRect.height
            spacing: 2 * Theme.paddingLarge
            PageHeader {
                title: root.app.name
                description: root.app.vendor
                descriptionWrapMode: Text.Wrap
                leftMargin: Theme.horizontalPageMargin + appIcon.width + Theme.paddingMedium

                Image {
                    id: appIcon

                    anchors.left: parent.left
                    anchors.leftMargin: Theme.horizontalPageMargin
                    anchors.verticalCenter: parent.verticalCenter
                    width: Theme.iconSizeLarge
                    height: Math.min(width, parent.height - 2 * Theme.paddingMedium)
                    fillMode: Image.PreserveAspectFit
                    source: root.app.icon
                }
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - 2 * x
                text: root.pluginError
                visible: text.length > 0
                wrapMode: Text.Wrap
                color: Theme.errorColor
            }


            Image {
                width: parent.width
                // ss.w : ss.h = w : h
                height: sourceSize.height * width / sourceSize.width
                fillMode: Image.PreserveAspectFit
                source: root.app.headerImage
            }

            Column {
                anchors { left: parent.left; right: parent.right; margins: Theme.horizontalPageMargin }
                spacing: Theme.paddingLarge
                visible: screenshotsListView.count > 0

                PebbleModels {
                    id: modelModel
                }


                Item {
                    id: screenshotsItem
                    width: parent.width
                    height: watchImage.height

                    property var watchModel: modelModel.getOrFallback(root.pebble ? root.pebble.model : "")
                    property bool isRound: watchModel.shape === "round"

                    ListView {
                        id: screenshotsListView
                        anchors.centerIn: parent
                        width: parent.width
                        height: screenshotsItem.watchModel.screenHeight
                        orientation: ListView.Horizontal
                        spacing: Theme.paddingSmall
                        snapMode: ListView.SnapToItem
                        preferredHighlightBegin: (width - screenshotWidth) / 2
                        preferredHighlightEnd: (width + screenshotWidth) / 2
                        highlightRangeMode: ListView.StrictlyEnforceRange

                        property real screenshotWidth: height
                                                       * screenshotsItem.watchModel.screenWidth
                                                       / screenshotsItem.watchModel.screenHeight

                        model: root.app.screenshotImages
                        delegate: AnimatedImage {
                            height: screenshotsListView.height
                            width: height * screenshotsItem.watchModel.screenWidth
                                   / screenshotsItem.watchModel.screenHeight
                            fillMode: Image.PreserveAspectFit
                            source: modelData
                        }
                        //visible: false
                    }
                    Image {
                        id: watchImage
                        height: (sourceSize.height ? sourceSize.height : 350)
                        width: (sourceSize.width ? sourceSize.width : 251)
                        fillMode: Image.PreserveAspectFit
                        anchors.centerIn: parent
                        source: screenshotsItem.watchModel.image
                        Rectangle {
                            color: "black"
                            width: maskFace.width
                            height: maskFace.height
                            anchors.centerIn: parent
                            radius: screenshotsItem.isRound ? height / 2 : 0
                        }
                    }

                    OpacityMask {
                        anchors.fill: screenshotsListView
                        anchors.centerIn: parent
                        source: screenshotsListView
                        maskSource: maskRect
                        z: 5
                    }

                    Rectangle {
                        id: maskRect
                        anchors.fill: screenshotsListView
                        color: "transparent"
                        visible: false

                        Rectangle {
                            id: maskFace
                            color: "blue"
                            anchors.centerIn: parent
                            height: parent.height
                            width: height * screenshotsItem.watchModel.screenWidth
                                   / screenshotsItem.watchModel.screenHeight
                            radius: screenshotsItem.isRound ? height / 2 : 0
                        }
                    }

                }

            }

            Column {
                width: parent.width
                spacing: Theme.paddingSmall

                Row {
                    width: parent.width
                    height: Math.max(Theme.iconSizeMedium, appTypeColumn.height)

                    MouseArea {
                        id: voteButton

                        width: parent.width / 2
                        height: Theme.iconSizeMedium
                        enabled: root.accountAuthenticated && !root.accountBusy
                                 && !voteClient.voteBusy
                        onClicked: {
                            if (voteClient.voteReady)
                                voteClient.toggleVote(root.app)
                            else
                                voteClient.fetchVote(root.app)
                        }
                        Row {
                            anchors.centerIn: parent
                            spacing: Theme.paddingSmall
                            Icon {
                                source: "image://theme/icon-s-like"
                                height: parent.height
                                width: height
                                color: voteClient.voted || voteButton.pressed
                                       ? Theme.highlightColor : Theme.primaryColor
                                opacity: voteClient.voteBusy ? Theme.opacityLow : 1.0
                            }
                            Label {
                                text: root.app.hearts
                                color: voteClient.voted ? Theme.highlightColor : Theme.primaryColor
                            }
                        }
                    }

                    Column {
                        id: appTypeColumn

                        width: parent.width / 2
                        spacing: Theme.paddingSmall

                        Item {
                            width: parent.width
                            height: Theme.iconSizeMedium

                            Row {
                                anchors.centerIn: parent
                                spacing: Theme.paddingSmall

                                Image {
                                    source: "image://theme/icon-m-" + (root.app.isWatchFace ? "watch" : "toy")
                                    width: Theme.iconSizeSmall
                                    height: width
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Label {
                                    text: root.app.isPlugin ? qsTr("Plugin") : root.app.isWatchFace ? qsTr("Watchface") : qsTr("Watchapp")
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                            }
                        }
                        Label {
                            width: parent.width - 2 * Theme.paddingSmall
                            anchors.horizontalCenter: parent.horizontalCenter
                            visible: root.app && root.app.companion && !root.app.isPlugin
                            text: root.companionMessage.length > 0 ? root.companionMessage : qsTranslate("AppStorePage", "Needs companion")
                            color: Theme.secondaryColor
                            font.pixelSize: Theme.fontSizeSmall
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.Wrap
                        }
                    }
                }

                Column {
                    width: parent.width
                    spacing: Theme.paddingSmall

                    WatchCompatibility {
                        width: parent.width
                        app: root.app
                        currentWatch: root.pebble
                    }
                    Label {
                        width: parent.width - 2 * Theme.horizontalPageMargin
                        anchors.horizontalCenter: parent.horizontalCenter
                        visible: !root.app.isPlugin && (!root.appMutationsAllowed || !root.appInstallationAllowed)
                        text: !root.appMutationsAllowed
                              ? qsTr("App changes are available only when exactly one watch is paired.")
                              : qsTr("Connect the watch to install apps.")
                        color: Theme.secondaryColor
                        font.pixelSize: Theme.fontSizeSmall
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.Wrap
                    }
                }

                Label {
                    width: parent.width - 2 * Theme.horizontalPageMargin
                    anchors.horizontalCenter: parent.horizontalCenter
                    visible: !root.accountAuthenticated || voteClient.voteError.length > 0
                    text: root.accountAuthenticated ? voteClient.voteError
                                                    : qsTr("Sign in to %1 in Settings to vote.").arg(root.coreListing ? "Core Devices" : "Rebble")
                    color: Theme.secondaryColor
                    font.pixelSize: Theme.fontSizeSmall
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.Wrap
                }
            }

            Column {
                anchors { left: parent.left; right: parent.right; margins: Theme.horizontalPageMargin }
                spacing: Theme.paddingLarge

                Label {
                    width: parent.width
                    font.bold: true
                    text: qsTr("Description")
                }

                Separator {
                    anchors.horizontalCenter: parent.horizontalCenter
                    height: Theme.paddingSmall
                    width: parent.width
                    color: Theme.secondaryHighlightColor
                }

                Label {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: root.app.description
                }

                Grid {
                    width: parent.width
                    columns: 2
                    columnSpacing: Theme.paddingSmall
                    rowSpacing: Theme.paddingLarge

                    Label {
                        text: qsTr("Developer")
                        font.bold: true
                        width: (parent.width - parent.columnSpacing) / 2
                    }
                    Label {
                        text: qsTranslate("InstalledAppDelegate", "Version")
                        font.bold: true
                        width: (parent.width - parent.columnSpacing) / 2
                    }
                    Label {
                        text: root.app.vendor
                    }
                    Label {
                        text: root.app.version
                    }
                }
            }

            Item {
                width: 1
                height: Theme.itemSizeLarge
            }
        }
    }
}
