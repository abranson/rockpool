import QtQuick 2.6
import Sailfish.Silica 1.0
import Sailfish.WebView 1.0
import Nemo.DBus 2.0

Page {
    id: root

    property string appUuid
    property string appName
    property var session
    property string errorText
    property bool closing
    property bool frameReady
    property bool documentReady
    property bool drainingEvents
    property bool drainAgain
    property bool viewReady
    property bool signingIn
    property var externalRequest
    property string pageUrl

    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
        signalsEnabled: true
        function pluginConfigEventsChanged(token) {
            if (root.session && token === root.session.token) root.drainConfigEvents()
        }
    }

    function prepareFrame() {
        if (!session || !viewReady || !pageUrl)
            return
        browser.webView.sendAsyncMessage("rockpool:config-init", {token: session.token, url: pageUrl, domains: session.domains || []})
    }

    function reply(id, value, error) {
        if (closing || !session || !frameReady)
            return
        browser.webView.sendAsyncMessage("rockpool:config-reply", {
            session: session.token, reply: {id: id, value: value, error: error || ""}
        })
    }

    function call(request) {
        if (!request || typeof request.id !== "number")
            return
        var id = request.id
        if (request.method === "targets") {
            reply(id, [{id: "plugin", name: appName}])
        } else if (request.method === "sendMessage" && request.target === "plugin") {
            var token = session.token
            manager.typedCall("PluginConfigMessage", [{type: "s", value: token},
                              {type: "s", value: JSON.stringify(request.message === undefined ? null : request.message)}],
                function(result) {
                    if (!root.session || root.session.token !== token)
                        return
                    try { root.reply(id, JSON.parse(result)) }
                    catch (_) { root.reply(id, null, qsTr("Invalid plugin reply.")) }
                }, function() { root.reply(id, null, qsTr("The plugin did not reply. Check its settings before trying again.")) })
        } else if (request.method === "openUrl") {
            if (externalRequest || typeof request.message !== "string" || !/^https:\/\//i.test(request.message)) {
                reply(id, null, qsTr("Cannot open this link."))
                return
            }
            externalRequest = {id: id, url: request.message}
            var dialog = pageStack.push(linkDialog)
            dialog.accepted.connect(function() {
                var pending = root.externalRequest
                root.externalRequest = null
                if (pending)
                    root.reply(pending.id, Qt.openUrlExternally(pending.url))
            })
            dialog.rejected.connect(function() {
                var pending = root.externalRequest
                root.externalRequest = null
                if (pending)
                    root.reply(pending.id, false)
            })
        } else if (request.method === "webSignIn") {
            var options = request.message
            if (!session.webSignIn || signingIn || !options || typeof options.url !== "string"
                    || typeof options.domain !== "string" || !Array.isArray(options.cookies)) {
                reply(id, null, qsTr("Web sign-in is not available for this plugin."))
                return
            }
            signingIn = true
            var login = pageStack.push(Qt.resolvedUrl("PluginSignInPage.qml"), {
                requestId: session.token + ":" + id, request: options
            })
            login.completed.connect(function(result, error) {
                root.signingIn = false
                root.reply(id, result, error)
            })
        } else {
            reply(id, null, qsTr("This plugin settings operation is not supported."))
        }
    }

    function drainConfigEvents() {
        if (!session || !frameReady || !documentReady) {
            return
        }
        if (drainingEvents) {
            drainAgain = true
            return
        }
        drainingEvents = true
        var token = session.token
        function finished() {
            root.drainingEvents = false
            if (root.drainAgain) {
                root.drainAgain = false
                root.drainConfigEvents()
            }
        }
        manager.typedCall("ReadPluginConfigEvents", [{type: "s", value: token}], function(result) {
            if (!root.session || root.session.token !== token) {
                finished()
                return
            }
            var events
            try { events = JSON.parse(result) } catch (_) {
                root.errorText = qsTr("Could not read plugin settings updates.")
                finished()
                return
            }
            if (!Array.isArray(events)) {
                root.errorText = events.error || qsTr("Could not read plugin settings updates.")
                finished()
                return
            }
            for (var i = 0; i < events.length; ++i)
                browser.webView.sendAsyncMessage("rockpool:config-event", {session: token, value: events[i]})
            finished()
        }, function() { root.errorText = qsTr("Could not read plugin settings updates."); finished() })
    }

    // Bundled pages get the same domain restrictions as plugin network requests.
    // Remote pages retain their server CSP; the native bridge is bound to their exact URL.
    function constrainedUrl(url, domains) {
        if (url.indexOf("data:text/html") !== 0)
            return url
        var comma = url.indexOf(",")
        var html = url.substring(0, comma).indexOf(";base64") >= 0
                ? decodeURIComponent(escape(Qt.atob(url.substring(comma + 1))))
                : decodeURIComponent(url.substring(comma + 1))
        var hosts = (domains || []).filter(function(host) { return /^[a-zA-Z0-9.-]+$/.test(host) })
            .map(function(host) { return "https://" + host + " https://*." + host }).join(" ")
        var policy = "default-src 'none'; script-src 'unsafe-inline' " + hosts
                + "; style-src 'unsafe-inline' " + hosts + "; img-src data: " + hosts
                + "; connect-src " + (hosts || "'none'") + "; font-src " + (hosts || "'none'")
                + "; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"
        return "data:text/html;charset=utf-8," + encodeURIComponent(
            '<meta http-equiv="Content-Security-Policy" content="' + policy + '">' + html)
    }

    Component.onCompleted: {
        manager.typedCall("OpenPluginConfig", [{type: "s", value: appUuid}], function(result) {
            var opened
            try { opened = JSON.parse(result) } catch (_) {}
            if (!opened || !opened.token || !opened.url) {
                root.errorText = opened && opened.error ? opened.error : qsTr("Could not open plugin settings.")
                return
            }
            if (root.closing) {
                manager.typedCall("ClosePluginConfig", [{type: "s", value: opened.token}])
                return
            }
            root.session = opened
            try { root.pageUrl = root.constrainedUrl(opened.url, opened.domains) }
            catch (_) { root.errorText = qsTr("Invalid plugin settings page."); return }
            root.prepareFrame()
        }, function() { root.errorText = qsTr("Could not open plugin settings.") })
    }
    Component.onDestruction: {
        closing = true
        if (session)
            manager.typedCall("ClosePluginConfig", [{type: "s", value: session.token}])
    }

    WebViewFlickable {
        id: browser

        anchors.fill: parent
        header: PageHeader { title: root.appName }
        webView.url: root.frameReady ? root.pageUrl : "about:blank"
        webView.onViewInitialized: {
            webView.addMessageListener("rockpool:config-loaded")
            webView.addMessageListener("rockpool:config-ready")
            webView.addMessageListener("rockpool:config-document-ready")
            webView.addMessageListener("rockpool:config-call")
            webView.loadFrameScript("file:///usr/share/rockpool/jsm/PluginConfigFrame.js")

        }
        webView.onRecvAsyncMessage: {
            if (message === "rockpool:config-loaded") {
                root.viewReady = true
                root.prepareFrame()
                return
            }
            if (!root.session || !data || data.session !== root.session.token)
                return
            if (message === "rockpool:config-ready") {
                root.frameReady = true
            } else if (message === "rockpool:config-document-ready") {
                root.documentReady = true
                root.drainConfigEvents()
            } else if (message === "rockpool:config-call") root.call(data.call)
        }
    }
    Label {
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: Theme.horizontalPageMargin }
        text: root.errorText
        visible: text.length > 0
        wrapMode: Text.Wrap
        color: Theme.errorColor
    }
    BusyIndicator {
        anchors.centerIn: parent
        running: !root.frameReady && !root.errorText
        size: BusyIndicatorSize.Large
    }
    Component {
        id: linkDialog

        Dialog {
            Column {
                width: parent.width
                DialogHeader { title: qsTr("Open link in browser?") }
                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - 2 * x
                    wrapMode: Text.WrapAnywhere
                    text: root.externalRequest ? root.externalRequest.url : ""
                }
            }
        }
    }
}
