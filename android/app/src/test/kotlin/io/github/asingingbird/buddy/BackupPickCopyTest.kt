package io.github.asingingbird.buddy

import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Back up & restore's picked copies and the names Restore shows (AndHandoff2 F2, N4). */
class BackupPickCopyTest {
    @get:Rule val temp = TemporaryFolder()

    private val inbox get() = File(temp.root, "incoming")

    private val backup = "BDY3".toByteArray() + byteArrayOf(0x1a) + ByteArray(300_000) { it.toByte() }

    /** Hands out [bytes] in reads of at most 4 KiB and fails a read that asks for all of them at once. */
    private class ChunkedStream(private val bytes: ByteArray) : InputStream() {
        private var at = 0

        override fun read(): Int = if (at < bytes.size) bytes[at++].toInt() and 0xff else -1

        override fun read(b: ByteArray, off: Int, len: Int): Int {
            if (at >= bytes.size) return -1
            val count = minOf(len, 4096, bytes.size - at)
            System.arraycopy(bytes, at, b, off, count)
            at += count
            return count
        }

        override fun readAllBytes(): ByteArray = throw AssertionError("the copy must stream")
    }

    @Test fun aPickedBackupIsStreamedIntoTheInboxUnderItsOwnName() {
        for (name in listOf("big-2026-11-11.bbk", "cut32.bin", "Buddy backup", "Sicherung (1).BBK")) {
            val copy = copyPickedBackup(ChunkedStream(backup), name, inbox)
            assertEquals(name, copy.name)
            // A folder of its own, as an Open with skill's, so two of one name don't meet.
            assertEquals(name, inbox, copy.parentFile!!.parentFile)
            assertArrayEquals(name, backup, copy.readBytes())
        }
        assertEquals(4, inbox.list()!!.size)
    }

    @Test fun aPickedFileIsCopiedWhateverItHoldsForRestoreToJudge() {
        val pdf = "%PDF-1.7 not a backup".toByteArray()
        val copy = copyPickedBackup(ByteArrayInputStream(pdf), "Meeting notes.pdf", inbox)
        assertEquals("Meeting notes.pdf", copy.name)
        assertArrayEquals(pdf, copy.readBytes())
    }

    @Test fun aPickedFileWithoutAUsableNameGetsAGeneratedBbk() {
        for (name in listOf(null, "", ".", "..", "../b.bbk", "a\u0000b.bbk", "line\nbreak.bbk", "长".repeat(90) + ".bbk")) {
            val copy = copyPickedBackup(ByteArrayInputStream(backup), name, inbox)
            assertEquals("$name", inbox, copy.parentFile)
            assertTrue("$name", copy.name.startsWith("buddy-import-") && copy.name.endsWith(".bbk"))
            assertArrayEquals("$name", backup, copy.readBytes())
        }
    }

    @Test fun aPickedCopyThatFailsHalfwayLeavesNothing() {
        for (name in listOf(null, "big.bbk")) {
            val failing = object : InputStream() {
                var sent = 0
                override fun read(): Int = if (sent < 3) "BDY"[sent++].code else throw IOException("gone")
            }
            assertThrows("$name", IOException::class.java) { copyPickedBackup(failing, name, inbox) }
            assertTrue("$name", inbox.list().isNullOrEmpty())
        }
    }

    @Test fun anOpenWithBackupKeepsItsNameForRestore() {
        val opened = receiveIncomingFile(
            "content", { false }, { "big-2026-11-11.bbk" }, { ByteArrayInputStream(backup) }, inbox)
        assertEquals("openFile", opened.method)
        val copy = File(opened.argument!!)
        assertEquals("big-2026-11-11.bbk", copy.name)
        assertEquals(inbox, copy.parentFile!!.parentFile)
        assertArrayEquals(backup, copy.readBytes())
        // Dart opens it as a backup by its extension, whatever its case.
        assertEquals("BBK", copyIncomingFile(ByteArrayInputStream(backup), "Old.BBK", inbox)!!.extension)
    }

    @Test fun anOpenWithBackupKnownOnlyByItsBytesStillGetsABbkName() {
        // Dart needs the extension to open it as a backup, so the name can't stay.
        val copy = copyIncomingFile(ByteArrayInputStream(backup), "backup.zip", inbox)!!
        assertEquals(inbox, copy.parentFile)
        assertTrue(copy.name, copy.name.startsWith("buddy-import-") && copy.name.endsWith(".bbk"))
    }

    @Test fun theNextLaunchSweepsPickedCopiesWithTheirFolders() {
        copyPickedBackup(ByteArrayInputStream(backup), "big.bbk", inbox)
        copyPickedBackup(ByteArrayInputStream(backup), null, inbox)
        clearIncomingCopies(inbox)
        assertTrue(inbox.list().isNullOrEmpty())
    }
}
