import QtQuick 2.6
import Sailfish.Silica 1.0
import Sailfish.Contacts 1.0
import Sailfish.Telephony 1.0
import org.nemomobile.contacts 1.0

Dialog {
    id: root

    property string appName
    property var pebble: null
    property var contacts: {}
    property var newCtx: {}
    property string msgKey: "com.pebble.sendText"
    property string modem: simSelector.activeModem
    property string telePhone: "/org/freedesktop/Telepathy/Account/ring/tel"
    property bool cannedResponsesReady: pebble && pebble.cannedResponsesReady
    property bool cannedContactsReady: pebble && pebble.cannedContactsReady
    property bool contactsDirty

    canAccept: cannedContactsReady && contactsDirty
               && (newContacts.selectedContacts.count === 0
                   || Object.keys(newCtx).length > 0)

    onModemChanged: {
        if (newContacts && newContacts.selectedContacts) {
            newContacts.updateContacts();
        }
    }

    function cloneContacts(source) {
        var result = {};
        for (var name in source) {
            result[name] = (source[name] || []).slice(0);
        }
        return result;
    }

    function rebuildContacts() {
        if (!cannedContactsReady || contactsDirty) {
            return;
        }
        var snapshot = cloneContacts(pebble.getCannedContacts([]));
        oldModel.clear();
        oldModel.src = snapshot;
        for (var name in snapshot) {
            var values = snapshot[name];
            for (var i = 0; i < values.length; ++i) {
                var type = "SIM1";
                var uri = values[i];
                var elements = uri.split(':');
                if (elements.length > 1) {
                    uri = elements[1];
                    var pathElements = elements[0].split("/");
                    if (pathElements.length > 7
                            && pathElements[7].substr(0, 4) === "ril_") {
                        type = "SIM" + (parseInt(pathElements[7].split('_')[1]) + 1);
                    } else {
                        type = "IM";
                    }
                }
                oldModel.append({"type": type, "name": name,
                                 "uri": uri, "num": values[i]});
            }
        }
    }

    SilicaFlickable {
        anchors.fill: parent
        contentHeight: content.height
        Column {
            id: content
            width: parent.width

            DialogHeader {
                title: root.appName
                defaultAcceptText: qsTranslate("HealthSettingsDialog", "OK")
                defaultCancelText: qsTranslate("HealthSettingsDialog", "Cancel")
            }

            SectionHeader {
                text: qsTr("Contacts")
            }
            BusyIndicator {
                anchors.horizontalCenter: parent.horizontalCenter
                running: !root.cannedContactsReady
                visible: running
            }
            ListModel {
                id: oldModel
                property var src: {}
            }

            SilicaListView {
                id: oldContacts
                model: oldModel
                width: parent.width
                height: contentItem.childrenRect.height
                enabled: root.cannedContactsReady
                opacity: enabled ? 1.0 : Theme.opacityLow
                delegate: ListItem {
                    id: liCtx
                    width: oldContacts.width
                    contentHeight: Theme.itemSizeSmall
                    height: contentHeight
                    Row {
                        width: parent.width
                        height: parent.contentHeight
                        Label {
                            id: lblType
                            text: model.type
                            width: Theme.iconSizeMedium+Theme.paddingSmall
                            anchors.verticalCenter: parent.verticalCenter
                        }
                        Column {
                            width: parent.width - lblType.width - btnDel.width
                            Label {
                                id: lblName
                                text: model.name
                                anchors.left: parent.left
                            }
                            Label {
                                id: lblNum
                                text: model.uri
                                anchors.right: parent.right
                                font.pixelSize: Theme.fontSizeTiny
                            }
                        }
                        IconButton {
                            id: btnDel
                            //anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            icon.source: "image://theme/icon-m-remove"
                            onClicked: liCtx.remorseAction(qsTranslate("InstalledAppDelegate", "Really Delete?"),function(){
                                var updated = root.cloneContacts(oldModel.src);
                                var values = updated[model.name] || [];
                                var valueIndex = values.indexOf(model.num);
                                if (valueIndex >= 0) {
                                    values.splice(valueIndex, 1);
                                }
                                if (values.length > 0) {
                                    updated[model.name] = values;
                                } else {
                                    delete updated[model.name];
                                }
                                oldModel.src = updated;
                                oldModel.remove(model.index);
                                root.contactsDirty = true;
                            })
                        }
                    }
                    ListView.onRemove: animateRemoval(liCtx)
                    Separator {
                        width: parent.width
                        color: Theme.highlightColor
                        height: 1
                        anchors.bottom: parent.bottom
                    }
                }
            }

            RecipientField {
                id: newContacts
                width: parent.width
                enabled: root.cannedContactsReady
                //multipleAllowed: false
                requiredProperty: (PeopleModel.AccountUriRequired | PeopleModel.PhoneNumberRequired )
                contactSearchModel: PeopleModel {
                    filterType: PeopleModel.FilterAll
                }
                showLabel: false
                onLastFieldExited: {
                    console.log("Last",selectedContacts)
                }
                onSelectionChanged: {
                    console.log("Selection",focus)
                    updateContacts();
                }
                function updateContacts() {
                    root.newCtx = {};
                    for(var i=0;i<selectedContacts.count;i++) {
                        var item = selectedContacts.get(i);
                        if(!item || !item.person) break;
                        if (item.propertyType !== "accountUri" && !root.modem) {
                            root.newCtx = {};
                            return;
                        }
                        var name = item.person.displayLabel;
                        var value = ((item.propertyType==="accountUri")?item.property['path']+":"+item.property['uri']:root.telePhone+root.modem+":"+item.property['number']);
                        if(!(name in root.newCtx)) {
                            root.newCtx[name] = [];
                        }
                        root.newCtx[name].push(value);
                        console.log("Contact",item.person.id,name,item.propertyType,newCtx[name]);
                    }
                    console.log("Updated",typeof root.newCtx,Object.keys(root.newCtx).length);
                    root.contactsDirty = (root.contactsDirty
                                          || (typeof root.newCtx === 'object'
                                              && Object.keys(root.newCtx).length > 0));
                }
            }

            SectionHeader {
                text: qsTr("Pick SIM for new contacts")
                visible: simSelector.visible
            }
            SimSelector {
                id: simSelector
                visible: modemManager.modemSimModel.count>1
                updateSelectedSim: false
                onSimSelected: {
                    console.log("SIM",modemPath);
                    root.modem = modemPath;
                }
            }

            SectionHeader {
                text: qsTr("Replies")
            }
            Button {
                text: qsTr("Edit Replies")
                width: parent.width
                enabled: root.cannedResponsesReady
                onClicked: {
                    var responses = pebble.getCannedResponses([msgKey]);
                    pageStack.push(Qt.resolvedUrl("ResponsesPage.qml"), {
                                       pebble: pebble,
                                       source: msgKey,
                                       title: qsTr("Replies"),
                                       list: (responses[msgKey] || []).slice(0)
                                   });
                }

            }
        }
    }

    Component.onCompleted: {
        pebble.refreshCannedResponses();
        pebble.refreshCannedContacts();
        rebuildContacts();
    }

    Connections {
        target: root.pebble
        onCannedContactsChanged: root.rebuildContacts()
        onCannedContactsReadyChanged: root.rebuildContacts()
    }

    onDone: {
        if(result === DialogResult.Accepted) {
            contacts = cloneContacts(oldModel.src);
            for(var name in newCtx) {
                if(name in contacts) {
                    contacts[name] = contacts[name].concat(newCtx[name].slice(0));
                } else {
                    contacts[name] = newCtx[name].slice(0);
                }
                console.log("Adding",name,contacts[name]);
            }
        }
    }
}
