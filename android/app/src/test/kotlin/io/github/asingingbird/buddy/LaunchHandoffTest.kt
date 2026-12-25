package io.github.asingingbird.buddy

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * What a MainActivity Android re-created (it ended Buddy in the background, or
 * Don't keep activities destroyed it) hands Dart: every file Open with or Share
 * brought that Dart hadn't taken yet, the launch's (REG-247 line 24), one
 * opened while Buddy ran (onNewIntent, REG-249 line 13), one waiting in
 * Dart's queue behind a file it shows (PLAT-25 line 1) and one whose Import
 * confirmation or Restore page is open (SHARE-KILLED B), and none Dart took
 * (REG-237 line 6). Each step is what MainActivity does: `owe` as a handoff
 * arrives, `arrived` as its copy lands (a path) or its notice goes (none),
 * `pulled` at Dart's first pull, `taken` when Dart tells it the user answered
 * a copy's confirmation (or Dart dropped it unshown), `saved` into the saved
 * state, and [handoffsAtStart] as an activity starts.
 */
class LaunchHandoffTest {
    private val launch = "content://files/document/launch.bbk"
    private val later = "content://files/document/later.pdf"
    private val launchCopy = "/cache/incoming/launch.bbk"
    private val laterCopy = "/cache/incoming/later.pdf"

    @Test fun aNewLaunchHandsItsFileOverUnlessRecentsReplaysIt() {
        assertNull(handoffsAtStart(saved = null, fromHistory = false))
        assertEquals(emptyList<String?>(), handoffsAtStart(saved = null, fromHistory = true))
    }

    @Test fun aFileOpenedWhileBuddyRunsIsHandedOverAgainWhenItsCopyWentWithTheActivity() {
        val destroyed = OwedHandoffs()
        val first = destroyed.owe(launch)
        destroyed.arrived(first, launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.taken(launchCopy)
        // Open with while Buddy runs; Android destroys the activity mid-copy.
        destroyed.owe(later)
        val saved = destroyed.saved()
        assertEquals(listOf(later), handoffsAtStart(saved, fromHistory = false))
        // Recents reopening the task the launch's Open with started.
        assertEquals(listOf(later), handoffsAtStart(saved, fromHistory = true))
    }

    @Test fun aRecreatedActivityHandsOverALaunchFileDartNeverGot() {
        val destroyed = OwedHandoffs()
        destroyed.owe(launch)
        assertEquals(listOf(launch), handoffsAtStart(destroyed.saved(), fromHistory = false))
        assertEquals(listOf(launch), handoffsAtStart(destroyed.saved(), fromHistory = true))
    }

    @Test fun filesWaitingForDartsFirstPullAreOwedUntilDartTakesThem() {
        val destroyed = OwedHandoffs()
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.arrived(destroyed.owe(later), laterCopy, toDart = false)
        assertEquals(listOf(launch, later), handoffsAtStart(destroyed.saved(), fromHistory = false))
        destroyed.pulled()
        assertEquals(listOf(launch, later), handoffsAtStart(destroyed.saved(), fromHistory = false))
        destroyed.taken(launchCopy)
        destroyed.taken(laterCopy)
        assertEquals(emptyList<String?>(), handoffsAtStart(destroyed.saved(), fromHistory = false))
    }

    @Test fun aRecreatedActivityNeverOpensAFileDartTook() {
        val destroyed = OwedHandoffs()
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.taken(launchCopy)
        destroyed.arrived(destroyed.owe(later), laterCopy, toDart = true)
        destroyed.taken(laterCopy)
        assertEquals(emptyList<String?>(), handoffsAtStart(destroyed.saved(), fromHistory = false))
        assertEquals(emptyList<String?>(), handoffsAtStart(destroyed.saved(), fromHistory = true))
    }

    /**
     * PLAT-25 line 1: a Share sent while Restore shows a backup reaches Dart,
     * which queues it behind the backup; Android re-creates the activity
     * before Restore is closed, and the Share is handed over again, while the
     * backup Dart took isn't.
     */
    @Test fun aFileQueuedInDartIsHandedOverAgainAfterReCreation() {
        val destroyed = OwedHandoffs()
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.taken(launchCopy)
        destroyed.arrived(destroyed.owe(later), laterCopy, toDart = true)
        assertEquals(listOf(later), handoffsAtStart(destroyed.saved(), fromHistory = false))
        // Another copy at a path Dart takes doesn't settle this one.
        destroyed.taken("/cache/incoming/other.pdf")
        assertEquals(listOf(later), handoffsAtStart(destroyed.saved(), fromHistory = true))
    }

    /**
     * SHARE-KILLED B (owner, 2026-11-29): Dart tells the runner `fileTaken`
     * only when a file's Import confirmation or Restore page ends, not when
     * it opens. A Share whose confirmation is open when Android ends Buddy is
     * handed over again, whether Recents or the launcher brings Buddy back,
     * and again through a second re-creation before the user answers it;
     * once answered, it never is (REG-237 line 6), while the launch's backup
     * answered before it stays answered.
     */
    @Test fun aFileWhoseConfirmationIsOpenIsHandedOverAgainUntilAnswered() {
        val agent = "content://files/document/Tutor.bs"
        val agentCopy = "/cache/incoming/Tutor.bs"
        val destroyed = OwedHandoffs()
        // The launch's backup: Restore shows it and the user restores it.
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.taken(launchCopy)
        // A Share while Buddy runs: Dart shows its Import confirmation and
        // tells the runner nothing yet. Android ends Buddy.
        destroyed.arrived(destroyed.owe(agent), agentCopy, toDart = true)
        val saved = destroyed.saved()
        assertEquals(listOf(agent), handoffsAtStart(saved, fromHistory = true))
        assertEquals(listOf(agent), handoffsAtStart(saved, fromHistory = false))

        // The re-created activity copies it again and hands it to Dart's
        // first pull, which shows the same confirmation; Android ends Buddy
        // again before the user answers.
        val again = handoffsAtStart(saved, fromHistory = true)!!
        val recreated = OwedHandoffs()
        val recopy = "/cache/incoming/Tutor-2.bs"
        again.forEach { recreated.arrived(recreated.owe(it), recopy, toDart = false) }
        recreated.pulled()
        // The destroyed instance's copy path settles nothing here.
        recreated.taken(agentCopy)
        assertEquals(listOf(agent), handoffsAtStart(recreated.saved(), fromHistory = true))

        // The user answers it (imported, cancelled or closed).
        recreated.taken(recopy)
        assertEquals(emptyList<String?>(), handoffsAtStart(recreated.saved(), fromHistory = true))
        assertEquals(emptyList<String?>(), handoffsAtStart(recreated.saved(), fromHistory = false))
    }

    /**
     * SHARE-KILLED B: a backup whose Restore page is open stays owed, and a
     * Share that arrives meanwhile waits behind it in Dart's queue; both are
     * handed over again, in order, so Restore shows the backup again first.
     */
    @Test fun anOpenRestorePageAndTheShareQueuedBehindItAreBothHandedOverAgain() {
        val agent = "content://files/document/Tutor.bs"
        val destroyed = OwedHandoffs()
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.arrived(destroyed.owe(agent), "/cache/incoming/Tutor.bs", toDart = true)
        assertEquals(listOf(launch, agent), handoffsAtStart(destroyed.saved(), fromHistory = true))
        // Restore closes: only the queued Share is still owed.
        destroyed.taken(launchCopy)
        assertEquals(listOf(agent), handoffsAtStart(destroyed.saved(), fromHistory = true))
    }

    @Test fun aNoticeIsOwedUntilDartHasIt() {
        val told = OwedHandoffs()
        told.arrived(told.owe(later), null, toDart = true)
        assertEquals(emptyList<String?>(), handoffsAtStart(told.saved(), fromHistory = false))
        val waiting = OwedHandoffs()
        waiting.arrived(waiting.owe(null), null, toDart = false)
        assertEquals(listOf<String?>(null), handoffsAtStart(waiting.saved(), fromHistory = false))
        waiting.pulled()
        assertEquals(emptyList<String?>(), handoffsAtStart(waiting.saved(), fromHistory = false))
    }

    @Test fun aShareBuddyCouldNotReadIsStillToldAfterReCreation() {
        val destroyed = OwedHandoffs()
        destroyed.owe(null)
        assertEquals(listOf<String?>(null), handoffsAtStart(destroyed.saved(), fromHistory = false))
    }

    @Test fun aFileHandedOverAgainStaysOwedThroughAnotherReCreation() {
        val destroyed = OwedHandoffs()
        destroyed.arrived(destroyed.owe(launch), launchCopy, toDart = false)
        destroyed.pulled()
        destroyed.taken(launchCopy)
        destroyed.owe(later)
        destroyed.owe(null)
        val again = handoffsAtStart(destroyed.saved(), fromHistory = false)!!
        val recreated = OwedHandoffs()
        again.forEach { recreated.owe(it) }
        assertEquals(listOf(later, null), handoffsAtStart(recreated.saved(), fromHistory = false))
    }

    /**
     * REG-250 line 2: a hostile app whose provider never answers shares two
     * URIs of 300,000 characters; both stay owed. Saved whole they made
     * about 1.2 MB as a Parcel, past the binder limit, so Buddy ended when
     * the user left it. Now the saved state stays small, and what is left
     * out is told as a file Buddy couldn't open.
     */
    @Test fun theSavedListStaysUnderTheBinderLimitAndTellsWhatItLeavesOut() {
        val owed = OwedHandoffs()
        owed.owe(launch)
        owed.owe("content://evil.provider/" + "a".repeat(300_000))
        owed.owe("content://evil.provider/" + "b".repeat(300_000))
        val saved = owed.saved()
        assertTrue("saved ${parcelBytes(saved)} bytes", parcelBytes(saved) < 256 * 1024)
        assertEquals(listOf(launch, null), handoffsAtStart(saved, fromHistory = false))

        // Many owed files of an ordinary length: as many as fit, then one
        // notice for the rest.
        val many = OwedHandoffs()
        val uris = List(500) { "content://files/document/" + "x".repeat(400) + it }
        uris.forEach { many.owe(it) }
        val kept = many.saved()
        assertEquals(OwedHandoffs.MAX_SAVED, kept.size)
        assertTrue("saved ${parcelBytes(kept)} bytes", parcelBytes(kept) < 256 * 1024)
        assertEquals("", kept.last())
        assertEquals(uris.take(kept.size - 1), kept.dropLast(1))

        // Nothing left out: no notice.
        val few = OwedHandoffs()
        few.owe(launch)
        few.owe(later)
        assertEquals(listOf(launch, later), few.saved())
    }

    @Test fun aUriTooLongToSaveIsToldAsUnreadable() {
        assertFalse(OwedHandoffs.isTooLong(launch))
        assertFalse(OwedHandoffs.isTooLong("content://files/" + "a".repeat(4_000)))
        assertTrue(OwedHandoffs.isTooLong("content://evil.provider/" + "a".repeat(300_000)))
    }

    // Parcel.writeString: an int length, then UTF-16 with a terminating NUL,
    // padded to 4 bytes; plus the list's int count.
    private fun parcelBytes(list: List<String>): Int =
        4 + list.sumOf { 4 + ((2 * (it.length + 1) + 3) / 4) * 4 }
}
