package com.niyatway.biblecompanion

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.media.audiofx.AcousticEchoCanceler
import android.media.AudioFocusRequest
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong

internal interface PlaybackTrack {
    val playState: Int
    val playbackHeadPosition: Int
    val underrunCount: Int
    val bufferCapacityInFrames: Int
    val bufferSizeInFrames: Int
    val startThresholdInFrames: Int
    val routedDeviceType: Int?
    fun play()
    fun pause()
    fun flush()
    fun stop()
    fun release()
    fun write(pcm: ByteArray, offset: Int, sizeInBytes: Int): Int
    fun setStartThresholdInFrames(frames: Int): Int
    fun setBufferSizeInFrames(frames: Int): Int
}

internal interface LiveAudioHost {
    fun setMethodCallHandler(handler: MethodChannel.MethodCallHandler?)
    fun invokeDart(method: String, arguments: Any?)
    fun postMain(runnable: Runnable)
    fun postMainDelayed(runnable: Runnable, delayMs: Long)
    fun removeMainCallbacks(runnable: Runnable)
    fun elapsedRealtimeMs(): Long
    fun minBufferBytes(sampleRate: Int): Int
    fun createTrack(sampleRate: Int, bufferBytes: Int): PlaybackTrack
    fun isStartThresholdSupported(): Boolean
    fun acousticEchoCancelerAvailable(): Boolean
}

private class AndroidPlaybackTrack(private val track: AudioTrack) : PlaybackTrack {
    override val playState: Int
        get() = track.playState

    override val playbackHeadPosition: Int
        get() = track.playbackHeadPosition

    @Suppress("DEPRECATION")
    override val underrunCount: Int
        get() = track.underrunCount

    override val bufferCapacityInFrames: Int
        get() = track.bufferCapacityInFrames

    override val bufferSizeInFrames: Int
        get() = track.bufferSizeInFrames

    override val startThresholdInFrames: Int
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            track.startThresholdInFrames
        } else {
            track.bufferSizeInFrames
        }

    @Suppress("DEPRECATION")
    override val routedDeviceType: Int?
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            track.routedDevice?.type
        } else {
            null
        }

    override fun play() = track.play()

    override fun pause() = track.pause()

    override fun flush() = track.flush()

    override fun stop() = track.stop()

    override fun release() = track.release()

    override fun write(pcm: ByteArray, offset: Int, sizeInBytes: Int): Int =
        track.write(pcm, offset, sizeInBytes, AudioTrack.WRITE_NON_BLOCKING)

    override fun setStartThresholdInFrames(frames: Int): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            track.setStartThresholdInFrames(frames)
        } else {
            track.bufferSizeInFrames
        }

    override fun setBufferSizeInFrames(frames: Int): Int =
        track.setBufferSizeInFrames(frames)
}

private class AndroidLiveAudioHost(
    messenger: BinaryMessenger,
) : LiveAudioHost {
    private val channel = MethodChannel(messenger, LiveAudioPlugin.CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun setMethodCallHandler(handler: MethodChannel.MethodCallHandler?) {
        channel.setMethodCallHandler(handler)
    }

    override fun invokeDart(method: String, arguments: Any?) {
        channel.invokeMethod(method, arguments)
    }

    override fun postMain(runnable: Runnable) {
        mainHandler.post(runnable)
    }

    override fun postMainDelayed(runnable: Runnable, delayMs: Long) {
        mainHandler.postDelayed(runnable, delayMs)
    }

    override fun removeMainCallbacks(runnable: Runnable) {
        mainHandler.removeCallbacks(runnable)
    }

    override fun elapsedRealtimeMs(): Long = SystemClock.elapsedRealtime()

    override fun minBufferBytes(sampleRate: Int): Int =
        AudioTrack.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )

    override fun createTrack(sampleRate: Int, bufferBytes: Int): PlaybackTrack {
        val audioTrack = AudioTrack.Builder()
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                    .build(),
            )
            .setAudioFormat(
                AudioFormat.Builder()
                    .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                    .setSampleRate(sampleRate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                    .build(),
            )
            .setTransferMode(AudioTrack.MODE_STREAM)
            .setBufferSizeInBytes(bufferBytes)
            .build()
        return AndroidPlaybackTrack(audioTrack)
    }

    override fun isStartThresholdSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.S

    override fun acousticEchoCancelerAvailable(): Boolean =
        try {
            AcousticEchoCanceler.isAvailable()
        } catch (_: Throwable) {
            false
        }
}

/**
 * Raw-PCM playback for the Live Call prototype.
 *
 * Gemini Live returns 24 kHz, 16-bit, mono PCM in small chunks. The Flutter
 * side needs two things a normal audio player cannot do: start playing a chunk
 * the moment it arrives, and throw away everything already queued when the
 * model is interrupted. `AudioTrack` in streaming mode does both, so this
 * channel exists instead of a new streaming-audio dependency.
 *
 * All writes run on one worker thread, so audio chunks stay in order. A
 * generation counter invalidates work queued before a flush without ever
 * blocking the platform thread, and a byte backlog cap keeps playback close to
 * real time if the writer ever falls behind.
 *
 * Device-level failures (an unsupported format, a released track) are reported
 * to Dart as `playbackFailed` instead of crashing the process or leaving a
 * silent call. Nothing here logs audio data.
 */
class LiveAudioPlugin internal constructor(
    private val host: LiveAudioHost,
    private val context: Context?,
    private val worker: ExecutorService = Executors.newSingleThreadExecutor(),
) :
    MethodChannel.MethodCallHandler,
    FlutterEngine.EngineLifecycleListener {
    @Volatile private var track: PlaybackTrack? = null
    @Volatile private var generation = 0
    private var sampleRate = DEFAULT_SAMPLE_RATE
    private var maxQueuedBytes = DEFAULT_SAMPLE_RATE * 4
    private var minBufferFrames = DEFAULT_SAMPLE_RATE / 25
    @Volatile private var reducedBufferForDrain = false
    @Volatile private var failed = false
    @Volatile private var released = false

    // Written from the platform thread and the worker thread: atomic so the
    // backlog estimate can never drift upward and start dropping good audio.
    private val queuedBytes = AtomicInteger(0)

    // Counters for the call-end diagnostic. A dropped chunk is audible as a gap
    // in the middle of a reply, so it must never be silent.
    private val droppedChunks = AtomicInteger(0)

    // Audible playback tracking, sampled from the hardware head position:
    // "queued" and "heard" are different, and only the latter may trigger a cue.
    private val playedFrames = AtomicInteger(0)
    private val writtenFrames = AtomicLong(0)
    private val playbackHeadBase = AtomicInteger(0)
    private val playbackEpochGeneration = AtomicInteger(-1)
    @Volatile private var pendingDrainTurnId: Int? = null
    @Volatile private var pendingDrainTarget = 0L
    private val stalls = AtomicInteger(0)
    // Barge-in flush latency: request (platform thread) to flush completion
    // (worker). Content-free timing for the call-end diagnostic.
    private val lastFlushMs = AtomicInteger(0)
    @Volatile private var clearRequestedAt = 0L
    @Volatile private var lastHeadForStall = 0
    @Volatile private var lastAdvanceAt = 0L
    @Volatile private var focusPaused = false
    private var focusRequest: Any? = null
    private val focusListener = AudioManager.OnAudioFocusChangeListener { change ->
        // Never fight the platform and never drop queued audio: a transient loss
        // (a notification, a call banner) pauses playback and the same turn
        // resumes from where it stopped instead of losing its last sentence.
        when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> {
                focusPaused = false
                try {
                    track?.play()
                } catch (_: Throwable) {
                    // Released meanwhile.
                }
                lastAdvanceAt = host.elapsedRealtimeMs()
            }

            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT,
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                focusPaused = true
                try {
                    if (track?.playState == AudioTrack.PLAYSTATE_PLAYING) track?.pause()
                } catch (_: Throwable) {
                    // Released meanwhile.
                }
            }

            else -> {
                focusPaused = true
            }
        }
    }
    // Routing for the call. The plugin is the only owner of the communication
    // route: `record` is configured not to touch the speakerphone, SCO, focus
    // or mode, because two owners fighting over it left Bluetooth calls silent.
    @Volatile private var routePreference = ROUTE_AUTO
    @Volatile private var inCall = false
    private var deviceCallback: AudioDeviceCallback? = null
    private var communicationListener: Any? = null
    private var scoStarted = false
    private var lastReportedRoute: String? = null
    private var lastReportedState: String? = null
    private var recordingCallback: Any? = null
    // A Bluetooth headset that connects mid-call shows up as an output (A2DP or
    // LE) a moment before its voice link (HFP/SCO or LE Audio) is offered as a
    // communication device; on the Pixel that gap can be several seconds, and
    // no second device callback is guaranteed. One settle delay was not
    // enough: the call stayed on the speaker until the headset reconnected.
    // So the route is re-checked on a short backoff until the voice link is
    // there and confirmed, or the attempts run out.
    private var rerouteAttempt = 0
    private val rerouteTask = Runnable { submit { if (inCall && !released) applyRoute() } }

    @Volatile private var lastHeadPosition = 0
    @Volatile private var lastProgressTurnId: Int? = null
    @Volatile private var lastProgressMs = -1
    // Playback start is tracked per reply (see ReplyStartTracker): Dart
    // announces each reply's boundary with `beginReply`, ordered with the
    // feeds on the worker, and gets one `speechAudible` with that reply's id.
    private val replyStart = ReplyStartTracker()
    private val playbackPoller = object : Runnable {
        override fun run() {
            if (released) return
            pollPlayback()
            host.postMainDelayed(this, PLAYBACK_POLL_MS)
        }
    }

    init {
        host.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (released) {
            // The engine is gone; there is nothing left to play.
            result.success(null)
            return
        }
        when (call.method) {
            "start" -> {
                start(call.argument<Int>("sampleRate") ?: DEFAULT_SAMPLE_RATE)
                result.success(null)
            }

            "feed" -> {
                feed(call.arguments as? ByteArray)
                result.success(null)
            }

            // Barge-in: drop what is queued and keep the track for the next turn.
            "clear" -> {
                clear()
                result.success(null)
            }

            // A new reply begins with the next fed chunk. Not a flush: audio
            // still queued from the previous reply keeps playing.
            "beginReply" -> {
                beginReply(call.argument<Int>("turnId"))
                result.success(null)
            }

            "waitForPlaybackDrain" -> {
                waitForPlaybackDrain(call.argument<Int>("turnId"))
                result.success(null)
            }

            // Recovery for a silent route, or the user's choice: `speaker` forces
            // the loudspeaker, `auto` follows an attached headset again.
            "setRoutePreference" -> {
                setRoutePreference(call.argument<String>("preference"))
                result.success(null)
            }

            "release" -> {
                release()
                result.success(null)
            }

            "echoCancellationAvailable" -> result.success(host.acousticEchoCancelerAvailable())

            // Content-free diagnostic: which route is playing decides whether a
            // missing echo canceller matters. Never audio, never identifiers.
            "outputRoute" -> result.success(outputRoute())

            // Content-free counters for a reply that sounded broken: a starved
            // track ([underruns]) or a backlog that hit its cap and dropped
            // chunks ([droppedChunks]) are different faults.
            "playbackHealth" -> result.success(playbackHealth())

            else -> result.notImplemented()
        }
    }

    internal fun start(rate: Int = DEFAULT_SAMPLE_RATE) {
        if (released) return
        sampleRate = rate
        routePreference = ROUTE_AUTO
        lastReportedRoute = null
        lastReportedState = null
        rerouteAttempt = 0
        // A cap only exists so a stalled writer cannot drift audio
        // seconds behind; it must be comfortably longer than the bursts
        // the model sends, or the tail of a reply is dropped.
        maxQueuedBytes = sampleRate * BYTES_PER_SAMPLE * MAX_BACKLOG_SECONDS
        val current = ++generation
        queuedBytes.set(0)
        writtenFrames.set(0)
        pendingDrainTurnId = null
        pendingDrainTarget = 0L
        playbackEpochGeneration.set(-1)
        droppedChunks.set(0)
        reducedBufferForDrain = false
        failed = false
        submit {
            releaseTrack()
            if (current != generation || released) return@submit
            enterCallAudio()
            host.removeMainCallbacks(playbackPoller)
            host.postMainDelayed(playbackPoller, PLAYBACK_POLL_MS)
            val created = try {
                createTrack(sampleRate)
            } catch (_: Throwable) {
                null
            }
            if (created == null) {
                failPlayback()
                return@submit
            }
            try {
                // No per-track preferred device: a voice-communication
                // track follows the communication device set above, and
                // pointing it at an A2DP sink played nothing at all.
                created.play()
            } catch (_: Throwable) {
                created.release()
                failPlayback()
                return@submit
            }
            if (current == generation && !released) {
                track = created
                val head = created.playbackHeadPosition
                playedFrames.set(0)
                lastHeadPosition = head
                lastHeadForStall = head
                lastAdvanceAt = host.elapsedRealtimeMs()
                lastProgressTurnId = null
                lastProgressMs = -1
                replyStart.reset()
                playbackHeadBase.set(head)
                playbackEpochGeneration.set(current)
            } else {
                created.release()
            }
        }
    }

    internal fun feed(pcm: ByteArray?) {
        if (released || pcm == null || pcm.isEmpty()) return
        // Drop instead of queuing without bound: a stalled writer would
        // otherwise make audio drift further and further behind.
        if (queuedBytes.get() + pcm.size > maxQueuedBytes) {
            droppedChunks.incrementAndGet()
            return
        }
        queuedBytes.addAndGet(pcm.size)
        val current = generation
        submit {
            try {
                val active = track
                if (active != null && current == generation && !released) {
                    if (reducedBufferForDrain) {
                        restoreBufferCapacity(active)
                    }
                    if (!focusPaused && active.playState != AudioTrack.PLAYSTATE_PLAYING) {
                        active.play()
                    }
                    writeAll(active, pcm, current)
                }
            } catch (_: Throwable) {
                failPlayback()
            } finally {
                // A flush or release resets the backlog estimate to zero while
                // this write is still unwinding; never let the accounting go
                // negative or the backlog cap would stop working.
                queuedBytes.updateAndGet { queued ->
                    (queued - pcm.size).coerceAtLeast(0)
                }
            }
        }
    }

    internal fun clear() {
        if (released) return
        clearRequestedAt = host.elapsedRealtimeMs()
        val currentGen = ++generation
        queuedBytes.set(0)
        writtenFrames.set(0)
        pendingDrainTurnId = null
        pendingDrainTarget = 0L
        playbackEpochGeneration.set(-1)
        // The cancelled reply may never report a late start.
        lastProgressTurnId = null
        lastProgressMs = -1
        replyStart.reset()
        reducedBufferForDrain = false
        // Silence the device immediately on the calling thread. The flush
        // itself runs on the worker, but pausing here means the interrupted
        // reply stops at once even if a write is still in flight.
        val active = track
        if (active != null) {
            try {
                if (active.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    active.pause()
                }
            } catch (_: Throwable) {
                // Released meanwhile; the worker task below is a no-op.
            }
        }
        submit {
            val current = track ?: return@submit
            if (currentGen != generation || released) return@submit
            try {
                if (current.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    current.pause()
                }
                current.flush()
                restoreBufferCapacity(current)
                applyStartThreshold(current, sampleRate)
                current.play()
                lastFlushMs.set(
                    (host.elapsedRealtimeMs() - clearRequestedAt)
                        .coerceAtLeast(0).toInt(),
                )
                val head = current.playbackHeadPosition
                writtenFrames.set(0)
                playbackHeadBase.set(head)
                playedFrames.set(0)
                lastHeadPosition = head
                lastHeadForStall = head
                lastAdvanceAt = host.elapsedRealtimeMs()
                playbackEpochGeneration.set(currentGen)
            } catch (_: Throwable) {
                failPlayback()
            }
        }
    }

    internal fun beginReply(turnId: Int?) {
        if (released || turnId == null) return
        val current = generation
        submit {
            if (current != generation || released) return@submit
            // FIFO worker: every earlier feed is already written.
            replyStart.begin(turnId, writtenFrames.get())
        }
    }

    internal fun waitForPlaybackDrain(turnId: Int?) {
        if (released || turnId == null) return
        val current = generation
        submit {
            if (current != generation || released) return@submit
            val active = track ?: return@submit
            // The worker is FIFO: this barrier runs after every feed
            // queued before the provider's completion notification.
            val targetFrames = writtenFrames.get()
            pendingDrainTarget = targetFrames
            pendingDrainTurnId = turnId
            ensureStartThresholdMetForCompletedReply(active, current, targetFrames)
            host.postMain(Runnable { pollPlayback() })
        }
    }

    private fun setRoutePreference(preference: String?) {
        routePreference = when (preference) {
            ROUTE_SPEAKER, ROUTE_BLUETOOTH, ROUTE_HEADSET -> preference
            else -> ROUTE_AUTO
        }
        rerouteAttempt = 0
        submit {
            if (inCall && !released) {
                applyRoute()
                // A track left paused by a silent route gets a nudge.
                try {
                    val active = track
                    if (active != null && !focusPaused &&
                        active.playState != AudioTrack.PLAYSTATE_PLAYING
                    ) {
                        active.play()
                    }
                } catch (_: Throwable) {
                    // Released meanwhile.
                }
            }
        }
    }

    internal fun release() {
        if (released) return
        generation++
        queuedBytes.set(0)
        writtenFrames.set(0)
        pendingDrainTurnId = null
        pendingDrainTarget = 0L
        playbackEpochGeneration.set(-1)
        lastProgressTurnId = null
        lastProgressMs = -1
        replyStart.reset()
        reducedBufferForDrain = false
        host.removeMainCallbacks(playbackPoller)
        submit {
            releaseTrack()
            leaveCallAudio()
        }
    }

    internal fun playbackHealth(): Map<String, Int> {
        val underruns = try {
            track?.underrunCount ?: 0
        } catch (_: Throwable) {
            0
        }
        return mapOf(
            "underruns" to underruns,
            "droppedChunks" to droppedChunks.get(),
            "queuedMs" to queuedMs(),
            "capMs" to MAX_BACKLOG_SECONDS * 1000,
            "playedMs" to playedFrames.get() * 1000 / sampleRate,
            "stalls" to stalls.get(),
            "flushMs" to lastFlushMs.get(),
        )
    }

    /**
     * Queues work on the playback thread. A rejected task means the engine was
     * destroyed first, which must not surface as a crash.
     */
    private fun submit(block: () -> Unit) {
        try {
            worker.execute(block)
        } catch (_: Throwable) {
            // Executor already shut down.
        }
    }

    /**
     * Stops playback and frees the track. Safe to call from the worker thread
     * only (all call sites are worker tasks).
     */
    private fun releaseTrack() {
        val active = track ?: return
        track = null
        try {
            if (active.playState == AudioTrack.PLAYSTATE_PLAYING) {
                active.stop()
            }
        } catch (_: Throwable) {
            // Already stopped by the platform.
        }
        try {
            active.release()
        } catch (_: Throwable) {
            // Already released.
        }
    }

    private fun createTrack(rate: Int): PlaybackTrack {
        val minimum = host.minBufferBytes(rate)
        minBufferFrames = if (minimum > 0) {
            (minimum / BYTES_PER_SAMPLE).coerceAtLeast(1)
        } else {
            (rate / 25).coerceAtLeast(1)
        }
        // Half a second of device buffer: the writer refills it from the app
        // queue, so a network stall shorter than this plays on uninterrupted
        // instead of draining the track and stuttering. A flush discards the
        // buffer anyway, so barge-in stays immediate.
        val bufferSize = if (minimum > 0) minimum * 6 else rate
        val created = host.createTrack(rate, bufferSize)
        applyStartThreshold(created, rate)
        return created
    }

    private fun applyStartThreshold(active: PlaybackTrack, rate: Int) {
        if (!host.isStartThresholdSupported()) return
        try {
            val capacity = active.bufferCapacityInFrames.coerceAtLeast(1)
            // Start streaming as soon as ~20 ms (480 frames at 24 kHz) is queued
            // rather than waiting for the entire ~500 ms buffer capacity, so a
            // short first reply on a fresh or flushed track starts and drains
            // while keeping the full buffer capacity for jitter headroom.
            val desired = minOf(minBufferFrames, (rate / 50).coerceAtLeast(1))
                .coerceIn(1, capacity)
            active.setStartThresholdInFrames(desired)
        } catch (_: Throwable) {
            // Device refused custom threshold; waitForPlaybackDrain handles short tails.
        }
    }

    private fun restoreBufferCapacity(active: PlaybackTrack) {
        reducedBufferForDrain = false
        try {
            val capacity = active.bufferCapacityInFrames
            if (capacity > 0 && active.bufferSizeInFrames < capacity) {
                active.setBufferSizeInFrames(capacity)
            }
        } catch (_: Throwable) {
            // Keep the active buffer size.
        }
    }

    /**
     * Ensures a completed reply that wrote fewer unconsumed frames than the
     * track's active start threshold can actually begin mixing and drain.
     */
    private fun ensureStartThresholdMetForCompletedReply(
        active: PlaybackTrack,
        currentGeneration: Int,
        targetFrames: Long,
    ) {
        if (targetFrames <= 0L || currentGeneration != generation || released) return
        val head = try {
            active.playbackHeadPosition
        } catch (_: Throwable) {
            return
        }
        val consumed = (head - playbackHeadBase.get()).coerceAtLeast(0).toLong()
        val unconsumed = (targetFrames - consumed).coerceAtLeast(0L)
        if (unconsumed <= 0L) return

        var threshold = effectiveStartThresholdFrames(active)
        if (threshold <= 0) return

        if (!host.isStartThresholdSupported() && unconsumed < threshold) {
            try {
                val capacity = active.bufferCapacityInFrames.coerceAtLeast(1)
                val targetBuffer = unconsumed.toInt()
                    .coerceIn(minBufferFrames.coerceAtLeast(1), capacity)
                val updated = active.setBufferSizeInFrames(targetBuffer)
                if (updated > 0) {
                    reducedBufferForDrain = true
                    threshold = updated
                }
            } catch (_: Throwable) {
                // Fall back to trailing silence below.
            }
        }

        if (unconsumed < threshold) {
            val padFrames = (threshold - unconsumed).toInt()
            if (padFrames > 0) {
                try {
                    if (!focusPaused && active.playState != AudioTrack.PLAYSTATE_PLAYING) {
                        active.play()
                    }
                    // Keep `pendingDrainTarget` at `targetFrames` so drain reports
                    // when real speech completes, while `writeAll` advances
                    // `writtenFrames` so any next reply aligns after this tail.
                    writeAll(active, ByteArray(padFrames * BYTES_PER_SAMPLE), currentGeneration)
                } catch (_: Throwable) {
                    // Let pollPlayback report silence/failure without faking start.
                }
            }
        }
    }

    private fun effectiveStartThresholdFrames(active: PlaybackTrack): Int =
        try {
            if (host.isStartThresholdSupported()) {
                active.startThresholdInFrames.coerceAtLeast(1)
            } else {
                active.bufferSizeInFrames.coerceAtLeast(1)
            }
        } catch (_: Throwable) {
            0
        }

    /**
     * Puts the app into communication audio for the call and selects its output.
     *
     * Voice-communication playback defaults to the earpiece on a real phone, and
     * a per-track preferred device is ignored for that usage: the platform
     * routes communication audio as a whole. So the call sets
     * `MODE_IN_COMMUNICATION` and asks for the loudspeaker, which is also what
     * gives the platform's echo canceller the session it expects. Headphones a
     * user has attached keep priority, and everything is undone by
     * [leaveCallAudio] so the rest of the phone is not left in call mode.
     */
    private fun enterCallAudio() {
        val manager = audioManager() ?: return
        try {
            manager.mode = AudioManager.MODE_IN_COMMUNICATION
        } catch (_: Throwable) {
            return
        }
        inCall = true
        requestFocus(manager)
        applyRoute()
        watchRoutes(manager)
    }

    private fun audioManager(): AudioManager? =
        context?.getSystemService(Context.AUDIO_SERVICE) as? AudioManager

    /**
     * Selects where the call is heard and captured. A Bluetooth headset carries
     * both directions over its voice link (SCO or LE Audio); A2DP is playback
     * only and cannot be a communication device, which is why asking for it
     * used to leave the call silent. Wired and USB headsets come next, then the
     * loudspeaker. Runs on the worker thread.
     */
    private fun applyRoute() {
        val manager = audioManager() ?: return
        var settled = true
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val available = manager.availableCommunicationDevices
                val target = pickCommunicationDevice(available)
                if (target != null && manager.communicationDevice?.id != target.id) {
                    val accepted = manager.setCommunicationDevice(target)
                    if (!accepted && target.type != AudioDeviceInfo.TYPE_BUILTIN_SPEAKER) {
                        // The headset refused its voice link: fall back to the
                        // loudspeaker rather than a silent call, and try the
                        // headset again on the next attempt.
                        available.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                            ?.let { manager.setCommunicationDevice(it) }
                        settled = false
                    }
                }
                if (target != null && manager.communicationDevice?.id != target.id) settled = false
                // A headset output is attached but its voice link is not offered
                // yet: keep checking rather than settling on the speaker.
                if (wantsHeadset() && headsetOutputAttached(manager) &&
                    available.none { it.type in HEADSET_VOICE_TYPES }
                ) {
                    settled = false
                }
            } else {
                applyLegacyRoute(manager)
            }
        } catch (_: Throwable) {
            // The platform keeps its own default route; the call still plays.
            settled = false
        }
        if (settled) {
            rerouteAttempt = 0
        } else if (rerouteAttempt < REROUTE_BACKOFF_MS.size) {
            val delay = REROUTE_BACKOFF_MS[rerouteAttempt++]
            host.removeMainCallbacks(rerouteTask)
            host.postMainDelayed(rerouteTask, delay)
        }
        reportRoute()
    }

    private fun wantsHeadset(): Boolean =
        routePreference == ROUTE_AUTO || routePreference == ROUTE_BLUETOOTH

    private fun headsetOutputAttached(manager: AudioManager): Boolean =
        try {
            manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).any {
                it.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                    it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                    it.type == TYPE_BLE_HEADSET
            }
        } catch (_: Throwable) {
            false
        }

    private fun pickCommunicationDevice(available: List<AudioDeviceInfo>): AudioDeviceInfo? {
        val speaker = available.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
        when (routePreference) {
            ROUTE_SPEAKER -> return speaker ?: available.firstOrNull()
            ROUTE_BLUETOOTH -> available.firstOrNull { it.type in HEADSET_VOICE_TYPES }
                ?.let { return it }
            ROUTE_HEADSET -> available.firstOrNull { it.type in WIRED_TYPES }
                ?.let { return it }
        }
        // `auto`, or an explicit choice whose device is not there (yet).
        for (type in AUTO_ROUTE_ORDER) {
            available.firstOrNull { it.type == type }?.let { return it }
        }
        return speaker
    }

    @Suppress("DEPRECATION")
    private fun applyLegacyRoute(manager: AudioManager) {
        val outputs = manager.getDevices(AudioManager.GET_DEVICES_OUTPUTS).map { it.type }
        val sco = outputs.any { it == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
        val wired = outputs.any {
            it == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                it == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                it == AudioDeviceInfo.TYPE_USB_HEADSET
        }
        val auto = routePreference == ROUTE_AUTO || routePreference == ROUTE_BLUETOOTH
        if (auto && sco && manager.isBluetoothScoAvailableOffCall) {
            manager.isSpeakerphoneOn = false
            if (!scoStarted) {
                manager.startBluetoothSco()
                scoStarted = true
            }
            manager.isBluetoothScoOn = true
            return
        }
        stopLegacySco(manager)
        val wiredWanted = routePreference == ROUTE_AUTO || routePreference == ROUTE_HEADSET
        manager.isSpeakerphoneOn = !(wiredWanted && wired)
    }

    @Suppress("DEPRECATION")
    private fun stopLegacySco(manager: AudioManager) {
        if (!scoStarted) return
        scoStarted = false
        try {
            manager.isBluetoothScoOn = false
            manager.stopBluetoothSco()
        } catch (_: Throwable) {
            // Already down.
        }
    }

    /**
     * Follows headsets that connect or disconnect during the call, and reports
     * the route the platform actually uses to Dart (content-free names only).
     */
    private fun watchRoutes(manager: AudioManager) {
        if (deviceCallback == null) {
            val callback = object : AudioDeviceCallback() {
                override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>) {
                    rerouteAttempt = 0
                    scheduleReroute()
                }

                override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>) {
                    rerouteAttempt = 0
                    scheduleReroute()
                }
            }
            deviceCallback = callback
            try {
                manager.registerAudioDeviceCallback(callback, Handler(Looper.getMainLooper()))
            } catch (_: Throwable) {
                deviceCallback = null
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && communicationListener == null) {
            val listener = AudioManager.OnCommunicationDeviceChangedListener { reportRoute() }
            communicationListener = listener
            try {
                manager.addOnCommunicationDeviceChangedListener({ host.postMain(it) }, listener)
            } catch (_: Throwable) {
                communicationListener = null
            }
        }
        // Capture route changes (the headset mic taking over, or falling back
        // to the phone mic) are reported too, so the screen can confirm both
        // directions of the call moved.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N && recordingCallback == null) {
            val callback = object : AudioManager.AudioRecordingCallback() {
                override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>?) =
                    reportRoute()
            }
            recordingCallback = callback
            try {
                manager.registerAudioRecordingCallback(callback, Handler(Looper.getMainLooper()))
            } catch (_: Throwable) {
                recordingCallback = null
            }
        }
    }

    private fun scheduleReroute() {
        // A headset appears in the device list a moment before its voice link
        // is offered as a communication device; settle briefly before choosing.
        host.removeMainCallbacks(rerouteTask)
        host.postMainDelayed(rerouteTask, REROUTE_SETTLE_MS)
    }

    private fun stopWatchingRoutes(manager: AudioManager) {
        host.removeMainCallbacks(rerouteTask)
        deviceCallback?.let {
            try {
                manager.unregisterAudioDeviceCallback(it)
            } catch (_: Throwable) {
                // Already gone.
            }
        }
        deviceCallback = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            (communicationListener as? AudioManager.OnCommunicationDeviceChangedListener)?.let {
                try {
                    manager.removeOnCommunicationDeviceChangedListener(it)
                } catch (_: Throwable) {
                    // Already gone.
                }
            }
        }
        communicationListener = null
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            (recordingCallback as? AudioManager.AudioRecordingCallback)?.let {
                try {
                    manager.unregisterAudioRecordingCallback(it)
                } catch (_: Throwable) {
                    // Already gone.
                }
            }
        }
        recordingCallback = null
    }

    /**
     * Reports the confirmed output route, the routes on offer, the active
     * preference and the capture route. Content-free names only.
     */
    private fun reportRoute() {
        val route = outputRoute()
        val available = availableRoutes()
        val input = inputRoute()
        val preference = routePreference
        val state = "$route|${available.joinToString(",")}|$preference|$input"
        host.postMain {
            if (released || !inCall || state == lastReportedState) return@postMain
            lastReportedState = state
            lastReportedRoute = route
            try {
                host.invokeDart(
                    ROUTE_METHOD,
                    mapOf(
                        "route" to route,
                        "available" to available,
                        "preference" to preference,
                        "input" to input,
                    ),
                )
            } catch (_: Throwable) {
                // The engine is gone.
            }
        }
    }

    private fun availableRoutes(): List<String> =
        try {
            val manager = audioManager()
            val types =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    manager?.availableCommunicationDevices?.map { it.type } ?: emptyList()
                } else {
                    manager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.map { it.type }
                        ?: emptyList()
                }
            val names = types.map { routeName(it) }.filter {
                it == "speaker" || it == "bluetooth" || it == "headset" || it == "earpiece"
            }
            ROUTE_ORDER.filter { it in names }
        } catch (_: Throwable) {
            emptyList()
        }

    /** The device the call's voice-communication capture is using. */
    private fun inputRoute(): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return "unknown"
        return try {
            val config = audioManager()?.activeRecordingConfigurations?.firstOrNull {
                it.clientAudioSource == MediaRecorder.AudioSource.VOICE_COMMUNICATION
            } ?: return "unknown"
            when (val type = config.audioDevice?.type) {
                null -> "unknown"
                AudioDeviceInfo.TYPE_BUILTIN_MIC -> "phone"
                else -> routeName(type)
            }
        } catch (_: Throwable) {
            "unknown"
        }
    }

    /**
     * Asks for the audio focus a spoken conversation needs, so a notification or
     * another app's sound pauses the reply (and it resumes) instead of silencing
     * it half way through a sentence.
     */
    private fun requestFocus(manager: AudioManager) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(
                        AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build(),
                    )
                    .setAcceptsDelayedFocusGain(false)
                    .setOnAudioFocusChangeListener(focusListener)
                    .build()
                focusRequest = request
                manager.requestAudioFocus(request)
            } else {
                @Suppress("DEPRECATION")
                manager.requestAudioFocus(
                    focusListener,
                    AudioManager.STREAM_VOICE_CALL,
                    AudioManager.AUDIOFOCUS_GAIN_TRANSIENT,
                )
            }
        } catch (_: Throwable) {
            // Without focus the call still plays; it is just not protected.
        }
    }

    private fun leaveCallAudio() {
        inCall = false
        val manager = audioManager() ?: return
        stopWatchingRoutes(manager)
        stopLegacySco(manager)
        focusPaused = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                (focusRequest as? AudioFocusRequest)?.let { manager.abandonAudioFocusRequest(it) }
            } else {
                @Suppress("DEPRECATION")
                manager.abandonAudioFocus(focusListener)
            }
        } catch (_: Throwable) {
            // Nothing to release.
        }
        focusRequest = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                manager.clearCommunicationDevice()
            } else {
                @Suppress("DEPRECATION")
                manager.isSpeakerphoneOn = false
            }
        } catch (_: Throwable) {
            // Nothing to restore.
        }
        try {
            if (manager.mode == AudioManager.MODE_IN_COMMUNICATION) {
                manager.mode = AudioManager.MODE_NORMAL
            }
        } catch (_: Throwable) {
            // Nothing to restore.
        }
    }

    /**
     * Samples the playback head so the app can tell audio that was queued from
     * audio that was heard. `playbackHeadPosition` counts frames consumed by the
     * device, so a chunk sitting in the buffer does not count.
     */
    internal fun pollPlayback() {
        val active = track ?: return
        val head = try {
            active.playbackHeadPosition
        } catch (_: Throwable) {
            return
        }
        val now = host.elapsedRealtimeMs()
        if (head != lastHeadForStall) {
            lastHeadForStall = head
            lastAdvanceAt = now
        } else if (!focusPaused &&
            queuedBytes.get() > 0 &&
            now - lastAdvanceAt > STALL_MS &&
            active.playState != AudioTrack.PLAYSTATE_PLAYING
        ) {
            // Audio was queued but nothing is moving: put the track back into
            // play instead of leaving the reply silent for the rest of the turn.
            stalls.incrementAndGet()
            lastAdvanceAt = now
            try {
                active.play()
            } catch (_: Throwable) {
                return
            }
        }
        if (head < lastHeadPosition) lastHeadPosition = head
        if (head > lastHeadPosition) {
            playedFrames.addAndGet(head - lastHeadPosition)
            lastHeadPosition = head
        }
        val epochReady = playbackEpochGeneration.get() == generation
        if (epochReady) {
            val consumed = (head - playbackHeadBase.get()).toLong()
            val startedTurn = replyStart.poll(consumed)
            if (startedTurn != null && !released) {
                try {
                    host.invokeDart(AUDIBLE_METHOD, mapOf("turnId" to startedTurn))
                } catch (_: Throwable) {
                    // The engine is gone; a cue that never arrives is not a fault.
                }
            }
            val progress = replyStart.progress(consumed)
            if (progress != null && !focusPaused && active.playState == AudioTrack.PLAYSTATE_PLAYING) {
                val (turnId, elapsedFrames) = progress
                val playedMs = (elapsedFrames * 1000L / sampleRate).toInt()
                if (turnId != lastProgressTurnId || playedMs > lastProgressMs) {
                    lastProgressTurnId = turnId
                    lastProgressMs = playedMs
                    if (!released) {
                        try {
                            host.invokeDart(
                                PROGRESS_METHOD,
                                mapOf("turnId" to turnId, "playedMs" to playedMs),
                            )
                        } catch (_: Throwable) {
                            // The engine is gone; progress is best-effort.
                        }
                    }
                }
            }
            val drainTurnId = pendingDrainTurnId
            if (drainTurnId != null &&
                writtenFrames.get() >= pendingDrainTarget &&
                head - playbackHeadBase.get() >= pendingDrainTarget
            ) {
                pendingDrainTurnId = null
                if (!released) {
                    try {
                        host.invokeDart("playbackDrained", mapOf("turnId" to drainTurnId))
                    } catch (_: Throwable) {
                        // The engine is gone; a late drain is harmless.
                    }
                }
            }
        }
    }

    /**
     * Writes a whole chunk. `AudioTrack.write` may accept fewer bytes than it was
     * given (a paused or stalled track), and dropping the remainder used to cut a
     * reply off mid-sentence with no error.
     *
     * Non-blocking writes are essential for barge-in: a blocking write holds this
     * worker until the device consumes buffer space, which would queue the flush
     * behind it and let the interrupted reply keep playing. Each iteration checks
     * the generation, so a flush cancels the write within one short sleep.
     */
    private fun writeAll(active: PlaybackTrack, pcm: ByteArray, current: Int) {
        var offset = 0
        var idleRetries = 0
        while (offset < pcm.size) {
            if (current != generation || released) return
            val written = active.write(pcm, offset, pcm.size - offset)
            if (written > 0) {
                if (current == generation) {
                    writtenFrames.addAndGet(written / BYTES_PER_SAMPLE.toLong())
                }
                offset += written
                idleRetries = 0
                continue
            }
            if (written < 0) throw IllegalStateException("AudioTrack.write returned $written")
            // Zero bytes: the buffer is full or the track is paused. Yield briefly
            // and re-check the generation so a flush is never blocked behind this.
            if (current != generation || released) return
            if (idleRetries++ >= MAX_IDLE_RETRIES) return
            try {
                Thread.sleep(IDLE_RETRY_MS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return
            }
        }
    }

    private fun queuedMs(): Int =
        queuedBytes.get() * 1000 / (sampleRate * BYTES_PER_SAMPLE)

    /** Never throws: an unknown route is a usable answer. */
    private fun outputRoute(): String =
        try {
            val manager = audioManager()
            // In a call the communication device is the route; the track's own
            // routed device can lag behind a headset change.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && inCall) {
                manager?.communicationDevice?.type?.let { return routeName(it) }
            }
            // What the speaker is actually connected to outranks a preference.
            routedType()?.let { return routeName(it) }
            // API 31+ reports the route actually in use for communication.
            val activeType =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    manager?.communicationDevice?.type
                } else {
                    null
                }
            when {
                activeType != null -> routeName(activeType)
                else -> {
                    val types = manager?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.map { it.type }
                        ?: emptyList()
                    when {
                        types.any { it == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
                            it == AudioDeviceInfo.TYPE_BLUETOOTH_SCO } -> "bluetooth"
                        types.any { it == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
                            it == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
                            it == AudioDeviceInfo.TYPE_USB_HEADSET } -> "headset"
                        types.any { it == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER } -> "speaker"
                        else -> "unknown"
                    }
                }
            }
        } catch (_: Throwable) {
            "unknown"
        }

    private fun routedType(): Int? =
        try {
            track?.routedDeviceType
        } catch (_: Throwable) {
            null
        }

    private fun routeName(type: Int): String =
        when (type) {
            AudioDeviceInfo.TYPE_BUILTIN_SPEAKER -> "speaker"
            // The "safe" built-in speaker reports its own type (27) on
            // Android 16 and later, for example under a volume limit.
            SPEAKER_SAFE -> "speaker"
            AudioDeviceInfo.TYPE_BUILTIN_EARPIECE -> "earpiece"
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_USB_HEADSET -> "headset"
            AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            TYPE_BLE_HEADSET -> "bluetooth"
            TYPE_BUILTIN_SPEAKER_SAFE -> "speaker"
            else -> "type$type"
        }

    /** Reports a device failure to Dart once per playback session. */
    private fun failPlayback() {
        if (failed) return
        failed = true
        generation++
        queuedBytes.set(0)
        releaseTrack()
        if (released) return
        host.postMain {
            if (released) return@postMain
            try {
                host.invokeDart(FAILURE_METHOD, null)
            } catch (_: Throwable) {
                // The engine is gone; nothing to report to.
            }
        }
    }

    override fun onPreEngineRestart() {}

    override fun onEngineWillDestroy() {
        dispose()
        instance = null
    }

    /** Detaches the channel and releases the track and the worker. */
    fun dispose() {
        if (released) return
        released = true
        host.removeMainCallbacks(playbackPoller)
        generation++
        queuedBytes.set(0)
        host.setMethodCallHandler(null)
        // `shutdown` still runs tasks that are already queued, so the release
        // below always happens.
        submit {
            releaseTrack()
            leaveCallAudio()
        }
        worker.shutdown()
    }

    companion object {
        /** `AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE`, added in API 36. */
        private const val SPEAKER_SAFE = 27

        private var instance: LiveAudioPlugin? = null

        /**
         * Registers the channel once per engine and keeps it alive until the
         * engine is destroyed, so an activity recreation (the engine is cached)
         * cannot leave the Dart side with a track that is gone.
         */
        fun attachTo(engine: FlutterEngine, context: Context) {
            if (instance != null) return
            val appContext = context.applicationContext
            instance = LiveAudioPlugin(
                host = AndroidLiveAudioHost(engine.dartExecutor.binaryMessenger),
                context = appContext,
            ).also {
                engine.addEngineLifecycleListener(it)
            }
        }

        /** `AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE` (API 30). */
        private const val TYPE_BUILTIN_SPEAKER_SAFE = 24

        /** `AudioDeviceInfo.TYPE_BLE_HEADSET` (API 31), LE Audio voice. */
        private const val TYPE_BLE_HEADSET = 26

        /** Headset voice links first, then wired, then nothing (speaker). */
        private val AUTO_ROUTE_ORDER = intArrayOf(
            TYPE_BLE_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        )

        private val HEADSET_VOICE_TYPES = intArrayOf(
            TYPE_BLE_HEADSET,
            AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
        ).toList()

        private val WIRED_TYPES = intArrayOf(
            AudioDeviceInfo.TYPE_USB_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADSET,
            AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
        ).toList()

        private val ROUTE_ORDER = listOf("bluetooth", "headset", "speaker", "earpiece")

        /** Re-checks after a headset appears, until its voice link is set. */
        private val REROUTE_BACKOFF_MS = longArrayOf(600, 1200, 2000, 3000, 4500, 6000)

        private const val ROUTE_AUTO = "auto"
        private const val ROUTE_BLUETOOTH = "bluetooth"
        private const val ROUTE_HEADSET = "headset"
        private const val ROUTE_SPEAKER = "speaker"
        private const val ROUTE_METHOD = "routeChanged"
        private const val REROUTE_SETTLE_MS = 400L

        internal const val CHANNEL_NAME = "christian_companion/live_audio"
        private const val FAILURE_METHOD = "playbackFailed"
        private const val AUDIBLE_METHOD = "speechAudible"
        private const val PROGRESS_METHOD = "playbackProgress"
        private const val PLAYBACK_POLL_MS = 50L
        private const val STALL_MS = 1200L
        private const val IDLE_RETRY_MS = 5L
        private const val MAX_IDLE_RETRIES = 200
        private const val DEFAULT_SAMPLE_RATE = 24000
        private const val BYTES_PER_SAMPLE = 2
        private const val MAX_BACKLOG_SECONDS = 20
    }
}
