/* SPDX-License-Identifier: Apache-2.0 */
package io.rebble.libpebblecommon.rockpool

import co.touchlab.kermit.Logger
import io.rebble.libpebblecommon.connection.endpointmanager.audio.SpeexAudioFrameDecoder
import io.rebble.libpebblecommon.ui.RockpoolBatteryNotifications
import io.rebble.libpebblecommon.voice.PEBBLE_FW_TRANSCRIPTION_TIMEOUT
import io.rebble.libpebblecommon.voice.TranscriptionProvider
import io.rebble.libpebblecommon.voice.TranscriptionResult
import io.rebble.libpebblecommon.voice.TranscriptionWord
import io.rebble.libpebblecommon.voice.VoiceEncoderInfo
import java.io.RandomAccessFile
import java.nio.file.Files
import java.nio.file.Path
import java.nio.file.attribute.PosixFilePermissions
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.selects.select
import kotlinx.coroutines.launch
import kotlinx.coroutines.runInterruptible
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlin.time.Duration.Companion.seconds
import org.freedesktop.dbus.annotations.DBusInterfaceName
import org.freedesktop.dbus.connections.impl.DBusConnection
import org.freedesktop.dbus.connections.impl.DBusConnectionBuilder
import org.freedesktop.dbus.interfaces.DBus
import org.freedesktop.dbus.interfaces.DBusInterface
import org.freedesktop.dbus.interfaces.Properties
import org.freedesktop.dbus.messages.DBusSignal
import org.freedesktop.dbus.types.UInt32
import org.freedesktop.dbus.types.Variant

private const val SPEECH_SERVICE = "org.mkiol.Speech"

@DBusInterfaceName(SPEECH_SERVICE)
internal interface SpeechNote : DBusInterface {
    fun SttTranscribeFile(file: String, language: String, outputLanguage: String, options: Map<String, Variant<*>>): Int
    fun KeepAliveTask(task: Int): Int
    fun Cancel(task: Int): Int

    class SttTextDecoded(path: String, val text: String, val language: String, val task: Int) :
        DBusSignal(path, text, language, task)
    class SttFileTranscribeFinished(path: String, val task: Int) : DBusSignal(path, task)
}

/** Optional, strictly local dictation. Speech Note owns the models and language selection. */
internal class SpeechNoteTranscriptionProvider(
    private val enabled: StateFlow<Boolean> = MutableStateFlow(true),
    private val connect: () -> DBusConnection = ::connectSpeechNote,
) : TranscriptionProvider {
    private val logger = Logger.withTag("SpeechNoteTranscription")
    private val session = Mutex()

    override suspend fun canServeSession(): Boolean = withContext(Dispatchers.IO) {
        if (!enabled.value || session.isLocked) return@withContext false
        try {
            connect().use { connection ->
                val status = speechNoteStatus(connection)
                if (status == SpeechNoteStatus.Missing || status == SpeechNoteStatus.NoModel) {
                    promptSetup(connection, status)
                }
                status == SpeechNoteStatus.Ready
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logger.w { "Speech Note unavailable: ${e.message}" }
            false
        }
    }

    override suspend fun transcribe(
        encoderInfo: VoiceEncoderInfo,
        audioFrames: Flow<UByteArray>,
        isNotificationReply: Boolean,
    ): TranscriptionResult = coroutineScope {
        if (!enabled.value) return@coroutineScope TranscriptionResult.Error("Dictation is disabled")
        val recognition = async { transcribeEnabled(encoderInfo, audioFrames) }
        val disabled = async { enabled.first { !it } }
        try {
            select<TranscriptionResult> {
                disabled.onAwait { TranscriptionResult.Error("Dictation is disabled") }
                recognition.onAwait { it }
            }
        } finally {
            withContext(NonCancellable) {
                recognition.cancelAndJoin()
                disabled.cancelAndJoin()
            }
        }
    }

    private suspend fun transcribeEnabled(
        encoderInfo: VoiceEncoderInfo,
        audioFrames: Flow<UByteArray>,
    ): TranscriptionResult = withContext(Dispatchers.IO) {
        if (!session.tryLock()) return@withContext TranscriptionResult.Error("Speech Note is in use")
        var audio: Path? = null
        try {
            val decoder = SpeexAudioFrameDecoder().open(encoderInfo)
                ?: return@withContext TranscriptionResult.Error("Unsupported watch audio format")
            try {
                audio = Files.createTempFile("rockpool-dictation-", ".wav",
                    PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
                RandomAccessFile(audio.toFile(), "rw").use { file ->
                    file.write(ByteArray(44))
                    audioFrames.collect { frame ->
                        val pcm = decoder.decode(frame)
                            ?: throw IllegalArgumentException("Invalid watch audio frame")
                        file.write(pcm)
                    }
                    if (file.length() == 44L) return@withContext TranscriptionResult.Success(emptyList())
                    writeSpeechWaveHeader(file, encoderInfo.sampleRate.toInt())
                }
            } finally {
                decoder.close()
            }
            // Firmware waits for the result after recording ends, not while the user is speaking.
            withTimeout(PEBBLE_FW_TRANSCRIPTION_TIMEOUT - 1.seconds) {
                transcribeFile(audio.toString())
            }
        } catch (_: TimeoutCancellationException) {
            currentCoroutineContext().ensureActive()
            TranscriptionResult.Error("Speech Note transcription timed out")
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            logger.w { "Local transcription failed: ${e.message}" }
            TranscriptionResult.Error("Speech Note transcription failed")
        } finally {
            try {
                audio?.let { Files.deleteIfExists(it) }
            } finally {
                session.unlock()
            }
        }
    }

    private suspend fun transcribeFile(file: String): TranscriptionResult = coroutineScope {
        connect().use { connection ->
            if (speechNoteStatus(connection) != SpeechNoteStatus.Ready) {
                return@use TranscriptionResult.Error("Speech Note is not ready")
            }
            val bus = connection.getRemoteObject("org.freedesktop.DBus", "/org/freedesktop/DBus", DBus::class.java)
            val owner = bus.GetNameOwner(SPEECH_SERVICE)
            val service = connection.getRemoteObject(owner, "/", SpeechNote::class.java, false)
            val properties = connection.getRemoteObject(owner, "/", Properties::class.java, false)
            val events = Channel<SpeechEvent>(Channel.UNLIMITED)
            connection.addSigHandler(SpeechNote.SttTextDecoded::class.java, owner, service) { signal ->
                events.trySend(SpeechEvent.Text(signal.task, signal.text))
            }
            connection.addSigHandler(SpeechNote.SttFileTranscribeFinished::class.java, owner, service) { signal ->
                events.trySend(SpeechEvent.Finished(signal.task))
            }
            connection.addSigHandler(DBus.NameOwnerChanged::class.java) { signal ->
                if (signal.source == "org.freedesktop.DBus" && signal.name == SPEECH_SERVICE && signal.oldOwner == owner) {
                    events.close(IllegalStateException("Speech Note stopped"))
                }
            }
            var task = -1
            var completed = false
            try {
                // The API is shared with Speech Note and other clients; never knowingly replace their task.
                if (properties.Get<Int>(SPEECH_SERVICE, "CurrentTask") >= 0) {
                    return@use TranscriptionResult.Error("Speech Note is in use")
                }
                // Subscribe before submission: even a very short recording may finish before the reply.
                task = runInterruptible {
                    service.SttTranscribeFile(file, "", "", emptyMap())
                }
                check(task >= 0) { "Speech Note refused transcription" }
                val keepalive = launch {
                    // Speech Note's API requires a heartbeat before its ten-second task lease expires.
                    while (true) {
                        delay(3.seconds)
                        check(runInterruptible { service.KeepAliveTask(task) } > 0) { "Speech Note task ended" }
                    }
                }
                try {
                    val segments = mutableListOf<String>()
                    while (true) {
                        when (val event = events.receive()) {
                            is SpeechEvent.Text -> if (event.task == task) segments.add(event.text)
                            is SpeechEvent.Finished -> if (event.task == task) {
                                completed = true
                                break
                            }
                        }
                    }
                    val words = segments.joinToString(" ").trim().split(Regex("\\s+"))
                        .filter { it.isNotEmpty() }.map { TranscriptionWord(it, 0.9f) }
                    TranscriptionResult.Success(words)
                } finally {
                    withContext(NonCancellable) { keepalive.cancelAndJoin() }
                }
            } finally {
                if (task >= 0 && !completed) withContext(NonCancellable + Dispatchers.IO) {
                    // A unique owner and task ID prevent cancellation of a replacement service/task.
                    runCatching { service.Cancel(task) }
                }
                events.close()
            }
        }
    }

    private fun promptSetup(connection: DBusConnection, status: SpeechNoteStatus) {
        val notifications = connection.getRemoteObject(
            "org.freedesktop.Notifications", "/org/freedesktop/Notifications", RockpoolBatteryNotifications::class.java,
        )
        notifications.Notify(
            "Rockpool", UInt32(0), "rockpool", "Set up watch dictation",
            if (status == SpeechNoteStatus.Missing) "Install Speech Note to use offline dictation. Open Rockpool Settings → Dictation."
            else "Open Speech Note and download a speech recognition model to use offline dictation.",
            emptyList(), mapOf("desktop-entry" to Variant("rockpool")), -1,
        )
    }
}

private sealed interface SpeechEvent {
    data class Text(val task: Int, val text: String) : SpeechEvent
    data class Finished(val task: Int) : SpeechEvent
}

private enum class SpeechNoteStatus { Missing, NoModel, Busy, Ready }

private fun connectSpeechNote(): DBusConnection = DBusConnectionBuilder.forSessionBus()
    .withShared(false)
    .receivingThreadConfig().withSignalThreadCount(1).connectionConfig()
    .transportConfig().withTimeout(3000).back()
    .build()

private fun speechNoteStatus(connection: DBusConnection): SpeechNoteStatus {
    val bus = connection.getRemoteObject("org.freedesktop.DBus", "/org/freedesktop/DBus", DBus::class.java)
    if (!bus.NameHasOwner(SPEECH_SERVICE) && SPEECH_SERVICE !in bus.ListActivatableNames()) {
        return SpeechNoteStatus.Missing
    }
    val properties = connection.getRemoteObject(SPEECH_SERVICE, "/", Properties::class.java, true)
    // GetAll crashes Speech Note 4.9.0 when no model is configured. Read only the required properties.
    val models = properties.Get<Map<String, Variant<*>>>(SPEECH_SERVICE, "SttModels")
    if (models.isEmpty()) return SpeechNoteStatus.NoModel
    return if (properties.Get<Int>(SPEECH_SERVICE, "State") == 3 &&
        properties.Get<Int>(SPEECH_SERVICE, "CurrentTask") < 0) SpeechNoteStatus.Ready else SpeechNoteStatus.Busy
}

internal fun writeSpeechWaveHeader(file: RandomAccessFile, sampleRate: Int) {
    val length = file.length() - 44
    require(length in 0..(UInt.MAX_VALUE.toLong() - 36) && length % 2 == 0L)
    require(sampleRate in 1..192000)
    fun int(value: Int) = file.writeInt(Integer.reverseBytes(value))
    fun short(value: Int) = file.writeShort(java.lang.Short.reverseBytes(value.toShort()).toInt())
    file.seek(0)
    file.writeBytes("RIFF"); int((length + 36).toInt()); file.writeBytes("WAVEfmt ")
    int(16); short(1); short(1); int(sampleRate); int(sampleRate * 2); short(2); short(16)
    file.writeBytes("data"); int(length.toInt())
}
