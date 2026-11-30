package io.rebble.libpebblecommon.ui

import io.rebble.libpebblecommon.connection.LibPebble
import io.rebble.libpebblecommon.connection.LibPebble3
import io.rebble.libpebblecommon.connection.ConnectedPebbleDevice
import io.rebble.libpebblecommon.disk.pbw.PbwApp
import io.rebble.libpebblecommon.disk.pbw.hasWatchappBuild
import io.rebble.libpebblecommon.linux.web.AppstoreListingId
import io.rebble.libpebblecommon.linux.web.CoreAppstore
import io.rebble.libpebblecommon.plugin.ActionDeclaration
import io.rebble.libpebblecommon.plugin.ActionResult
import io.rebble.libpebblecommon.plugin.PluginCaller
import io.rebble.libpebblecommon.plugin.PluginMetadata
import io.rebble.libpebblecommon.locker.LockerWrapper
import io.rebble.libpebblecommon.locker.AppCapability
import io.rebble.libpebblecommon.locker.AppType
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.cancel
import kotlinx.coroutines.CoroutineStart
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlin.uuid.Uuid
import java.nio.file.Files
import kotlinx.io.files.Path as KPath
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import io.rebble.libpebblecommon.database.entity.PluginActionRef
import io.rebble.libpebblecommon.database.entity.buildTimelineNotification
import io.rebble.libpebblecommon.packets.blobdb.TimelineItem
import kotlin.time.Clock

/** JSON-facing adapter for the phone-side plugin API used by Rockpool UI. */
internal object RockpoolPlugins {
    private val json = Json { encodeDefaults = true; ignoreUnknownKeys = true }
    private class ConfigSession(
        val pebble: LibPebble3,
        val uuid: String,
        val owner: String,
        val events: Channel<String>,
    ) {
        lateinit var collector: Job
        @Volatile var overflowed: Boolean = false
    }

    private val sessions = ConcurrentHashMap<String, ConfigSession>()
    private val sessionScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private data class InstallOperation(
        val owner: String,
        @Volatile var result: String? = null,
        @Volatile var completedAt: Long? = null,
    )
    private val installOperations = ConcurrentHashMap<String, InstallOperation>()

    fun list(libPebble: LibPebble): String {
        val pebble = libPebble as? LibPebble3
        val plugins = pebble?.let { runBlocking {
            (it.nativePlugins().first() + it.getAllPlugins()).distinctBy { metadata -> metadata.pluginUuid }
        } }.orEmpty()
        return JsonArray(plugins.map { metadata(it, pebble) }).toString()
    }

    fun invoke(libPebble: LibPebble, uuid: String, action: String, args: String): String {
        val pebble = libPebble as? LibPebble3
            ?: return error("PLUGIN_UNAVAILABLE", "Plugin runtime is unavailable")
        val plugin = pebble.getAllPlugins().firstOrNull { it.pluginUuid.toString() == uuid }
            ?: return error("PLUGIN_UNAVAILABLE", "Plugin is not installed")
        val parsed = runCatching { json.decodeFromString(JsonObject.serializer(), args) }.getOrElse {
            return error("INVALID_ARGS", "Arguments must be a JSON object")
        }
        val result = runBlocking { pebble.invoke(PluginCaller.Host(), plugin, action, parsed) }
        return json.encodeToString(ActionResult.serializer(), result)
    }

    fun sendToWatch(libPebble: LibPebble, uuid: String, action: String, args: String, inputArg: String): Boolean {
        val pebble = libPebble as? LibPebble3 ?: return false
        if (pebble.watches.value.none { it is ConnectedPebbleDevice }) return false
        val id = runCatching { Uuid.parse(uuid) }.getOrNull() ?: return false
        val plugin = pebble.getAllPlugins().firstOrNull { it.pluginUuid == id } ?: return false
        val declaration = plugin.actions.firstOrNull { it.name == action } ?: return false
        val parsed = runCatching { json.decodeFromString(JsonObject.serializer(), args) }.getOrNull() ?: return false
        if (!validateActionArguments(declaration, parsed, inputArg)) return false
        val notification = buildTimelineNotification(id, Clock.System.now()) {
            attributes {
                title { plugin.name }
                body { watchActionBody(declaration.description, action) }
            }
            actions {
                action(watchActionType(inputArg)) {
                    attributes {
                        title { watchActionBody(declaration.description, action) }
                        if (inputArg.isNotEmpty()) cannedResponse { emptyList() }
                    }
                    pluginAction = PluginActionRef(action, parsed, inputArg.ifEmpty { null })
                }
            }
        }
        runBlocking { pebble.sendNotification(notification) }
        return true
    }

    fun openConfig(libPebble: LibPebble, uuid: String, owner: String, onEvent: (String) -> Unit): String {
        val pebble = libPebble as? LibPebble3 ?: return error("UNAVAILABLE", "Plugin runtime is unavailable")
        val id = runCatching { Uuid.parse(uuid) }.getOrNull() ?: return error("INVALID_ID", "Invalid plugin UUID")
        return runBlocking {
            val url = pebble.appConfigPageUrl(id) ?: return@runBlocking error("NO_CONFIG", "Plugin has no settings page")
            val target = pebble.configMessageTarget(uuid) ?: return@runBlocking error("NO_CONFIG", "Plugin has no settings handler")
            val app = pebble.getLockerApp(id).first()
            val properties = (app as? LockerWrapper.NormalApp)?.properties
            val trusted = app is LockerWrapper.NormalApp && !app.sideloaded &&
                AppCapability.WebSignIn in (properties?.capabilities.orEmpty()) &&
                properties?.pbwUrl?.startsWith("https://appstore-api.repebble.com/api/") == true
            val domains = pebble.configPageDomains(id).orEmpty()
            val token = UUID.randomUUID().toString()
            val events = Channel<String>(64)
            val session = ConfigSession(pebble, uuid, owner, events)
            val collector = sessionScope.launch(start = CoroutineStart.UNDISPATCHED) {
                target.configMessages.collect { message ->
                    if (!events.trySend(message).isSuccess) {
                        session.overflowed = true
                        events.close()
                        onEvent(token)
                        cancel()
                    } else {
                        onEvent(token)
                    }
                }
            }
            session.collector = collector
            sessions[token] = session
            runCatching { target.openConfigSession() }.getOrElse {
                sessions.remove(token, session)
                closeSession(token, session)
                return@runBlocking error("CONFIG_FAILED", "Plugin settings could not be opened")
            }
            buildJsonObject {
                put("token", token); put("url", url); put("webSignIn", trusted)
                put("domains", JsonArray(domains.map(::JsonPrimitive)))
                put("name", pebble.getAllPlugins().firstOrNull { it.pluginUuid == id }?.name.orEmpty())
            }.toString()
        }
    }

    fun configMessage(libPebble: LibPebble, token: String, message: String, owner: String): String {
        val session = sessions[token] ?: return error("INVALID_SESSION", "Plugin config session is closed")
        if (!configSessionOwnerMatches(session.owner, owner)) return error("INVALID_SESSION", "Plugin config session belongs to another UI")
        if (session.pebble !== libPebble) return error("INVALID_SESSION", "Plugin config session is invalid")
        val target = session.pebble.configMessageTarget(session.uuid) ?: return error("NO_CONFIG", "Plugin has no settings handler")
        return runBlocking { target.onConfigMessage(message)?.let { it } ?: "null" }
    }

    fun readConfigEvents(libPebble: LibPebble, token: String, owner: String): String {
        val session = sessions[token] ?: return error("INVALID_SESSION", "Plugin config session is closed")
        if (!configSessionOwnerMatches(session.owner, owner)) return error("INVALID_SESSION", "Plugin config session belongs to another UI")
        if (session.pebble !== libPebble) return error("INVALID_SESSION", "Plugin config session is invalid")
        if (session.overflowed) return error("CONFIG_EVENT_OVERFLOW", "Plugin config events exceeded the session limit")
        val messages = buildList {
            while (true) add(session.events.tryReceive().getOrNull() ?: break)
        }.map { message ->
            runCatching { json.parseToJsonElement(message) }
                .getOrElse { JsonPrimitive(message) }
        }
        return JsonArray(messages).toString()
    }

    fun closeConfig(libPebble: LibPebble, token: String, owner: String) {
        val session = sessions[token] ?: return
        if (session.pebble !== libPebble) return
        if (!configSessionOwnerMatches(session.owner, owner)) return
        if (!sessions.remove(token, session)) return
        closeSession(token, session)
    }

    private fun closeSession(token: String, session: ConfigSession) {
        session.collector.cancel()
        session.events.close()
        val target = session.pebble.configMessageTarget(session.uuid) ?: return
        runBlocking { target.closeConfigSession() }
    }

    fun closeOwner(owner: String) {
        sessions.entries.removeIf { (_, session) ->
            if (session.owner != owner) return@removeIf false
            closeSession(session.uuid, session)
            true
        }
    }

    fun closePlugin(uuid: String) {
        sessions.entries.removeIf { (_, session) ->
            if (session.uuid != uuid) return@removeIf false
            closeSession(session.uuid, session)
            true
        }
    }

    fun remove(libPebble: LibPebble, uuid: String): Boolean {
        // Built-ins are controlled through enable/disable; JS plugins are owned by the locker.
        val id = runCatching { Uuid.parse(uuid) }.getOrNull() ?: return false
        val pebble = libPebble as? LibPebble3 ?: return false
        pebble.getAllPlugins().firstOrNull { it.pluginUuid == id } ?: return false
        val app = runBlocking { pebble.getLockerApp(id).first() }
        if ((app as? LockerWrapper.NormalApp)?.properties?.type != AppType.Plugin) return false
        closePlugin(uuid)
        return runBlocking { pebble.removeApp(id) }
    }

    fun setEnabled(libPebble: LibPebble, uuid: String, enabled: Boolean): Boolean {
        val id = runCatching { Uuid.parse(uuid) }.getOrNull() ?: return false
        val pebble = libPebble as? LibPebble3 ?: return false
        if (runBlocking { pebble.nativePlugins().first() }.none { it.pluginUuid == id }) return false
        pebble.setBuiltInPluginEnabled(id, enabled)
        return true
    }

    fun setPreferredSource(libPebble: LibPebble, category: String, item: String, uuid: String): Boolean {
        if (category.isBlank() || item.isBlank()) return false
        val pebble = libPebble as? LibPebble3 ?: return false
        val pluginUuid = if (uuid.isBlank()) null else runCatching { Uuid.parse(uuid) }.getOrNull() ?: return false
        if (pluginUuid != null) {
            val plugin = pebble.getAllPlugins().firstOrNull { it.pluginUuid == pluginUuid }
                ?: runBlocking { pebble.nativePlugins().first() }.firstOrNull { it.pluginUuid == pluginUuid }
            if (plugin == null || plugin.sources.none { it.serves(category, item) }) return false
        }
        pebble.setPreferredSourcePlugin(category, item, pluginUuid)
        return true
    }

    fun install(libPebble: LibPebble, storeId: String, review: suspend (PbwApp) -> Map<String, Boolean?>?): String {
        val id = AppstoreListingId.parse(storeId) ?: return error("INVALID_ID", "Invalid store ID")
        if (!id.core) return error("UNSUPPORTED", "Only Core plugin listings are supported")
        val pebble = libPebble as? LibPebble3 ?: return error("UNAVAILABLE", "Plugin runtime is unavailable")
        return runBlocking {
            val file = Files.createTempFile("rockpool-plugin-", ".pbw").toFile()
            try {
                val metadata = CoreAppstore.downloadPbw(id, "", file) ?: return@runBlocking error("NOT_FOUND", "Plugin listing not found")
                val pbw = PbwApp(KPath(file.absolutePath))
                if (!storePackageMatches(metadata.uuid, pbw.info.uuid)) {
                    return@runBlocking error("INVALID_PACKAGE", "Store package identity does not match listing")
                }
                if (pbw.info.loadablePlugin == null || pbw.hasWatchappBuild()) {
                    return@runBlocking error("INVALID_PACKAGE", "Store package is not a phone plugin")
                }
                val decisions = review(pbw) ?: return@runBlocking error("REVIEW_CANCELLED", "Plugin permission review was cancelled")
                val ok = runCatching { pebble.sideloadApp(KPath(file.absolutePath), metadata, decisions) }.getOrElse {
                    return@runBlocking error("INSTALL_FAILED", "Plugin installation failed")
                }
                if (ok) "{\"ok\":true}" else error("INSTALL_FAILED", "Plugin installation failed")
            } finally {
                file.delete()
            }
        }
    }

    fun installAsync(
        libPebble: LibPebble,
        storeId: String,
        owner: String,
        scope: CoroutineScope,
        review: suspend (PbwApp) -> Map<String, Boolean?>?,
        onComplete: (String, String) -> Unit,
    ): String {
        val id = AppstoreListingId.parse(storeId)
            ?: return error("INVALID_ID", "Invalid store ID")
        if (!id.core) return error("UNSUPPORTED", "Only Core plugin listings are supported")
        installOperations.entries.removeIf {
            (it.value.completedAt?.let { completed -> System.currentTimeMillis() - completed > 10 * 60 * 1000 } == true)
        }
        if (installOperations.size >= 128) return error("BUSY", "Too many plugin installations are in progress")
        val operation = UUID.randomUUID().toString()
        installOperations[operation] = InstallOperation(owner)
        scope.launch {
            val result = runCatching { install(libPebble, storeId, review) }
                .getOrElse { error("INSTALL_FAILED", "Plugin installation failed") }
            installOperations[operation]?.let {
                it.completedAt = System.currentTimeMillis()
                it.result = result
            }
            onComplete(operation, result)
        }
        return buildJsonObject {
            put("ok", true)
            put("operation", operation)
        }.toString()
    }

    fun installStatus(operation: String, owner: String): String {
        installOperations.entries.removeIf {
            (it.value.completedAt?.let { completed -> System.currentTimeMillis() - completed > 10 * 60 * 1000 } == true)
        }
        val entry = installOperations[operation] ?: return error("INVALID_OPERATION", "Plugin installation is unknown")
        if (entry.owner != owner) return error("INVALID_OPERATION", "Plugin installation belongs to another UI")
        val result = entry.result ?: return "{\"ok\":true,\"pending\":true}"
        return result
    }

    private fun metadata(plugin: PluginMetadata, pebble: LibPebble3?) = buildJsonObject {
        val app = pebble?.let { runBlocking { it.getLockerApp(plugin.pluginUuid).first() } }
        val properties = (app as? LockerWrapper.NormalApp)?.properties
        val builtin = plugin.scriptPath == null
        put("uuid", plugin.pluginUuid.toString())
        put("name", plugin.name)
        put("description", plugin.description)
        put("storeId", properties?.storeId.orEmpty())
        put("builtin", builtin)
        put("phoneOnly", properties?.type == AppType.Plugin)
        put("enabled", if (builtin) plugin.pluginUuid !in (pebble?.disabledBuiltInPlugins?.value ?: emptySet()) else true)
        put("configurable", (app as? LockerWrapper.NormalApp)?.configurable ?: false)
        put("actions", json.encodeToJsonElement(ListSerializer(io.rebble.libpebblecommon.plugin.ActionDeclaration.serializer()), plugin.actions))
        put("sources", json.encodeToJsonElement(ListSerializer(io.rebble.libpebblecommon.plugin.SourceDeclaration.serializer()), plugin.sources))
        put("preferredSources", buildJsonObject {
            pebble?.preferredSourcePlugins?.value.orEmpty().forEach { (key, value) -> put(key, value.toString()) }
        })
    }

    internal fun typeMatches(type: String, value: kotlinx.serialization.json.JsonElement): Boolean = when (type) {
        "string" -> value is JsonPrimitive && value.isString
        "boolean" -> value is JsonPrimitive && !value.isString && (value.content == "true" || value.content == "false")
        "number" -> value is JsonPrimitive && !value.isString && value.content.toDoubleOrNull()?.isFinite() == true
        "integer" -> value is JsonPrimitive && !value.isString &&
            value.content.toBigDecimalOrNull()?.stripTrailingZeros()?.scale()?.let { it <= 0 } == true
        "object" -> value is kotlinx.serialization.json.JsonObject
        "array" -> value is JsonArray
        "null" -> value.toString() == "null"
        else -> true
    }

    internal fun validateActionArguments(
        declaration: io.rebble.libpebblecommon.plugin.ActionDeclaration,
        args: JsonObject,
        inputArg: String,
    ): Boolean {
        if (declaration.requiredParams.any { it != inputArg && !args.containsKey(it) }) return false
        val properties = declaration.parameters?.get("properties")?.jsonObject.orEmpty()
        if (inputArg.isNotEmpty()) {
            val type = (properties[inputArg] as? JsonObject)?.get("type") ?: return false
            if (!schemaTypeMatches(type, JsonPrimitive(""))) return false
        }
        return args.all { (key, value) ->
            properties[key]?.jsonObject?.get("type")?.let { schemaTypeMatches(it, value) } != false
        }
    }

    private fun schemaTypeMatches(schema: kotlinx.serialization.json.JsonElement, value: kotlinx.serialization.json.JsonElement): Boolean =
        when (schema) {
            is JsonPrimitive -> typeMatches(schema.content, value)
            is JsonArray -> schema.any { schemaTypeMatches(it, value) }
            else -> true
        }

    internal fun configSessionOwnerMatches(expected: String, actual: String): Boolean =
        expected.isNotEmpty() && expected == actual

    internal fun storePackageMatches(listing: Uuid, packageUuid: String): Boolean =
        runCatching { Uuid.parse(packageUuid) }.getOrNull() == listing

    internal fun watchActionUsesReply(inputArg: String): Boolean = inputArg.isNotEmpty()

    internal fun watchActionType(inputArg: String): TimelineItem.Action.Type =
        if (watchActionUsesReply(inputArg)) TimelineItem.Action.Type.Response
        else TimelineItem.Action.Type.Generic

    internal fun watchActionBody(description: String, action: String): String =
        description.ifEmpty { action }

    private fun error(code: String, message: String) =
        buildJsonObject { put("ok", false); put("code", code); put("error", message) }.toString()
}
