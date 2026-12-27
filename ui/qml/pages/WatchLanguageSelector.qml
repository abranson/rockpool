import QtQuick 2.6
import Sailfish.Silica 1.0
import RockPool 1.0

ValueButton {
    id: root

    property var pebble: null
    property var downloadWatch
    readonly property var languages: client.languages
    readonly property string languageVersion: pebble ? pebble.languageVersion : ""
    readonly property string languageCode: languageVersion.split(":")[0]
    readonly property int installedIndex: {
        var code = client.canonicalLocale(languageCode)
        var index = -1
        for (var i = 0; i < languages.length; ++i) {
            if (languages[i].code === code) {
                // The watch cannot distinguish variants with the same locale.
                if (index >= 0)
                    return -1
                index = i
            }
        }
        return index
    }
    readonly property string installedPackId: installedIndex >= 0
            && languages[installedIndex].version === Number(languageVersion.split(":")[1])
            ? languages[installedIndex].packId : ""

    signal languageSelected(string packId, string name)

    function install(packId) {
        downloadWatch = pebble
        client.download(packId)
    }

    width: parent.width
    label: qsTr("Watch language")
    enabled: pebble && pebble.connected && languages.length > 0 && !client.busy
    description: client.failed ? qsTr("Languages could not be loaded. Reopen Settings to try again.") : ""
    onClicked: pageStack.push(languagePage)
    value: {
        if (client.busy)
            return qsTr("Loading…")
        if (installedIndex >= 0)
            return languages[installedIndex].name
        if (!languageCode)
            return qsTr("Unknown")
        var name = Qt.locale(languageCode).nativeLanguageName
        return name && name !== "C" ? name : languageCode
    }

    Component {
        id: languagePage

        Page {
            SilicaListView {
                id: list

                anchors.fill: parent
                header: PageHeader { title: root.label }
                model: root.languages

                delegate: BackgroundItem {
                    id: row

                    width: list.width
                    height: Math.max(Theme.itemSizeSmall, names.height + 2 * Theme.paddingMedium)
                    onClicked: {
                        if (root.pebble && root.pebble.connected && !client.busy
                                && root.installedPackId !== modelData.packId)
                            root.languageSelected(modelData.packId, modelData.name)
                        pageStack.pop()
                    }

                    Column {
                        id: names

                        anchors.centerIn: parent
                        width: parent.width - 2 * Theme.horizontalPageMargin

                        Label {
                            width: parent.width
                            text: modelData.nativeName
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            highlighted: row.highlighted || index === root.installedIndex
                        }
                        Label {
                            width: parent.width
                            visible: text.length > 0
                            text: modelData.englishName
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.highlightColor
                        }
                    }
                }

                VerticalScrollDecorator {}
            }
        }
    }

    LanguagePackClient {
        id: client

        readonly property string revision: root.pebble && root.pebble.connected ? root.pebble.platformString : ""

        onRevisionChanged: load(revision, locale)
        onPackReady: {
            if (root.pebble && root.pebble === root.downloadWatch && root.pebble.connected)
                root.pebble.loadLanguagePack(path)
        }
    }
}
