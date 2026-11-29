package com.niyatway.biblecompanion

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class ReplyStartTrackerTest {
    @Test
    fun threeNaturallyDrainingRepliesOnOneTrackEachReportOnce() {
        val tracker = ReplyStartTracker()
        var written = 0L
        var head = 0L
        val reported = mutableListOf<Int>()
        for (turn in 1..3) {
            tracker.begin(turn, written)
            written += 4800 // 200 ms of reply audio
            // Head walks through the reply and drains it fully; no flush.
            while (head < written) {
                head += 1200
                tracker.poll(head)?.let { reported += it }
            }
            // Idle polls after the drain report nothing more.
            assertNull(tracker.poll(head))
        }
        assertEquals(listOf(1, 2, 3), reported)
    }

    @Test
    fun replyReportsOnlyWhenTheHeadReachesItsOwnAudio() {
        val tracker = ReplyStartTracker()
        // Previous reply's 9600 frames are still queued when the next begins.
        tracker.begin(7, 9600)
        assertNull(tracker.poll(4800))
        assertNull(tracker.poll(9600))
        assertEquals(7, tracker.poll(9601))
        assertNull(tracker.poll(12000))
    }

    @Test
    fun lateCallbackAfterInterruptionNeverReports() {
        val tracker = ReplyStartTracker()
        tracker.begin(4, 0)
        tracker.reset() // barge-in flush before the head moved
        assertNull(tracker.poll(5000))
        // The replacement is armed in the new epoch and reports itself only.
        tracker.begin(5, 0)
        assertEquals(5, tracker.poll(10))
    }

    @Test
    fun genuinelyStalledReplyNeverReports() {
        val tracker = ReplyStartTracker()
        tracker.begin(9, 2400)
        repeat(100) { assertNull(tracker.poll(2400)) }
        assertEquals(true, tracker.pending())
    }

    @Test
    fun progressTracksConsumedFramesAfterAudibleAndClearsOnReset() {
        val tracker = ReplyStartTracker()
        tracker.begin(11, 2400)
        // Before audible start, no progress is reported.
        assertNull(tracker.progress(2400))
        assertEquals(11, tracker.poll(2401))
        assertEquals(11 to 1L, tracker.progress(2401))
        assertEquals(11 to 12000L, tracker.progress(14400))
        tracker.reset()
        assertNull(tracker.progress(20000))
    }

    @Test
    fun shortFirstReplyAfterReconnectResetReportsInFreshEpoch() {
        val tracker = ReplyStartTracker()
        tracker.begin(1, 0)
        assertEquals(1, tracker.poll(240))
        assertEquals(1 to 12000L, tracker.progress(12000))

        // Reconnect resets the tracker for the fresh AudioTrack epoch.
        tracker.reset()
        assertNull(tracker.poll(12001))
        assertNull(tracker.progress(12001))

        // Short one-word reply (~200 ms = 4800 frames) on the fresh track.
        tracker.begin(2, 0)
        assertNull(tracker.poll(0))
        assertEquals(2, tracker.poll(120))
        assertEquals(2 to 120L, tracker.progress(120))
        assertEquals(2 to 4800L, tracker.progress(4800))
        assertNull(tracker.poll(4800))
    }
}
