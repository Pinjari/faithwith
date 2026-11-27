package com.example.christian_companion_app

/**
 * Decides when one reply's audio actually starts playing.
 *
 * The old detector was armed only when the AudioTrack was created or flushed,
 * so a reply that drained normally left it "already reported" and the next
 * reply on the same track never got its playback-start event (the screen then
 * waited, and called a healthy route silent). Here every reply is armed on its
 * own: [begin] records how many frames were written before the reply's first
 * frame, and [poll] reports that reply's id exactly once, when the hardware
 * playback head has consumed past that point. A flush ([reset]) disarms it, so
 * a cancelled reply can never report late.
 *
 * Pure bookkeeping (no Android types) so it is unit-tested on the JVM.
 * Frame counts are relative to the current playback epoch (since the track
 * was created or last flushed).
 */
class ReplyStartTracker {
    private var turnId: Int? = null
    private var startFrame = 0L
    private var reported = true
    private var activeTurnId: Int? = null
    private var activeStartFrame = 0L

    /** A new reply's audio follows [framesWrittenBefore] frames in this epoch. */
    @Synchronized
    fun begin(turnId: Int, framesWrittenBefore: Long) {
        this.turnId = turnId
        startFrame = framesWrittenBefore
        reported = false
    }

    /** Flush, new track or release: nothing pending may report. */
    @Synchronized
    fun reset() {
        turnId = null
        reported = true
        activeTurnId = null
        activeStartFrame = 0L
    }

    /** The reply id to report now, once; null otherwise. */
    @Synchronized
    fun poll(consumedFrames: Long): Int? {
        val id = turnId ?: return null
        if (reported) return null
        if (consumedFrames <= startFrame) return null
        reported = true
        activeTurnId = id
        activeStartFrame = startFrame
        return id
    }

    /** Frames consumed by the hardware since the active reply became audible. */
    @Synchronized
    fun progress(consumedFrames: Long): Pair<Int, Long>? {
        val id = activeTurnId ?: return null
        val elapsedFrames = (consumedFrames - activeStartFrame).coerceAtLeast(0L)
        return id to elapsedFrames
    }

    /** Whether a reply is armed and has not started yet (diagnostics). */
    @Synchronized
    fun pending(): Boolean = turnId != null && !reported
}
