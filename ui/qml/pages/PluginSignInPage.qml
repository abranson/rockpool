import QtQuick 2.6
import Sailfish.Silica 1.0
import Sailfish.WebView 1.0
import Sailfish.WebEngine 1.0

Page {
    id: root

    property string requestId
    property var request
    property bool hostCreated
    property bool started
    property bool ready
    property bool captured
    property bool finished
    signal completed(var result, string error)

    function finish(result, error) {
        if (finished)
            return
        finished = true
        browser.active = false
        completed(result, error || "")
        pageStack.pop()
    }

    Connections {
        target: WebEngine
        onRecvObserve: {
            if (message !== "rockpool:signin-result")
                return
            var reply = typeof data === "string" ? JSON.parse(data) : data
            if (!reply || reply.id !== root.requestId || root.finished)
                return
            if (reply.hostReady) {
                root.started = true
                WebEngine.notifyObservers("rockpool:signin", {
                    id: root.requestId, url: root.request.url, domain: root.request.domain, cookies: root.request.cookies
                })
            } else if (reply.ready)
                root.ready = true
            else if (reply.captured) {
                root.captured = true
                clearAfterView.restart()
            } else
                root.finish(reply.result || null, reply.error || "")
        }
    }

    Component.onCompleted: {
        WebEngine.addObserver("rockpool:signin-result")
        WebEngine.addComponentManifest("/usr/share/rockpool/jsm/PluginBrowser.manifest")
        hostCreated = true
    }
    Component.onDestruction: {
        if (started && !finished) {
            WebEngine.notifyObservers("rockpool:signin", {id: requestId, cancel: true})
            completed(null, "")
        }
        WebEngine.removeObserver("rockpool:signin-result")
    }

    Loader {
        active: root.hostCreated
        width: 1
        height: 1
        visible: false
        sourceComponent: WebView {
            chrome: true
            url: "chrome://rockpool-plugin/content/PluginSignInHost.xhtml#" + encodeURIComponent(root.requestId)
        }
    }
    Timer {
        id: clearAfterView
        interval: 0
        onTriggered: WebEngine.notifyObservers("rockpool:signin", {id: root.requestId, complete: true})
    }
    Loader {
        id: browser

        anchors.fill: parent
        active: root.ready && !root.finished && !root.captured
        sourceComponent: WebViewFlickable {
            header: PageHeader {
                title: qsTr("Sign in")
                description: root.request.domain
            }
            webView.privateMode: true
            webView.url: root.request.url
        }
    }
    BusyIndicator {
        anchors.centerIn: parent
        running: !root.ready && !root.finished
        size: BusyIndicatorSize.Large
    }
}
