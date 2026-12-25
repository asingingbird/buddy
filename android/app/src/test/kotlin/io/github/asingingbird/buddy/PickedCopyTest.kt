package io.github.asingingbird.buddy

import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.util.concurrent.CompletableFuture
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * REG-247 line 25 (a stalled or endless handed-over stream held the backup
 * picker and could fill the storage) and PLAT-23 (Chat's and the imports'
 * pickers read whole files into memory).
 */
class PickedCopyTest {
    @get:Rule val temp = TemporaryFolder()

    private val inbox get() = File(temp.root, "incoming")
    private val picked get() = File(inbox, PICKED_FOLDER)

    // Released at the end of each test, so no copy thread stays blocked.
    private val release = CountDownLatch(1)

    @After fun releaseStreams() = release.countDown()

    /** Sends [bytes] zero bytes, then blocks until the test ends, as a stalled or endless share does. */
    private inner class StallingStream(private val bytes: Long) : InputStream() {
        private var sent = 0L

        override fun read(): Int {
            val buffer = ByteArray(1)
            return if (read(buffer, 0, 1) < 0) -1 else buffer[0].toInt()
        }

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (sent >= bytes) {
                release.await()
                return -1
            }
            val count = minOf(len.toLong(), bytes - sent).toInt()
            b.fill(0, off, off + count)
            sent += count
            return count
        }
    }

    private val backup = "BDY3".toByteArray() + ByteArray(100_000) { it.toByte() }

    @Test(timeout = 20_000)
    fun aStalledShareHoldsNoBackupPick() {
        val threads = CopyThreads()
        val shareStarted = CountDownLatch(1)
        threads.incoming {
            shareStarted.countDown()
            copyIncomingFile(StallingStream(1024), "Tutor.bs", inbox)
        }
        assertTrue(shareStarted.await(5, TimeUnit.SECONDS))
        val pick = CompletableFuture<File>()
        threads.pick(picked) { pick.complete(copyPickedBackup(ByteArrayInputStream(backup), "big.bbk", picked)) }
        val copy = pick.get(5, TimeUnit.SECONDS)
        assertEquals("big.bbk", copy.name)
        assertArrayEquals(backup, copy.readBytes())
    }

    @Test(timeout = 20_000)
    fun aStalledPickHoldsNoOtherPick() {
        val threads = CopyThreads()
        threads.pick(picked) { copyPickedBackup(StallingStream(1024), "stuck.bbk", picked) }
        val pick = CompletableFuture<File>()
        threads.pick(picked) { pick.complete(copyPickedBackup(ByteArrayInputStream(backup), "big.bbk", picked)) }
        assertEquals("big.bbk", pick.get(5, TimeUnit.SECONDS).name)
    }

    @Test(timeout = 20_000)
    fun anEndlessAgentShareStopsJustPastTheImportLimit() {
        for (name in listOf("Tutor.bs", "Vocab.bs", "notes.json", "Tone.md", "plan.txt")) {
            // 50 MiB and then no end: the copy must not wait for one.
            val copy = copyIncomingFile(StallingStream(50L * 1024 * 1024), name, inbox)!!
            // Agents → Import refuses a file over its limit, so it refuses this copy.
            assertEquals(name, AGENT_IMPORT_LIMIT + 1, copy.length())
            copy.delete()
        }
    }

    @Test fun anAgentAtTheImportLimitIsCopiedWhole() {
        val agent = ByteArray(AGENT_IMPORT_LIMIT.toInt()) { 'a'.code.toByte() }
        val copy = copyIncomingFile(ByteArrayInputStream(agent), "Tutor.bs", inbox)!!
        assertEquals(AGENT_IMPORT_LIMIT, copy.length())
    }

    @Test fun aSharedBackupIsStillCopiedWhole() {
        val big = "BDY3".toByteArray() + ByteArray((AGENT_IMPORT_LIMIT + 4096).toInt())
        assertEquals(big.size.toLong(), copyIncomingFile(ByteArrayInputStream(big), "big.bbk", inbox)!!.length())
        assertEquals(big.size.toLong(), copyIncomingFile(ByteArrayInputStream(big), "unnamed", inbox)!!.length())
    }

    @Test fun theLaunchSweepLeavesPickedCopies() {
        val pick = copyPickedBackup(ByteArrayInputStream(backup), "big.bbk", picked)
        copyIncomingFile(ByteArrayInputStream(backup), "old.bbk", inbox)
        clearIncomingCopies(inbox)
        assertTrue(pick.exists())
        assertEquals(listOf(PICKED_FOLDER), inbox.list()!!.toList())
    }

    @Test(timeout = 20_000)
    fun theFirstPickSweepsEarlierProcessesPicksAndLaterOnesKeepTheirs() {
        val left = copyPickedBackup(ByteArrayInputStream(backup), "left.bbk", picked)
        val threads = CopyThreads()
        val first = CompletableFuture<File>()
        threads.pick(picked) { first.complete(copyPickedBackup(ByteArrayInputStream(backup), "first.bbk", picked)) }
        val firstCopy = first.get(5, TimeUnit.SECONDS)
        assertFalse(left.exists())
        val second = CompletableFuture<File>()
        threads.pick(picked) { second.complete(copyPickedBackup(ByteArrayInputStream(backup), "second.bbk", picked)) }
        second.get(5, TimeUnit.SECONDS)
        assertTrue("a page may still read it", firstCopy.exists())
    }

    /** REG-249 line 5: the process's first activity sweeps before any pick, once. */
    @Test(timeout = 20_000)
    fun theProcessStartSweepEmptiesEarlierPicksBeforeAnyPickAndOnlyOnce() {
        val left = copyPickedFile(ByteArrayInputStream(backup), "Report.pdf", ".pdf", picked, null)!!
        val threads = CopyThreads()
        threads.sweepPicks(picked).get(5, TimeUnit.SECONDS)
        assertFalse("a process death's copy goes at launch", left.exists())
        assertTrue(picked.list().isNullOrEmpty())
        val pick = CompletableFuture<File>()
        threads.pick(picked) { pick.complete(copyPickedBackup(ByteArrayInputStream(backup), "big.bbk", picked)) }
        val copy = pick.get(5, TimeUnit.SECONDS)
        // A second activity of the same process: no sweep under its pages.
        threads.sweepPicks(picked).get(5, TimeUnit.SECONDS)
        assertTrue("a page may still read it", copy.exists())
    }

    @Test fun aPickedDocumentIsStreamedUnderItsName() {
        val pdf = "%PDF-1.7".toByteArray() + ByteArray(300_000)
        val copy = copyPickedFile(ByteArrayInputStream(pdf), "Report 2026.pdf", ".pdf", picked, 20L * 1024 * 1024)!!
        assertEquals("Report 2026.pdf", copy.name)
        assertEquals(picked, copy.parentFile!!.parentFile)
        assertArrayEquals(pdf, copy.readBytes())
        // No usable name: a generated one with the type's extension.
        val unnamed = copyPickedFile(ByteArrayInputStream(pdf), null, ".pdf", picked, null)!!
        assertTrue(unnamed.name, unnamed.name.startsWith("buddy-import-") && unnamed.name.endsWith(".pdf"))
    }

    @Test(timeout = 20_000)
    fun aPickedFileOfUnknownSizeOverTheLimitIsReadOnlyJustPastItAndNotKept() {
        val limit = 1024L * 1024
        for (name in listOf("big.pdf", null)) {
            assertNull(copyPickedFile(StallingStream(64L * 1024 * 1024), name, ".pdf", picked, limit))
        }
        assertTrue(picked.list().isNullOrEmpty())
        val exact = copyPickedFile(ByteArrayInputStream(ByteArray(limit.toInt())), "exact.pdf", ".pdf", picked, limit)
        assertEquals(limit, exact!!.length())
    }

    @Test fun aPickWhoseLaterFileCantBeReadLeavesNoneOfItsCopies() {
        val pdf = "%PDF-1.7".toByteArray() + ByteArray(1000)
        // Another pick's copy, which Dart may still be reading.
        val other = copyPickedFile(ByteArrayInputStream(pdf), "Other.pdf", ".pdf", picked, null)!!
        val made = mutableListOf<File>()
        val picks = listOf("Report.pdf", null, "big.pdf", "gone.pdf")
        val error = assertThrows(FileNotFoundException::class.java) {
            copyPicks(picks, picked) { name ->
                when (name) {
                    "gone.pdf" -> throw FileNotFoundException("revoked")
                    // Over the limit: no copy kept, as pickedFile names it.
                    "big.pdf" -> mapOf("name" to name, "path" to null, "size" to 2L)
                    else -> {
                        val copy = copyPickedFile(ByteArrayInputStream(pdf), name, ".pdf", picked, null)!!
                        made += copy
                        mapOf("name" to name, "path" to copy.absolutePath, "size" to copy.length())
                    }
                }
            }
        }
        assertEquals("revoked", error.message)
        assertEquals(2, made.size)
        for (copy in made) assertFalse(copy.path, copy.exists())
        // Only the other pick's copy (in its own folder) is left.
        assertEquals(listOf(other.parentFile!!.name), picked.list()!!.toList())
        assertArrayEquals(pdf, other.readBytes())
        // A pick that reads names every copy, as before.
        val files = copyPicks(listOf("A.pdf", "B.pdf"), picked) { name ->
            val copy = copyPickedFile(ByteArrayInputStream(pdf), name, ".pdf", picked, null)!!
            mapOf("name" to name, "path" to copy.absolutePath, "size" to copy.length())
        }
        assertEquals(listOf("A.pdf", "B.pdf"), files.map { it["name"] })
        assertTrue(files.all { File(it["path"] as String).exists() })
    }
}
