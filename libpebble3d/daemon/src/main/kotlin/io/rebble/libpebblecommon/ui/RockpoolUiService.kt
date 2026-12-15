package io.rebble.libpebblecommon.ui

import io.rebble.libpebblecommon.rockpool.SelectedLocker
import io.rebble.libpebblecommon.rockpool.NotificationIconColors
import io.rebble.libpebblecommon.rockpool.notificationAppDefaults

import co.touchlab.kermit.Logger
import io.rebble.libpebblecommon.linux.web.AppstoreListingId
import io.rebble.libpebblecommon.metadata.WatchType
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.collectLatest
import io.rebble.libpebblecommon.connection.LibPebble3
import io.rebble.libpebblecommon.locker.LockerWrapper
import io.rebble.libpebblecommon.permissions.readFilesKey
import io.rebble.libpebblecommon.permissions.writeFilesKey
import io.rebble.libpebblecommon.permissions.fileScopeOf
import io.rebble.libpebblecommon.permissions.InstallReview
import io.rebble.libpebblecommon.permissions.PermissionStatus
import io.rebble.libpebblecommon.plugin.files.FileAccessMode
import io.rebble.libpebblecommon.rockpool.SailfishPluginFileSystem
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import kotlin.uuid.Uuid
import io.rebble.libpebblecommon.LibPebbleConfig
import io.rebble.libpebblecommon.connection.ActiveDevice
import io.rebble.libpebblecommon.connection.BleDiscoveredPebbleDevice
import io.rebble.libpebblecommon.connection.BondedWatchImportOutcome
import io.rebble.libpebblecommon.connection.bt.ble.bluez.BluezManager
import io.rebble.libpebblecommon.connection.CommonConnectedDevice
import io.rebble.libpebblecommon.connection.DiscoveredPebbleDevice
import io.rebble.libpebblecommon.connection.FirmwareUpdateCheckResult
import io.rebble.libpebblecommon.connection.endpointmanager.FirmwareUpdater
import io.rebble.libpebblecommon.connection.KnownPebbleDevice
import io.rebble.libpebblecommon.connection.LibPebble
import io.rebble.libpebblecommon.connection.PebbleBtClassicIdentifier
import io.rebble.libpebblecommon.connection.PebbleDevice
import io.rebble.libpebblecommon.database.dao.AppWithCount
import io.rebble.libpebblecommon.linux.weather.OpenMeteoWeatherClient
import io.rebble.libpebblecommon.linux.weather.OpenMeteoWeatherPins
import io.rebble.libpebblecommon.locker.AppType
import io.rebble.libpebblecommon.rockpool.PrivacyQuietTimeCoordinator
import io.rebble.libpebblecommon.rockpool.QuietTimeSchedules
import io.rebble.libpebblecommon.rockpool.Droidpool
import io.rebble.libpebblecommon.rockpool.RockpoolSettings
import io.rebble.libpebblecommon.rockpool.RockpoolDictationSettings
import io.rebble.libpebblecommon.rockpool.SendTextConfigurationCoordinator
import io.rebble.libpebblecommon.util.GeolocationPositionResult
import io.rebble.libpebblecommon.util.SystemGeolocation
import io.rebble.libpebblecommon.rockpool.DevConnectionStateObserver
import io.rebble.libpebblecommon.rockpool.CoreStoreCredentials
import io.rebble.libpebblecommon.rockpool.AccountSettingsCoordinator
import io.rebble.libpebblecommon.rockpool.BondedWatchForgetCoordinator
import io.rebble.libpebblecommon.rockpool.BondedWatchForgetOutcome
import io.rebble.libpebblecommon.rockpool.NotificationFilterCoordinator
import io.rebble.libpebblecommon.rockpool.ProfileSettingsChange
import io.rebble.libpebblecommon.rockpool.ProfileSettingsCoordinator
import io.rebble.libpebblecommon.rockpool.HealthSettingsCoordinator
import io.rebble.libpebblecommon.rockpool.HealthSettingsUpdate
import io.rebble.libpebblecommon.rockpool.LibPebbleConfigMutationCoordinator
import io.rebble.libpebblecommon.rockpool.LibPebbleConfigUpdate
import io.rebble.libpebblecommon.rockpool.TimelineWindowCoordinator
import io.rebble.libpebblecommon.rockpool.loadPlatformNotificationFilters
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.mapNotNull
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.retryWhen
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.freedesktop.dbus.DBusPath
import org.freedesktop.dbus.connections.impl.DBusConnection
import org.freedesktop.dbus.connections.impl.DBusConnectionBuilder
import org.freedesktop.dbus.messages.DBusSignal
import org.freedesktop.dbus.types.Variant
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Duration.Companion.seconds

private const val WEATHER_PINS_ENABLED = "timeline.weatherPinsEnabled"

internal data class RockpoolFirmwareStatus(
    val available: Boolean,
    val candidateVersion: String,
    val releaseNotes: String,
) {
    fun shouldSignalAfter(previous: RockpoolFirmwareStatus): Boolean = this != previous
}

internal fun CommonConnectedDevice.currentFirmwareOffer(coreRevision: Long): FirmwareUpdateCheckResult.FoundUpdate? {
    val update = firmwareUpdateAvailable.result as? FirmwareUpdateCheckResult.FoundUpdate ?: return null
    return update.takeIf { it.accountRevision == null || it.accountRevision == coreRevision }
}

private fun rockpoolFirmwareStatus(device: PebbleDevice?, coreRevision: Long): RockpoolFirmwareStatus {
    val update = (device as? CommonConnectedDevice)?.currentFirmwareOffer(coreRevision)
    return RockpoolFirmwareStatus(
        available = update != null,
        candidateVersion = update?.version?.stringVersion.orEmpty(),
        releaseNotes = update?.notes.orEmpty(),
    )
}

/**
 * Claims org.rockpool on the session bus and maintains the Manager object plus one Pebble object
 * per known watch for the Rockpool Silica UI.
 */
internal class RockpoolUiService(
    private val appStore: RockpoolAppStore,
    private val selectedLocker: SelectedLocker,
    private val coreCredentials: CoreStoreCredentials,
    private val droidpool: Droidpool,
    private val libPebble: LibPebble,
    private val importBondedWatches:
        suspend (beginCommit: () -> Boolean) -> BondedWatchImportOutcome,
    private val bondedWatchForget: BondedWatchForgetCoordinator,
    private val settings: RockpoolSettings,
    private val notificationFilters: NotificationFilterCoordinator,
    private val accountSettings: AccountSettingsCoordinator,
    private val profileSettings: ProfileSettingsCoordinator,
    private val healthSettings: HealthSettingsCoordinator,
    private val timelineWindow: TimelineWindowCoordinator,
    private val classicAvailable: Boolean,
    private val configFitsStorage: (LibPebbleConfig) -> Boolean = { true },
    private val sendTextConfiguration: SendTextConfigurationCoordinator? = null,
    private val privacyQuietTime: PrivacyQuietTimeCoordinator? = null,
    private val iconColors: NotificationIconColors? = null,
    private val pluginFiles: SailfishPluginFileSystem? = null,
    private val dictationSettings: RockpoolDictationSettings = RockpoolDictationSettings(settings),
) {
    private val logger = Logger.withTag("RockpoolUiService")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val quietTimeSchedules = QuietTimeSchedules(settings, libPebble)
    private val installReviews = RockpoolInstallReviews()
    private val lockerCopy = LockerCopy(libPebble, selectedLocker)
    private val reconnecting = AtomicBoolean(false)
    private val observersStarted = AtomicBoolean(false)
    private val connectionLock = Any()
    private val battery = RockpoolBattery(
        settings,
        { address, name, percentage -> notifyLowWatchBattery(settings, address, name, percentage) },
        { address -> emitSignal(RockpoolPebble.BatteryPercentageChanged("$PATH_PREFIX${address.replace(":", "_")}")) },
        { address -> dismissLowWatchBattery(settings, address) },
    )
    private val weatherPinsEnabled = MutableStateFlow(settings.getBool(WEATHER_PINS_ENABLED, true))
    private val weatherCoordinator = RockpoolWeatherCoordinator(settings, libPebble)
    private val firmwareNotification = RockpoolFirmwareNotification(settings)
    // libpebble3 keeps health history per account, not per watch. Every exported legacy Pebble
    // object therefore shares this read-only projection and receives the same update signal.
    private val healthData = RockpoolHealthDataCoordinator(libPebble)
    private val weatherClient = OpenMeteoWeatherClient()
    private val weatherLocationNameResolver = GeoClueCurrentLocationNameResolver()
    private val weatherAutoRefresh = RockpoolWeatherAutoRefresh(
        scope = scope,
        coordinator = weatherCoordinator,
        units = { if (healthSettings.currentSuspend().imperialUnits) "e" else "m" },
        fetch = { target, coordinates, units ->
            weatherClient.fetch(
                latitude = coordinates.latitude,
                longitude = coordinates.longitude,
                imperial = units == "e",
                includePinDays = target.key == CURRENT_LOCATION_UUID,
            )?.toRockpoolWeatherObservation()
        },
        resolveCurrentLocation = {
            (libPebble.getCurrentPosition(
                maximumAge = SystemGeolocation.DEFAULT_MAX_AGE,
                timeout = SystemGeolocation.DEFAULT_TIMEOUT,
                // Sailfish maps a coarse request to non-satellite-only positioning. Request all
                // methods so BeaconDB/network fixes remain eligible while GPS can act as fallback.
                highAccuracy = true,
            ) as? GeolocationPositionResult.Success)?.let { position ->
                RockpoolWeatherCoordinates(
                    latitude = position.latitude,
                    longitude = position.longitude,
                    horizontalAccuracy = position.accuracy,
                )
            }
        },
        resolveCurrentLocationName = weatherLocationNameResolver::resolve,
        onFailure = { logger.w { "automatic weather refresh failed" } },
    )
    private val notificationAppearance = RockpoolNotificationAppearanceCoordinator(libPebble)
    private val configMutations = LibPebbleConfigMutationCoordinator.forLibPebble(libPebble)
    private val notificationFilterMutations = RockpoolNotificationFilterMutations(
        scope = scope,
        notificationFilters = notificationFilters,
        applicationName = { sourceId ->
            libPebble.notificationApps().first()
                .find { it.app.packageName == sourceId }
                ?.app
                ?.name
        },
    )

    @Volatile
    private var latestNotificationApps: List<AppWithCount> = emptyList()

    @Volatile
    private var connection: DBusConnection? = null
    private val exported = LinkedHashMap<String, ExportedWatch>() // address -> object
    private val notificationSourcePublisher = RockpoolNotificationSourcePublisher(
        snapshot = {
            rockpoolNotificationSources(
                latestNotificationApps,
                loadPlatformNotificationFilters(settings),
            ).map { source ->
                source.copy(defaultColorName = notificationAppDefaults(
                    source.sourceId, source.icon, iconColors?.cached(source.sourceId, source.icon),
                ).second)
            }
        },
        emit = { source ->
            broadcastSignal { targetPath ->
                RockpoolPebble.NotificationFilterChanged(
                    targetPath,
                    source.sourceId,
                    source.name,
                    source.icon,
                    source.enabled,
                )
            }
        },
        onFailure = { error ->
            logger.w { "notification source publication failed: ${error.message}" }
        },
    )

    init {
        iconColors?.addListener { notificationSourcePublisher.invalidate() }
        profileSettings.addListener(::profileSettingsChanged)
        healthSettings.addListener(::healthSettingsChanged)
        configMutations.addListener(::libPebbleConfigChanged)
        notificationFilters.addListener {
            notificationSourcePublisher.invalidate()
        }
    }

    private data class ExportedWatch(
        val path: String,
        val obj: RockpoolPebbleObject,
        val devConnectionObserver: DevConnectionStateObserver,
        var connected: Boolean,
        var connectionState: Int,
        var connectionError: String,
        var upgradingFirmware: Boolean = false,
        var firmwareUpdateError: String = "",
        var firmwareStatus: RockpoolFirmwareStatus = RockpoolFirmwareStatus(false, "", ""),
        var languageStatus: RockpoolLanguageStatus = RockpoolLanguageStatus("", null),
    )

    @Volatile
    private var scanning = false

    @Volatile
    private var scanResults: List<Variant<*>> = emptyList()

    private val scanCandidatesLock = Any()
    private val scanCandidates =
        LinkedHashMap<String, RockpoolScanCandidate<DiscoveredPebbleDevice>>()

    // Addresses BlueZ has bonded, refreshed when a scan starts. Discovered watches whose address
    // is in here are already paired and are hidden from the scan results (see updateScanResults).
    @Volatile
    private var bondedAddresses: Set<String> = emptySet()

    private val mixedScanSession = RockpoolMixedScanSession(
        scope = scope,
        startBle = { libPebble.startBleScan() },
        stopBle = { libPebble.stopBleScan() },
        startClassic = { libPebble.startClassicScan() },
        stopClassic = { libPebble.stopClassicScan() },
        classicAvailable = classicAvailable,
        onStarted = {
            synchronized(scanCandidatesLock) { scanCandidates.clear() }
            publishScanResults(emptyList())
        },
        onActiveChanged = ::setScanning,
        onFailure = { operation, error -> logger.e(operation, error) },
    )

    private val scanCoordinator = RockpoolScanCoordinator(
        scope = scope,
        reconcileBondedWatches = ::reconcileBondedWatches,
        refreshBondedAddresses = { BluezManager.bondedAddresses() },
        applyBondedAddresses = { bondedAddresses = it },
        recomputeResults = { updateScanResults(libPebble.currentWatches) },
        startScan = { mixedScanSession.start() },
        stopScan = { mixedScanSession.stop() },
        onReconcileFailure = { logger.e("StartScan bonded-watch import", it) },
        onRefreshFailure = { logger.e("StartScan bonded-address refresh", it) },
        onScanFailure = { operation, error -> logger.e(operation, error) },
    )

    private val connectCoordinator = RockpoolConnectCoordinator(scope) { address ->
        connectRockpoolWatch(address, libPebble.currentWatches, ::connectCandidate)
    }

    private suspend fun reconcileBondedWatches(beginCommit: () -> Boolean) {
        when (val outcome = importBondedWatches(beginCommit)) {
            is BondedWatchImportOutcome.Completed -> {
                if (outcome.imported > 0) {
                    logger.i {
                        "StartScan imported ${outcome.imported} bonded watches " +
                            "(${outcome.existing} existing, ${outcome.aliases} aliases)"
                    }
                }
            }
            BondedWatchImportOutcome.Unavailable ->
                logger.w { "StartScan bonded-watch enumeration is unavailable" }
            BondedWatchImportOutcome.PersistenceFailed ->
                logger.w { "StartScan could not persist imported bonded watches" }
            BondedWatchImportOutcome.Cancelled -> Unit
        }
    }

    // Named class (not an anonymous object): dbus-java invokes exported objects reflectively,
    // so this needs a stable class name in the native-image reflection config.
    internal inner class ManagerObject : RockpoolManager {
        override fun getObjectPath() = MANAGER_PATH
        override fun isRemote() = false
        private fun requireRockpoolUi(): String {
            val sender = DBusConnection.getCallInfo()?.source
            check(sender != null && sender == connection?.getDBusOwnerName("org.rockpool.UI")) {
                "This operation requires the Rockpool UI"
            }
            return sender
        }

        override fun AnswerInstallReview(token: String, decisionsJson: String): Boolean {
            return installReviews.answer(requireRockpoolUi(), token, decisionsJson)
        }

        override fun GetWeatherPinsEnabled(): Boolean = weatherPinsEnabled.value

        override fun GetDictationEnabled(): Boolean = dictationSettings.enabled.value

        override fun SetDictationEnabled(enabled: Boolean): Boolean {
            requireRockpoolUi()
            return dictationSettings.setEnabled(enabled)
        }

        @Synchronized
        override fun SetWeatherPinsEnabled(enabled: Boolean): Boolean {
            requireRockpoolUi()
            if (weatherPinsEnabled.value == enabled) return true
            if (!settings.setChecked(WEATHER_PINS_ENABLED, enabled.toString())) return false
            weatherPinsEnabled.value = enabled
            if (enabled) weatherAutoRefresh.trigger()
            return true
        }

        override fun GetDroidpoolWatch(): String {
            requireRockpoolUi()
            return droidpool.pairedWatch
        }

        override fun SetDroidpoolPairing(address: String, code: String): Boolean {
            requireRockpoolUi()
            if (code.isNotEmpty() && libPebble.currentWatches.filterIsInstance<KnownPebbleDevice>()
                    .none { it.identifier.asString.equals(address, true) }) return false
            return droidpool.configure(address, code)
        }

        override fun GetCoreAccount(): List<String> = coreCredentials.profile()

        override fun SetCoreAccount(refreshToken: String, uid: String, displayName: String, email: String): Boolean {
            requireRockpoolUi()
            return runBlocking { libPebble.transitionLockerSelection { coreCredentials.save(refreshToken, uid, displayName, email) } }
        }

        override fun ClearCoreAccount(): Boolean {
            requireRockpoolUi()
            return runBlocking { libPebble.transitionLockerSelection(coreCredentials::clear) }
        }

        override fun PreviewLockerCopy(source: String): String {
            requireRockpoolUi()
            return runBlocking { lockerCopy.preview(source) }
        }

        override fun CopyLockerApp(preview: String): Int {
            requireRockpoolUi()
            return runBlocking { lockerCopy.copy(preview) }
        }

        override fun GetPreferredAppstore(): String = appStore.selection.value.source.value

        override fun SetPreferredAppstore(source: String): Boolean {
            val wanted = RockpoolAppStoreSource.parse(source) ?: return false
            return runBlocking {
                libPebble.transitionLockerSelection {
                    appStore.select(wanted) {
                        emitSignal(RockpoolManager.PreferredAppstoreChanged(MANAGER_PATH, wanted.value))
                    }
                }
            }
        }

        override fun GetAppStoreListing(
            uuid: String, storeId: String, hardware: String, source: String, version: String,
        ): String {
            val selection = appStore.selection.value
            if (selection.source.value != source) return ""
            val appId = runCatching { parseRockpoolAppUuid(uuid) }.getOrNull() ?: return ""
            val installedStoreId = AppstoreListingId.parse(storeId) ?: return ""
            val watchType = WatchType.fromCodename(hardware)?.takeIf { it.codename == hardware } ?: return ""
            return runBlocking {
                suspend fun installedTarget(): RockpoolAppUpdateTarget? {
                    val watches = libPebble.currentWatches.filterIsInstance<KnownPebbleDevice>()
                        .filter { it.watchType.watchType == watchType }
                        .map { it.identifier.asString to watchType }
                    val app = libPebble.getLockerApp(appId).first() ?: return null
                    return rockpoolAppUpdateTargets(listOf(app), watches).firstOrNull {
                        it.storeId == installedStoreId.value && it.version == version
                    }
                }
                try {
                    val installed = installedTarget() ?: return@runBlocking ""
                    val listing = appStore.lookup(selection, installed) ?: return@runBlocking ""
                    if (installedTarget() == installed && appStore.isCurrent(selection)) listing.toJson() else ""
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    logger.w { "App store listing lookup failed for $appId: ${e.message}" }
                    ""
                }
            }
        }

        override fun GetAppPermissions(uuid: String): String {
            requireRockpoolUi()
            val id = Uuid.parse(uuid.removeSurrounding("{", "}"))
            return runBlocking {
                check(libPebble.getLockerApp(id).first() is LockerWrapper.NormalApp) { "App is no longer installed" }
                val rows = libPebble.appPermissionStatuses(id).first()
                val plugins = libPebble.pluginPermissions().first()
                val folders = rows.orEmpty().filter { fileScopeOf(it.permission) != null }
                    .groupBy { fileScopeOf(it.permission)!! }
                val handles = if (folders.isEmpty()) emptyMap() else libPebble.pluginFileHandles(id).associateBy { it.id }
                val selected = folders.map { (scope, choices) ->
                    val handle = handles[scope]
                    val key = when (handle?.mode) {
                        FileAccessMode.Read -> readFilesKey(scope)
                        FileAccessMode.ReadWrite -> writeFilesKey(scope)
                        null -> choices.first().permission
                    }
                    val row = choices.firstOrNull { it.permission == key } ?: choices.first()
                    row.copy(permission = key, status = if (handle == null) PermissionStatus.Denied else PermissionStatus.Granted)
                }
                val permissions = rows.orEmpty().filter { fileScopeOf(it.permission) == null } + selected
                buildJsonObject {
                    put("known", rows != null)
                    putJsonArray("permissions") {
                        permissions.sortedBy { it.permission }.forEach { row ->
                            addJsonObject {
                                put("key", row.permission)
                                put("label", plugins[row.permission]?.label.orEmpty())
                                put("status", row.status.name)
                                put("reason", row.reason.orEmpty())
                                put("required", JsonPrimitive(row.required))
                                put("editable", fileScopeOf(row.permission) == null)
                                fileScopeOf(row.permission)?.let { scope ->
                                    put("folderPath", pluginFiles?.pathForScope(scope).orEmpty())
                                }
                            }
                        }
                    }
                }.toString()
            }
        }

        override fun SetAppPermission(uuid: String, key: String, granted: Boolean): Boolean {
            requireRockpoolUi()
            val id = Uuid.parseOrNull(uuid.removeSurrounding("{", "}")) ?: return false
            if (fileScopeOf(key) != null) return false
            return runBlocking { (libPebble as? LibPebble3)?.setInstalledAppPermission(id, key, granted) == true }
        }

        override fun GrantAppFolder(uuid: String, path: String, writable: Boolean): Boolean {
            requireRockpoolUi()
            val id = Uuid.parseOrNull(uuid.removeSurrounding("{", "}")) ?: return false
            val files = pluginFiles ?: return false
            return runBlocking {
                val scope = files.scopeForFolder(path) ?: return@runBlocking false
                val mode = if (writable) FileAccessMode.ReadWrite else FileAccessMode.Read
                (libPebble as? LibPebble3)?.grantInstalledAppFolder(id, scope, mode, path) == true
            }
        }

        override fun RevokeAppFolder(uuid: String, scope: String): Boolean {
            requireRockpoolUi()
            val id = Uuid.parseOrNull(uuid.removeSurrounding("{", "}")) ?: return false
            return runBlocking { (libPebble as? LibPebble3)?.revokeInstalledAppFolder(id, scope) == true }
        }

        override fun Version(): String = VERSION
        override fun ListWatches(): List<DBusPath> =
            synchronized(exported) { exported.values.map { DBusPath(it.path) } }

        override fun ListPlugins(): String {
            requireRockpoolUi()
            return RockpoolPlugins.list(libPebble)
        }

        override fun InstallPlugin(storeId: String): String {
            val owner = requireRockpoolUi()
            return RockpoolPlugins.installAsync(libPebble, storeId, owner, scope, { pbw ->
                libPebble.reviewPbwPermissions(pbw, this@RockpoolUiService::reviewInstall)
            }) { operation, result ->
                emitSignal(RockpoolManager.PluginInstallChanged(
                    MANAGER_PATH, operation, "finished", result,
                ))
            }
        }

        override fun GetPluginInstallStatus(operation: String): String {
            val owner = requireRockpoolUi()
            return RockpoolPlugins.installStatus(operation, owner)
        }

        override fun RemovePlugin(uuid: String): Boolean {
            requireRockpoolUi()
            return RockpoolPlugins.remove(libPebble, uuid)
        }

        override fun SetPluginEnabled(uuid: String, enabled: Boolean): Boolean {
            requireRockpoolUi()
            return RockpoolPlugins.setEnabled(libPebble, uuid, enabled)
        }

        override fun InvokePluginAction(uuid: String, action: String, argsJson: String): String {
            requireRockpoolUi()
            return RockpoolPlugins.invoke(libPebble, uuid, action, argsJson)
        }

        override fun SendPluginActionToWatch(uuid: String, action: String, argsJson: String, inputArg: String): Boolean {
            requireRockpoolUi()
            return RockpoolPlugins.sendToWatch(libPebble, uuid, action, argsJson, inputArg)
        }

        override fun OpenPluginConfig(uuid: String): String {
            val owner = requireRockpoolUi()
            return RockpoolPlugins.openConfig(libPebble, uuid, owner) { token ->
                emitSignal(RockpoolManager.PluginConfigEventsChanged(MANAGER_PATH, token))
            }
        }

        override fun PluginConfigMessage(token: String, message: String): String {
            val owner = requireRockpoolUi()
            return RockpoolPlugins.configMessage(libPebble, token, message, owner)
        }

        override fun ReadPluginConfigEvents(token: String): String {
            val owner = requireRockpoolUi()
            return RockpoolPlugins.readConfigEvents(libPebble, token, owner)
        }

        override fun ClosePluginConfig(token: String) {
            val owner = requireRockpoolUi()
            RockpoolPlugins.closeConfig(libPebble, token, owner)
        }

        override fun SetPreferredPluginSource(category: String, item: String, uuid: String): Boolean {
            requireRockpoolUi()
            return RockpoolPlugins.setPreferredSource(libPebble, category, item, uuid)
        }

        override fun StartScan() {
            // Refresh the bonded set first, so already-paired / dual-mode-misreporting watches
            // stay out of the fresh scan results (see updateScanResults).
            scanCoordinator.start()
        }

        override fun StopScan() {
            scanCoordinator.stop()
        }

        override fun IsScanning(): Boolean = scanning

        override fun ScanResults(): List<Variant<*>> {
            // Test hook: exercise the av/a{sv} marshalling + UI parsing without BT hardware.
            if (System.getenv("LIBPEBBLE3D_FAKE_SCAN") == "1") {
                return listOf(
                    scanResultVariant("Fake Pebble XYZW", "AA:BB:CC:DD:EE:FF", -42, "ble")
                )
            }
            return scanResults
        }

        override fun ConnectWatch(address: String) {
            if (!bondedWatchForget.connect(address)) {
                logger.w { "ConnectWatch: Forget is committing for $address" }
                return
            }
            scanCoordinator.stop()
            connectCoordinator.start(address)
        }

        override fun DisconnectWatch(address: String) {
            val device = findWatch("DisconnectWatch", address) ?: return
            val active = device as? ActiveDevice
            if (active == null) {
                logger.w {
                    "DisconnectWatch: $address is idle (${device::class.simpleName}); " +
                        "nothing to disconnect"
                }
                return
            }
            logger.i { "DisconnectWatch: disconnecting ${device.displayName()} ($address)" }
            active.disconnect()
        }

        override fun ForgetWatch(address: String) {
            val device = findWatch("ForgetWatch", address) ?: return
            val known = device as? KnownPebbleDevice
            if (known == null) {
                logger.w {
                    "ForgetWatch: $address was never paired (${device::class.simpleName})"
                }
                return
            }
            logger.i { "ForgetWatch: forgetting ${device.displayName()} ($address)" }
            scope.launch {
                when (
                    bondedWatchForget.forget(
                        address = address,
                        name = known.name,
                        beginCommit = { true },
                        disconnect = { (known as? ActiveDevice)?.disconnect() },
                        forgetPortable = known::forget,
                    )
                ) {
                    BondedWatchForgetOutcome.COMPLETED -> Unit
                    BondedWatchForgetOutcome.SUPERSEDED ->
                        logger.i { "ForgetWatch: reconnect superseded Forget for $address" }
                    else -> logger.w { "ForgetWatch: could not fully forget $address" }
                }
            }
        }

        private fun findWatch(caller: String, address: String): PebbleDevice? {
            val device = libPebble.currentWatches.firstOrNull {
                it.identifier.asString.equals(address, ignoreCase = true)
            }
            if (device == null) logger.w { "$caller: $address not found" }
            return device
        }
    }

    private val manager = ManagerObject()

    suspend fun reviewInstall(review: InstallReview): Map<String, Boolean>? {
        val conn = checkNotNull(connection) { "Permission review service is unavailable" }
        return installReviews.request(conn, review, libPebble.pluginPermissions().first())
    }

    fun start() {
        startObservers()
        ensureConnection()
    }

    /** Makes a delayed legacy import visible without requiring a daemon restart. */
    fun reloadWeatherSettings() {
        val changed = weatherCoordinator.reloadPersisted().getOrElse {
            logger.w { "persisted weather settings are invalid; keeping the live snapshot" }
            return
        }
        if (changed) weatherAutoRefresh.trigger()
    }

    private fun startObservers() {
        if (!observersStarted.compareAndSet(false, true)) return
        scope.launch {
            coreCredentials.changes.collect { emitSignal(RockpoolManager.CoreAccountChanged(MANAGER_PATH)) }
        }
        scope.launch {
            combine(appStore.selection, coreCredentials.changes) { selection, revision ->
                selection to if (selection.source.core) revision else 0L
            }.distinctUntilChanged().collectLatest {
                if (selectedLocker.currentLockerSession() != null) {
                    try {
                        libPebble.requestLockerSync().await()
                    } catch (e: CancellationException) {
                        throw e
                    } catch (_: Exception) {
                        logger.w { "Could not sync selected app locker" }
                    }
                }
            }
        }
        quietTimeSchedules.start(scope)
        notificationSourcePublisher.start(scope)
        watchWatches()
        scope.launch(Dispatchers.IO) {
            libPebble.watches.collect { watches ->
                watches.filterIsInstance<KnownPebbleDevice>().forEach { watch ->
                    firmwareNotification.update(
                        watch.identifier.asString, watch.name, rockpoolFirmwareStatus(watch, coreCredentials.changes.value),
                        (watch as? CommonConnectedDevice)?.firmwareUpdateState
                            is FirmwareUpdater.FirmwareUpdateStatus.Active,
                    )
                }
            }
        }
        scope.launch(Dispatchers.IO) {
            combine(libPebble.watches, bluezBatteryLevels(), battery.settingsRevision) { watches, bluez, _ ->
                watches.filterIsInstance<KnownPebbleDevice>().map { watch ->
                    RockpoolBatteryWatch(
                        watch.identifier.asString, watch.name,
                        watch is CommonConnectedDevice,
                        (watch as? CommonConnectedDevice)?.batteryLevel,
                    )
                } to bluez
            }.collect { (watches, bluez) -> battery.update(watches, bluez) }
        }
        watchLocker()
        watchNotificationApps()
        watchHealthData()
        scope.launch {
            libPebble.watchPrefs.collect {
                broadcastSignal { path -> RockpoolPebble.QuietTimeSettingsChanged(path) }
            }
        }
        scope.launch {
            privacyQuietTime?.revision?.collect {
                broadcastSignal { path -> RockpoolPebble.QuietTimeSettingsChanged(path) }
            }
        }
        watchScanning()
        scope.launch {
            val pins = OpenMeteoWeatherPins()
            combine(weatherCoordinator.primaryLocation, weatherPinsEnabled) { primary, enabled ->
                primary.takeIf { enabled }
            }.distinctUntilChanged().onEach { primary ->
                val observation = primary?.observation
                pins.replace(
                    primary?.name.orEmpty(),
                    observation?.timestampEpochSeconds ?: 0,
                    observation?.pinDays.orEmpty(),
                )
            }.retryWhen { cause, _ ->
                if (cause !is Exception || cause is CancellationException) return@retryWhen false
                logger.w(cause) { "Could not update weather timeline pins" }
                delay(30.seconds)
                true
            }.collect {}
        }
        weatherAutoRefresh.start()
    }

    private fun ensureConnection() {
        if (!reconnecting.compareAndSet(false, true)) return
        scope.launch {
            try {
                while (connection == null) {
                    try {
                        connectAndExport()
                    } catch (e: Exception) {
                        logger.w { "org.rockpool unavailable (${e.message}); retrying in 30s" }
                        delay(30.seconds)
                    }
                }
            } finally {
                reconnecting.set(false)
                // The connection can disappear between the loop condition and
                // clearing this guard, so retain exactly one reconnect loop.
                if (connection == null) ensureConnection()
            }
        }
    }

    private suspend fun connectAndExport() = withContext(Dispatchers.IO) {
        // This adapter must not share the primary io.rebble.libpebble3 connection.  D-Bus exports
        // belong to a connection rather than a well-known name, so a shared connection would
        // accidentally expose new objects through org.rockpool (and vice versa).
        val conn = DBusConnectionBuilder.forSessionBus().withShared(false).build()
        try {
            // Fails while rockpoold still owns the name: intentional, rockpoold keeps priority.
            conn.requestBusName(BUS_NAME)
            installReviews.watchUiOwner(conn, RockpoolPlugins::closeOwner)
            conn.exportObject(MANAGER_PATH, manager)
            synchronized(exported) {
                exported.values.forEach { conn.exportObject(it.path, it.obj) }
                synchronized(connectionLock) { connection = conn }
            }
        } catch (e: Exception) {
            conn.disconnect()
            throw e
        }
        logger.i { "org.rockpool exported on the session bus" }
        watchBusConnection(conn)
    }

    /** dbus-java has no disconnect callback, so probe and re-export on loss. */
    private fun watchBusConnection(conn: DBusConnection) {
        scope.launch(Dispatchers.IO) {
            while (connection === conn) {
                delay(BUS_HEALTH_INTERVAL)
                if (connection !== conn) break
                val healthy = runCatching {
                    conn.getNames()
                    true
                }.getOrDefault(false)
                if (!healthy) {
                    markConnectionLost(conn)
                    break
                }
            }
        }
    }

    private fun markConnectionLost(conn: DBusConnection) {
        val detached = synchronized(connectionLock) {
            if (connection !== conn) false else {
                connection = null
                true
            }
        }
        if (!detached) return
        installReviews.disconnected(conn)
        runCatching { conn.getDBusOwnerName("org.rockpool.UI") }.getOrNull()?.let(RockpoolPlugins::closeOwner)
        runCatching { conn.disconnect() }
        logger.w { "org.rockpool session-bus connection lost; reconnecting" }
        ensureConnection()
    }

    private fun watchScanning() = Unit

    private fun watchWatches() {
        scope.launch {
            libPebble.watches.collect { devices ->
                updateScanResults(devices)
                val known = devices.filterIsInstance<KnownPebbleDevice>()
                    .associateBy { it.identifier.asString.uppercase() }
                var listChanged = false
                synchronized(exported) {
                    (exported.keys - known.keys).toList().forEach { address ->
                        exported.remove(address)?.let { watch ->
                            watch.devConnectionObserver.close()
                            runCatching { connection?.unExportObject(watch.path) }
                            listChanged = true
                        }
                    }
                    known.forEach { (address, device) ->
                        val existing = exported[address]
                        // CommonConnectedDevice includes recovery-mode watches, which the UI
                        // must see as connected (recovery/firmware UI lives there).
                        val isConnected = device is CommonConnectedDevice
                        val state = connectionStateOf(device)
                        val error = device.connectionFailureInfo?.reason?.name ?: ""
                        if (existing == null) {
                            val path = "$PATH_PREFIX${address.replace(":", "_")}"
                            val obj = RockpoolPebbleObject(
                                address = address,
                                path = path,
                                libPebble = libPebble,
                                settings = settings,
                                notificationFilterMutations = notificationFilterMutations,
                                accountSettings = accountSettings,
                                profileSettings = profileSettings,
                                timelineWindow = timelineWindow,
                                healthCoordinator = healthSettings,
                                healthData = healthData,
                                weatherCoordinator = weatherCoordinator,
                                refreshWeather = weatherAutoRefresh::trigger,
                                notificationAppearance = notificationAppearance,
                                scope = scope,
                                emit = ::emitSignal,
                                broadcast = ::broadcastSignal,
                                configFitsStorage = configFitsStorage,
                                sendTextConfiguration = sendTextConfiguration,
                                battery = battery,
                                privacyQuietTime = privacyQuietTime,
                                iconColors = iconColors,
                                quietTimeSchedules = quietTimeSchedules,
                                reviewInstall = ::reviewInstall,
                                appStore = appStore,
                                selectedLocker = selectedLocker,
                                coreAccountRevision = { coreCredentials.changes.value },
                            )
                            runCatching { connection?.exportObject(path, obj) }
                                .onFailure { logger.e("export $path failed", it) }
                            val devConnectionObserver = DevConnectionStateObserver(scope) {
                                active -> emitSignal(
                                    RockpoolPebble.DevConnectionChanged(path, active)
                                )
                            }
                            exported[address] = ExportedWatch(
                                path,
                                obj,
                                devConnectionObserver,
                                isConnected,
                                state,
                                error,
                                languageStatus = rockpoolLanguageStatus(device),
                            )
                            listChanged = true
                            if (isConnected) emitSignal(RockpoolPebble.Connected(path))
                            if (state != RockpoolConnectionState.DISCONNECTED) {
                                emitSignal(RockpoolPebble.ConnectionStateChanged(path, state))
                            }
                        } else {
                            if (existing.connected != isConnected) {
                                existing.connected = isConnected
                                emitSignal(
                                    if (isConnected) RockpoolPebble.Connected(existing.path)
                                    else RockpoolPebble.Disconnected(existing.path)
                                )
                            }
                            // Emit the finer-grained state too (connecting/negotiating/failed),
                            // which the connected/disconnected pair can't express — this is what
                            // lets PairWatchPage show progress and stop spinning on a failed pair.
                            if (shouldEmitConnectionStateChanged(
                                existing.connectionState,
                                existing.connectionError,
                                state,
                                error,
                            )) {
                                existing.connectionState = state
                                existing.connectionError = error
                                emitSignal(RockpoolPebble.ConnectionStateChanged(existing.path, state))
                            }
                        }
                        exported[address]?.let { watch ->
                            val common = device as? CommonConnectedDevice
                            watch.devConnectionObserver.update(
                                source = common,
                                state = common?.devConnectionActive,
                            )
                            val upgrading = (common?.firmwareUpdateState
                                is FirmwareUpdater.FirmwareUpdateStatus.Active)
                            val firmwareError = firmwareErrorForWatch(common)
                            if (watch.upgradingFirmware != upgrading || watch.firmwareUpdateError != firmwareError) {
                                watch.upgradingFirmware = upgrading
                                watch.firmwareUpdateError = firmwareError
                                emitSignal(RockpoolPebble.UpgradingFirmwareChanged(watch.path))
                            }
                            val firmwareStatus = rockpoolFirmwareStatus(device, coreCredentials.changes.value)
                            if (firmwareStatus.shouldSignalAfter(watch.firmwareStatus)) {
                                watch.firmwareStatus = firmwareStatus
                                emitSignal(
                                    RockpoolPebble.FirmwareUpgradeAvailableChanged(watch.path)
                                )
                            }
                            val languageStatus = rockpoolLanguageStatus(device)
                            if (languageStatus.shouldSignalAfter(watch.languageStatus)) {
                                emitSignal(RockpoolPebble.LanguageVersionChanged(watch.path))
                            }
                            watch.languageStatus = languageStatus
                        }
                    }
                }
                if (listChanged) emitSignal(RockpoolManager.PebblesChanged(MANAGER_PATH))
            }
        }
    }

    private fun updateScanResults(devices: List<io.rebble.libpebblecommon.connection.PebbleDevice>) {
        // Watches we already know (paired via the UI or currently connected) or that BlueZ still
        // has bonded shouldn't reappear as "new" watches to pair. Dual-mode watches like
        // obelix/getafix misreport BR/EDR and linger as bonded BlueZ objects, so without this they
        // show up on every scan despite being set up already; the bonded set covers those and any
        // other already-paired watch.
        val hidden = devices.filterIsInstance<KnownPebbleDevice>()
            .mapTo(HashSet()) { it.identifier.asString.uppercase() }
            .apply { addAll(bondedAddresses) }
        val accumulating = mixedScanSession.isActive()
        val results = synchronized(scanCandidatesLock) {
            val discoveries = if (accumulating) {
                devices.filterIsInstance<DiscoveredPebbleDevice>().map(::scanCandidateOf)
            } else {
                emptyList()
            }
            val updated = RockpoolScanCandidatePolicy.merge(scanCandidates, hidden, discoveries)
            scanCandidates.clear()
            scanCandidates.putAll(updated)
            scanCandidates.values.map { candidate ->
                val device = candidate.device
                scanResultVariant(
                    name = device.displayName(),
                    address = device.identifier.asString,
                    rssi = (device as? BleDiscoveredPebbleDevice)?.rssi ?: 0,
                    transport = candidate.transport.dbusName,
                )
            }
        }
        publishScanResults(results)
    }

    private suspend fun connectCandidate(address: String) {
        val key = address.uppercase()
        val remembered = synchronized(scanCandidatesLock) { scanCandidates[key] }
        val transport = remembered?.transport
        val device = try {
            var current = currentDiscoveredCandidate(key, transport)
            if (current == null && remembered != null) {
                if (transport == RockpoolScanTransport.CLASSIC && !classicAvailable) {
                    logger.w { "ConnectWatch: Classic transport is unavailable for $address" }
                    return
                }
                if (transport == RockpoolScanTransport.CLASSIC) {
                    libPebble.startClassicScan()
                } else {
                    libPebble.startBleScan()
                }
                current = withTimeoutOrNull(CANDIDATE_REDISCOVERY_TIMEOUT) {
                    libPebble.watches.mapNotNull { watches ->
                        watches.filterIsInstance<DiscoveredPebbleDevice>()
                            .map(::scanCandidateOf)
                            .firstOrNull { RockpoolScanCandidatePolicy.matches(it, key, transport) }
                            ?.device
                    }.first()
                }
            }
            current
        } finally {
            libPebble.stopBleScan()
            libPebble.stopClassicScan()
        }
        if (device == null) {
            logger.w { "ConnectWatch: $address is no longer visible" }
            return
        }
        logger.i { "ConnectWatch: connecting to ${device.displayName()} ($address)" }
        device.connect()
    }

    private fun currentDiscoveredCandidate(
        normalizedAddress: String,
        transport: RockpoolScanTransport?,
    ): DiscoveredPebbleDevice? = libPebble.currentWatches
        .filterIsInstance<DiscoveredPebbleDevice>()
        .map(::scanCandidateOf)
        .firstOrNull { RockpoolScanCandidatePolicy.matches(it, normalizedAddress, transport) }
        ?.device

    private fun scanCandidateOf(device: DiscoveredPebbleDevice) = RockpoolScanCandidate(
        normalizedAddress = device.identifier.asString.uppercase(),
        device = device,
        transport = transportOf(device),
    )

    private fun transportOf(device: PebbleDevice): RockpoolScanTransport =
        if (device.identifier is PebbleBtClassicIdentifier) {
            RockpoolScanTransport.CLASSIC
        } else {
            RockpoolScanTransport.BLE
        }

    private fun setScanning(value: Boolean) {
        if (scanning == value) return
        scanning = value
        emitSignal(RockpoolManager.ScanningChanged(MANAGER_PATH, value))
    }

    private fun publishScanResults(results: List<Variant<*>>) {
        if (scanResults == results) return
        scanResults = results
        emitSignal(RockpoolManager.ScanResultsChanged(MANAGER_PATH))
    }

    private fun watchLocker() {
        val appUpdates = RockpoolAppUpdateNotification(settings, appStore)
        scope.launch(Dispatchers.IO) {
            val targets = combine(
                libPebble.getLocker(AppType.Watchapp, null, Int.MAX_VALUE),
                libPebble.getLocker(AppType.Watchface, null, Int.MAX_VALUE),
                libPebble.watches.map { watches ->
                    watches.filterIsInstance<KnownPebbleDevice>().map {
                        it.identifier.asString to it.watchType.watchType
                    }
                }.distinctUntilChanged(),
            ) { apps, faces, watches -> rockpoolAppUpdateTargets(apps + faces, watches) }
                .distinctUntilChanged()
            val ticks = flow {
                while (true) {
                    emit(Unit)
                    delay(15 * 60 * 1000L)
                }
            }
            combine(targets, ticks, appStore.selection) { current, _, selection -> current to selection }
                .collectLatest { (current, selection) ->
                    appUpdates.update(current, selection) { target ->
                        // Network requests can overlap app removal, an upgrade or forgetting a watch.
                        val app = libPebble.getLockerApp(target.uuid).first()
                        val watches = libPebble.currentWatches.filterIsInstance<KnownPebbleDevice>().map {
                            it.identifier.asString to it.watchType.watchType
                        }
                        app != null && target in rockpoolAppUpdateTargets(listOf(app), watches)
                    }
                }
        }
        val storeAssociations = RockpoolStoreAssociations(libPebble, changed = {
            broadcastSignal { path -> RockpoolPebble.InstalledAppsChanged(path) }
        })
        scope.launch {
            libPebble.getAllLockerUuids().distinctUntilChanged().collect {
                storeAssociations.refresh(it)
            }
        }
        scope.launch {
            libPebble.getAllLockerUuids().distinctUntilChanged().drop(1).collect {
                synchronized(exported) { exported.values.map { it.path } }
                    .forEach { emitSignal(RockpoolPebble.InstalledAppsChanged(it)) }
            }
        }
    }

    private fun watchNotificationApps() {
        scope.launch {
            libPebble.notificationApps().collect { apps ->
                latestNotificationApps = apps
                notificationSourcePublisher.invalidate()
            }
        }
    }

    private fun profileSettingsChanged(change: ProfileSettingsChange) {
        val path = synchronized(exported) { exported[change.address]?.path } ?: return
        if ("connected" in change.kinds) {
            emitSignal(RockpoolPebble.ProfileWhenConnectedChanged(path))
        }
        if ("disconnected" in change.kinds) {
            emitSignal(RockpoolPebble.ProfileWhenDisconnectedChanged(path))
        }
    }

    private fun healthSettingsChanged(change: HealthSettingsUpdate) {
        if (rockpoolHealthParams(change.previous) != rockpoolHealthParams(change.current)) {
            broadcastSignal { targetPath -> RockpoolPebble.HealthParamsChanged(targetPath) }
        }
        if (change.previous.imperialUnits != change.current.imperialUnits) {
            weatherCoordinator.setImperialUnits(change.current.imperialUnits)
            weatherAutoRefresh.trigger()
            broadcastSignal { targetPath -> RockpoolPebble.ImperialUnitsChanged(targetPath) }
        }
    }

    private fun watchHealthData() {
        scope.launch {
            libPebble.healthDataUpdated.collect {
                broadcastSignal { targetPath -> RockpoolPebble.HealthDataChanged(targetPath) }
            }
        }
    }

    private fun libPebbleConfigChanged(change: LibPebbleConfigUpdate) {
        if (change.previous.watchConfig.enableWatchSettingsSync != change.current.watchConfig.enableWatchSettingsSync) {
            broadcastSignal { path -> RockpoolPebble.QuietTimeSettingsChanged(path) }
        }
        if (change.previous.watchConfig.calendarPins != change.current.watchConfig.calendarPins) {
            broadcastSignal { targetPath ->
                RockpoolPebble.CalendarSyncEnabledChanged(targetPath)
            }
        }
    }

    private fun broadcastSignal(signalForPath: (String) -> DBusSignal) {
        synchronized(exported) { exported.values.map { it.path } }
            .forEach { emitSignal(signalForPath(it)) }
    }

    private fun emitSignal(signal: DBusSignal) {
        val conn = connection ?: return
        runCatching { conn.sendMessage(signal) }
            .onFailure {
                logger.w { "signal emit failed: ${it.message}" }
                markConnectionLost(conn)
            }
    }

    companion object {
        private const val BUS_NAME = "org.rockpool"
        private const val MANAGER_PATH = "/org/rockpool/Manager"
        private const val PATH_PREFIX = "/org/rockpool/"
        private const val VERSION = "2.0.0-libpebble3d"
        private val CANDIDATE_REDISCOVERY_TIMEOUT = 15.seconds
        private val BUS_HEALTH_INTERVAL = 10.seconds

        private fun scanResultVariant(
            name: String,
            address: String,
            rssi: Int,
            transport: String,
        ): Variant<*> =
            Variant(
                mapOf(
                    "name" to Variant(name),
                    "address" to Variant(address),
                    "rssi" to Variant(rssi),
                    "transport" to Variant(transport),
                ),
                "a{sv}",
            )
    }
}

internal fun shouldEmitConnectionStateChanged(
    previousState: Int,
    previousError: String,
    state: Int,
    error: String,
): Boolean = previousState != state || previousError != error
