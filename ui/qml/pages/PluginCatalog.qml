import QtQuick 2.6
import RockPool 1.0
import Nemo.DBus 2.0

// Application-lifetime cache shared by the plugin list and its entry pages.
// The list is deliberately kept while a refresh is in flight so navigation
// never shows the empty-state placeholder between page transitions.
Item {
    id: root

    width: 0
    height: 0
    visible: false

    property var plugins: []
    property var icons: ({})
    property bool ready
    property bool busy
    property string errorText
    property int generation
    property int iconGeneration
    signal changed

    DBusInterface {
        id: manager

        service: "org.rockpool"
        path: "/org/rockpool/Manager"
        iface: "org.rockpool.Manager"
        propertiesEnabled: false
        signalsEnabled: true
        function pluginInstallChanged(operation, state, result) {
            if (state === "finished") root.refresh()
        }
    }

    AppStoreClient {
        id: storeClient

        property string activeStoreId
        property string activePluginUuid
        property int activeGeneration
        property var pendingIds: []
        property var attemptedIds: ({})
        source: activeStoreId.indexOf("core:") === 0 ? AppStoreClient.CoreDevices : AppStoreClient.Rebble
        limit: 1

        onBusyChanged: {
            if (busy)
                return
            var item = model.get(0)
            if (activeStoreId && activeGeneration === root.iconGeneration
                    && item && item.storeId === activeStoreId
                    && String(item.uuid).replace(/[{}]/g, "").toLowerCase() === activePluginUuid.toLowerCase())
                root.setIcon(activeStoreId, item.icon)
            activeStoreId = ""
            activePluginUuid = ""
            root.fetchNextIcon()
        }
    }

    function refresh() {
        if (busy)
            return
        var requestGeneration = ++generation
        busy = true
        manager.typedCall("ListPlugins", [], function(reply) {
            if (requestGeneration !== root.generation)
                return
            var value
            try { value = JSON.parse(reply) } catch (_) {
                root.busy = false
                root.errorText = qsTr("Could not read plugins.")
                return
            }
            if (!Array.isArray(value)) {
                root.busy = false
                root.errorText = qsTr("Could not read plugins.")
                return
            }
            if (JSON.stringify(root.plugins) !== JSON.stringify(value))
                root.plugins = value
            root.ready = true
            root.busy = false
            root.errorText = ""
            root.changed()
            root.fetchIcons()
        }, function() {
            if (requestGeneration !== root.generation)
                return
            root.busy = false
            root.errorText = qsTr("Could not read plugins.")
        })
    }

    function reset() {
        ++generation
        busy = false
        ready = false
        errorText = ""
        plugins = []
        icons = ({})
        ++iconGeneration
        storeClient.pendingIds = []
        storeClient.attemptedIds = ({})
        changed()
    }

    function fetchIcons() {
        var pending = []
        for (var i = 0; i < plugins.length; ++i) {
            var plugin = plugins[i]
            var storeId = plugin.storeId || ""
            var uuid = plugin.uuid || ""
            if (!storeId || !uuid || icons[storeId] || storeClient.attemptedIds[storeId])
                continue
            var id = storeId.indexOf("core:") === 0 ? storeId.substring(5) : storeId
            if (!/^[0-9a-fA-F]{24}$/.test(id))
                continue
            pending.push({storeId: storeId, uuid: uuid})
        }
        storeClient.pendingIds = pending
        root.fetchNextIcon()
    }

    function fetchNextIcon() {
        if (storeClient.busy || storeClient.activeStoreId || !storeClient.pendingIds.length)
            return
        var next = storeClient.pendingIds.shift()
        var attempted = {}
        for (var key in storeClient.attemptedIds)
            attempted[key] = storeClient.attemptedIds[key]
        attempted[next.storeId] = true
        storeClient.attemptedIds = attempted
        storeClient.activeStoreId = next.storeId
        storeClient.activePluginUuid = next.uuid
        storeClient.activeGeneration = iconGeneration
        var id = next.storeId.indexOf("core:") === 0 ? next.storeId.substring(5) : next.storeId
        storeClient.fetchLink("/api/v1/apps/id/" + id + "?hardware=&filter_hardware=false")
    }

    function iconFor(plugin) {
        if (!plugin)
            return ""
        if (plugin.icon)
            return plugin.icon
        var storeId = plugin.storeId || ""
        return storeId.length > 0 ? (icons[storeId] || "") : ""
    }

    function setIcon(storeId, url) {
        if (!storeId || !url || icons[storeId] === url)
            return
        var next = {}
        for (var key in icons)
            next[key] = icons[key]
        next[storeId] = url
        icons = next
        changed()
    }
}
