import QtQuick 2.6
import Sailfish.Silica 1.0
import Sailfish.Share 1.0

Page {
    id: root

    allowedOrientations: Orientation.All
    property var pebble: null

    ShareAction {
        id: screenshotShare

        title: qsTr("Pebble screenshot")
        mimeType: "image/png"
    }

    SilicaGridView {
        id: grid

        readonly property int columns: Math.max(1, Math.floor(width / Theme.itemSizeHuge))

        anchors.fill: parent
        clip: true
        cellWidth: Math.floor(width / columns)
        cellHeight: cellWidth
        model: root.pebble.screenshots

        header: PageHeader {
            title: qsTranslate("DeveloperToolsPage", "Screenshots")
        }

        PullDownMenu {
            MenuItem {
                text: qsTr("Take Screenshot")
                enabled: root.pebble && root.pebble.connected
                onClicked: root.pebble.requestScreenshot()
            }
        }

        delegate: GridItem {
            id: screenshot

            openRemorseBelow: true
            onClicked: openMenu()

            Image {
                anchors.fill: parent
                anchors.margins: Theme.paddingSmall
                fillMode: Image.PreserveAspectFit
                source: "file://" + model.filename
                opacity: screenshot.highlighted ? 0.6 : 1
            }

            menu: ContextMenu {
                MenuItem {
                    text: qsTr("Share")
                    onClicked: {
                        screenshotShare.resources = [model.filename]
                        screenshotShare.trigger()
                    }
                }
                MenuItem {
                    text: qsTranslate("InstalledAppDelegate", "Delete")
                    onClicked: {
                        var filename = model.filename
                        screenshot.remorseAction(qsTranslate("InstalledAppDelegate", "Really Delete?"), function() {
                            root.pebble.removeScreenshot(filename)
                        })
                    }
                }
            }
        }
    }
}
