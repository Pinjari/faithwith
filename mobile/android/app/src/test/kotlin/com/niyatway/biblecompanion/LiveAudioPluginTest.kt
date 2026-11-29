package com.niyatway.biblecompanion

import android.media.AudioTrack
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class LiveAudioPluginTest {
    private data class MethodEvent(val method: String, val args: Map<*, *>?)

    private class FakeStreamingTrack(
        private val minFrames: Int,
        override val bufferCapacityInFrames: Int,
        private val startThresholdSupported: Boolean,
    ) : PlaybackTrack {
        override var playState: Int = AudioTrack.PLAYSTATE_STOPPED
            private set
        override var playbackHeadPosition: Int = 0
            private set
        override val underrunCount: Int = 0
        override var bufferSizeInFrames: Int = bufferCapacityInFrames
            private set
        override var startThresholdInFrames: Int = bufferCapacityInFrames
            private set
        override val routedDeviceType: Int? = null

        var bufferedFrames: Int = 0
            private set
        var totalWrittenFrames: Int = 0
            private set
        var startedPlaying: Boolean = false
            private set
        var flushCount: Int = 0
            private set
        var released: Boolean = false
            private set

        override fun play() {
            playState = AudioTrack.PLAYSTATE_PLAYING
            maybeStartPlaying()
        }

        override fun pause() {
            playState = AudioTrack.PLAYSTATE_PAUSED
        }

        override fun flush() {
            flushCount++
            bufferedFrames = 0
            playbackHeadPosition = 0
            startedPlaying = false
        }

        override fun stop() {
            playState = AudioTrack.PLAYSTATE_STOPPED
            startedPlaying = false
        }

        override fun release() {
            released = true
            playState = AudioTrack.PLAYSTATE_STOPPED
            startedPlaying = false
        }

        override fun write(pcm: ByteArray, offset: Int, sizeInBytes: Int): Int {
            val maxWritableBytes = (bufferSizeInFrames - bufferedFrames).coerceAtLeast(0) * 2
            val accepted = minOf(sizeInBytes, maxWritableBytes)
            val frames = accepted / 2
            bufferedFrames += frames
            totalWrittenFrames += frames
            maybeStartPlaying()
            return accepted
        }

        override fun setStartThresholdInFrames(frames: Int): Int {
            if (!startThresholdSupported) return bufferSizeInFrames
            startThresholdInFrames = frames.coerceIn(1, bufferSizeInFrames)
            maybeStartPlaying()
            return startThresholdInFrames
        }

        override fun setBufferSizeInFrames(frames: Int): Int {
            bufferSizeInFrames = frames.coerceIn(minFrames, bufferCapacityInFrames)
            if (startThresholdInFrames > bufferSizeInFrames) {
                startThresholdInFrames = bufferSizeInFrames
            }
            maybeStartPlaying()
            return bufferSizeInFrames
        }

        /**
         * Simulates the Android AudioFlinger mixer pulling [frames] from the track.
         * Playback never starts until queued frames reach [startThresholdInFrames],
         * matching real Android `AudioTrack` `MODE_STREAM` semantics.
         */
        fun advanceHardware(frames: Int) {
            if (playState != AudioTrack.PLAYSTATE_PLAYING) return
            maybeStartPlaying()
            if (!startedPlaying) return
            val consumed = minOf(frames, bufferedFrames)
            bufferedFrames -= consumed
            playbackHeadPosition += consumed
        }

        private fun maybeStartPlaying() {
            if (playState == AudioTrack.PLAYSTATE_PLAYING &&
                bufferedFrames >= startThresholdInFrames &&
                bufferedFrames > 0
            ) {
                startedPlaying = true
            }
        }
    }

    private class FakeLiveAudioHost(
        private val minBytes: Int = 3840, // 80 ms @ 24 kHz mono PCM16 (1920 frames)
        private val startThresholdSupported: Boolean = true,
    ) : LiveAudioHost {
        var nowMs: Long = 1000L
        val events = mutableListOf<MethodEvent>()
        val createdTracks = mutableListOf<FakeStreamingTrack>()
        val mainTasks = mutableListOf<Runnable>()

        override fun setMethodCallHandler(handler: io.flutter.plugin.common.MethodChannel.MethodCallHandler?) {}

        override fun invokeDart(method: String, arguments: Any?) {
            events += MethodEvent(method, arguments as? Map<*, *>)
        }

        override fun postMain(runnable: Runnable) {
            mainTasks += runnable
        }

        override fun postMainDelayed(runnable: Runnable, delayMs: Long) {}

        override fun removeMainCallbacks(runnable: Runnable) {
            mainTasks.remove(runnable)
        }

        override fun elapsedRealtimeMs(): Long = nowMs

        override fun minBufferBytes(sampleRate: Int): Int = minBytes

        override fun createTrack(sampleRate: Int, bufferBytes: Int): PlaybackTrack {
            val minFrames = (minBytes / 2).coerceAtLeast(1)
            val capacityFrames = (bufferBytes / 2).coerceAtLeast(minFrames)
            return FakeStreamingTrack(
                minFrames = minFrames,
                bufferCapacityInFrames = capacityFrames,
                startThresholdSupported = startThresholdSupported,
            ).also { createdTracks += it }
        }

        override fun isStartThresholdSupported(): Boolean = startThresholdSupported

        override fun acousticEchoCancelerAvailable(): Boolean = true

        fun drainMainTasks() {
            while (mainTasks.isNotEmpty()) {
                mainTasks.removeAt(0).run()
            }
        }
    }

    private fun pcmBytes(frames: Int, fill: Byte = 1): ByteArray =
        ByteArray(frames * 2) { fill }

    private fun awaitWorker(worker: java.util.concurrent.ExecutorService) {
        val latch = CountDownLatch(1)
        worker.execute { latch.countDown() }
        assertTrue(latch.await(2, TimeUnit.SECONDS))
    }

    @Test
    fun shortFirstReplyOnFreshTrackAfterReconnectPlaysAndDrains() {
        val host = FakeLiveAudioHost()
        val worker = Executors.newSingleThreadExecutor()
        val plugin = LiveAudioPlugin(host = host, context = null, worker = worker)
        try {
            // Session 1: normal reply plays and drains.
            plugin.start(24000)
            plugin.beginReply(1)
            plugin.feed(pcmBytes(19200)) // 800 ms
            plugin.waitForPlaybackDrain(1)
            awaitWorker(worker)
            val track1 = host.createdTracks[0]
            assertEquals(11520, track1.bufferCapacityInFrames)
            assertEquals(480, track1.startThresholdInFrames)

            track1.advanceHardware(9600)
            plugin.pollPlayback()
            track1.advanceHardware(9600)
            plugin.pollPlayback()
            assertEquals(listOf(1), host.events.filter { it.method == "speechAudible" }.map { it.args?.get("turnId") })
            assertEquals(listOf(1), host.events.filter { it.method == "playbackDrained" }.map { it.args?.get("turnId") })

            // Reconnect: release old track and open a fresh track.
            host.events.clear()
            plugin.release()
            plugin.start(24000)
            awaitWorker(worker)
            assertTrue(track1.released)
            val track2 = host.createdTracks[1]
            assertEquals(11520, track2.bufferCapacityInFrames)
            assertEquals(11520, track2.bufferSizeInFrames)
            assertEquals(480, track2.startThresholdInFrames)

            // One-word reply (~250 ms = 6000 frames): far smaller than the 480 ms track capacity.
            plugin.beginReply(2)
            plugin.feed(pcmBytes(6000))
            plugin.waitForPlaybackDrain(2)
            awaitWorker(worker)

            assertTrue("Fresh track must start playing a 250 ms reply", track2.startedPlaying)
            assertEquals("No silence pad needed above 20 ms threshold", 6000, track2.totalWrittenFrames)

            track2.advanceHardware(2400)
            plugin.pollPlayback()
            track2.advanceHardware(3600)
            plugin.pollPlayback()

            assertEquals(
                listOf("speechAudible", "playbackProgress", "playbackProgress", "playbackDrained"),
                host.events.map { it.method },
            )
            assertEquals(2, host.events.first { it.method == "speechAudible" }.args?.get("turnId"))
            assertEquals(250, host.events.last { it.method == "playbackProgress" }.args?.get("playedMs"))
            assertEquals(2, host.events.last().args?.get("turnId"))
        } finally {
            plugin.dispose()
        }
    }

    @Test
    fun ultraShortReplySmallerThanStartThresholdStillPlaysAndDrainsInCausalOrder() {
        val host = FakeLiveAudioHost()
        val worker = Executors.newSingleThreadExecutor()
        val plugin = LiveAudioPlugin(host = host, context = null, worker = worker)
        try {
            plugin.start(24000)
            plugin.release()
            plugin.start(24000)
            plugin.beginReply(5)
            // 10 ms reply (240 frames) < 20 ms startThreshold (480 frames).
            plugin.feed(pcmBytes(240))
            plugin.waitForPlaybackDrain(5)
            awaitWorker(worker)

            val track = host.createdTracks.last()
            assertTrue("Completed ultra-short reply must prime up to threshold", track.startedPlaying)
            assertEquals(480, track.totalWrittenFrames)

            // Drain entire buffer in one poll step: audible must precede drained.
            track.advanceHardware(480)
            plugin.pollPlayback()

            assertEquals(
                listOf("speechAudible", "playbackProgress", "playbackDrained"),
                host.events.map { it.method },
            )
            assertEquals(5, host.events.first().args?.get("turnId"))
            assertEquals(5, host.events.last().args?.get("turnId"))

            // Next reply's start frame sits after the priming tail, not inside it.
            host.events.clear()
            plugin.beginReply(6)
            plugin.feed(pcmBytes(1200))
            plugin.waitForPlaybackDrain(6)
            awaitWorker(worker)
            track.advanceHardware(240)
            plugin.pollPlayback()
            assertEquals(6, host.events.first { it.method == "speechAudible" }.args?.get("turnId"))
        } finally {
            plugin.dispose()
        }
    }

    @Test
    fun apiBelow31ShortFirstReplyReducesThresholdAndRestoresNormalBuffering() {
        val host = FakeLiveAudioHost(startThresholdSupported = false)
        val worker = Executors.newSingleThreadExecutor()
        val plugin = LiveAudioPlugin(host = host, context = null, worker = worker)
        try {
            plugin.start(24000)
            plugin.release()
            plugin.start(24000)
            plugin.beginReply(10)
            // 200 ms reply (4800 frames) < full 11520-frame buffer capacity on API < 31.
            plugin.feed(pcmBytes(4800))
            plugin.waitForPlaybackDrain(10)
            awaitWorker(worker)

            val track = host.createdTracks.last()
            assertTrue("API < 31 short reply must lower buffer/start threshold to start", track.startedPlaying)
            assertEquals(4800, track.bufferSizeInFrames)
            assertEquals(4800, track.totalWrittenFrames)

            track.advanceHardware(4800)
            plugin.pollPlayback()
            assertEquals(listOf(10), host.events.filter { it.method == "speechAudible" }.map { it.args?.get("turnId") })
            assertEquals(listOf(10), host.events.filter { it.method == "playbackDrained" }.map { it.args?.get("turnId") })

            // Subsequent normal reply restores full 11520-frame buffering capacity.
            plugin.beginReply(11)
            plugin.feed(pcmBytes(19200))
            awaitWorker(worker)
            assertEquals(11520, track.bufferSizeInFrames)
        } finally {
            plugin.dispose()
        }
    }

    @Test
    fun interruptionClearsQueueAndBlocksLateEventsBeforeNextReplyAndReconnect() {
        val host = FakeLiveAudioHost()
        val worker = Executors.newSingleThreadExecutor()
        val plugin = LiveAudioPlugin(host = host, context = null, worker = worker)
        try {
            plugin.start(24000)
            plugin.beginReply(1)
            plugin.feed(pcmBytes(4800))
            awaitWorker(worker)

            val track = host.createdTracks.single()
            // Barge-in before audible start.
            plugin.clear()
            awaitWorker(worker)
            assertEquals(1, track.flushCount)
            assertEquals(0, track.bufferedFrames)
            assertEquals(480, track.startThresholdInFrames)

            // Even if hardware polls, cancelled turn 1 never reports audible or drained.
            track.advanceHardware(4800)
            plugin.pollPlayback()
            assertTrue(host.events.isEmpty())

            // Replacement turn 2 plays and drains cleanly.
            plugin.beginReply(2)
            plugin.feed(pcmBytes(4800))
            plugin.waitForPlaybackDrain(2)
            awaitWorker(worker)
            track.advanceHardware(4800)
            plugin.pollPlayback()
            assertEquals(listOf(2), host.events.filter { it.method == "speechAudible" }.map { it.args?.get("turnId") })
            assertEquals(listOf(2), host.events.filter { it.method == "playbackDrained" }.map { it.args?.get("turnId") })

            // Interruption followed immediately by reconnect never leaks turn 2/3 into new session.
            host.events.clear()
            plugin.beginReply(3)
            plugin.feed(pcmBytes(4800))
            plugin.clear()
            plugin.release()
            plugin.start(24000)
            awaitWorker(worker)
            plugin.pollPlayback()
            assertTrue(host.events.isEmpty())

            plugin.beginReply(4)
            plugin.feed(pcmBytes(4800))
            plugin.waitForPlaybackDrain(4)
            awaitWorker(worker)
            host.createdTracks.last().advanceHardware(4800)
            plugin.pollPlayback()
            assertEquals(listOf(4), host.events.filter { it.method == "speechAudible" }.map { it.args?.get("turnId") })
            assertEquals(listOf(4), host.events.filter { it.method == "playbackDrained" }.map { it.args?.get("turnId") })
        } finally {
            plugin.dispose()
        }
    }

    @Test
    fun stalledHardwareNeverFakesAudibleStartOrDrain() {
        val host = FakeLiveAudioHost()
        val worker = Executors.newSingleThreadExecutor()
        val plugin = LiveAudioPlugin(host = host, context = null, worker = worker)
        try {
            plugin.start(24000)
            plugin.beginReply(9)
            plugin.feed(pcmBytes(4800))
            plugin.waitForPlaybackDrain(9)
            awaitWorker(worker)

            // Hardware head never moves (e.g., silent/broken audio route).
            repeat(5) { plugin.pollPlayback() }
            assertFalse(host.events.any { it.method == "speechAudible" })
            assertFalse(host.events.any { it.method == "playbackProgress" })
            assertFalse(host.events.any { it.method == "playbackDrained" })
        } finally {
            plugin.dispose()
        }
    }
}
