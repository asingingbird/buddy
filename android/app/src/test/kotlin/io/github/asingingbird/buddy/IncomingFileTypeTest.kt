package io.github.asingingbird.buddy

import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.net.URI
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/** Gives one byte per read, as a slow provider may, and counts what it gave. */
private class TrickleStream(private val bytes: ByteArray) : InputStream() {
    var consumed = 0
        private set

    override fun read(): Int = if (consumed < bytes.size) bytes[consumed++].toInt() and 0xff else -1

    override fun read(b: ByteArray, off: Int, len: Int): Int {
        if (len == 0) return 0
        val next = read()
        if (next < 0) return -1
        b[off] = next.toByte()
        return 1
    }
}

class IncomingFileTypeTest {
    @get:Rule val temp = TemporaryFolder()

    private val inbox get() = File(temp.root, "incoming")

    /** A URI another app's provider serves, as most handed-over files are. */
    private val anotherApp = { false }

    @Test fun backupsWrittenTodayAndOlderOnesAreRecognized() {
        // The current exporter writes BDY3 followed by 0x1A.
        assertTrue(isBuddyBackupHeader(byteArrayOf(0x42, 0x44, 0x59, 0x33, 0x1a)))
        assertTrue(isBuddyBackupHeader("BDY3".toByteArray(Charsets.US_ASCII)))
        assertTrue(isBuddyBackupHeader("BDY2".toByteArray(Charsets.US_ASCII)))
    }

    @Test fun otherContentIsNotABackup() {
        for (header in listOf("{\"fo", "bdy3", "BD", "", "%PDF")) {
            assertFalse(header, isBuddyBackupHeader(header.toByteArray(Charsets.US_ASCII)))
        }
    }

    @Test fun aNonBuddyFileIsRefusedFromItsFirstBytesWithoutACopy() {
        val notes = "name,count\nnotes,1\n".toByteArray() + ByteArray(1 shl 20) { ' '.code.toByte() }
        for (name in listOf("notes.csv", "Buddy backup", "")) {
            val input = TrickleStream(notes)
            assertNull(name, copyIncomingFile(input, name, inbox))
            assertEquals(name, 3, input.consumed)
            assertTrue(name, inbox.list().isNullOrEmpty())
        }
    }

    @Test fun aBackupWithoutItsNameIsCopiedWholeAsBbk() {
        val backup = byteArrayOf(0x42, 0x44, 0x59, 0x33, 0x1a) + ByteArray(100_000) { it.toByte() }
        for (name in listOf("Buddy backup", "", "backup.zip")) {
            val copy = copyIncomingFile(TrickleStream(backup), name, inbox)!!
            assertTrue(copy.name, copy.name.endsWith(".bbk"))
            assertArrayEquals(backup, copy.readBytes())
        }
    }

    @Test fun namedAgentsSkillsServersAndBackupsAreCopiedWhateverTheyHold() {
        val named = mapOf("Helper.BS" to ".bs", "old.bbk" to ".bbk", "Tutor.JSON" to ".json")
        for ((name, suffix) in named) {
            val copy = copyIncomingFile(ByteArrayInputStream("{}".toByteArray()), name, inbox)!!
            assertTrue(copy.name, copy.name.endsWith(suffix))
            assertEquals("{}", copy.readText())
        }
    }

    @Test fun markdownAndTextSkillsAreCopiedUnderTheirOwnName() {
        // A skill without a front-matter name is named after its file.
        for (name in listOf("Tone.md", "notes.markdown", "Plan.TXT", "语气 helper.md", "Tone.md")) {
            val copy = copyIncomingFile(ByteArrayInputStream("# Skill".toByteArray()), name, inbox)!!
            assertEquals(name, copy.name)
            // Each in a folder of its own, so two of one name don't meet.
            assertEquals(inbox, copy.parentFile!!.parentFile)
            assertEquals("# Skill", copy.readText())
        }
        assertEquals(5, inbox.list()!!.size)
        val opened = receiveIncomingFile(
            "content", anotherApp, { "Tone.md" }, { ByteArrayInputStream("# Again".toByteArray()) }, inbox)
        assertEquals("openFile", opened.method)
        assertEquals("Tone.md", File(opened.argument!!).name)
    }

    @Test fun aTextSkillWhoseNameCannotNameAFileGetsAGeneratedOne() {
        val names = listOf("../Tone.md", "..\\Tone.md", "a\u0000b.md", "line\nbreak.txt",
            "长".repeat(90) + ".md")
        for (name in names) {
            val copy = copyIncomingFile(ByteArrayInputStream("# Skill".toByteArray()), name, inbox)!!
            assertEquals(name, inbox, copy.parentFile)
            assertTrue(copy.name, copy.name.startsWith("buddy-import-"))
            assertEquals(name, name.substringAfterLast('.'), copy.extension)
            assertEquals("# Skill", copy.readText())
        }
    }

    @Test fun buddysEarlierFileNamesAreNotKept() {
        // Buddy was never released with them: a share file is a .bs (owner, 2026-11-21).
        for (name in listOf("Helper.buddyagent", "tone.buddyskill", "GitHub.buddymcp")) {
            assertNull(name, copyIncomingFile(ByteArrayInputStream("{}".toByteArray()), name, inbox))
        }
        assertTrue(inbox.list().isNullOrEmpty())
    }

    @Test fun aNameWhoseOnlyDotComesFirstHasNoExtensionAsOnDesktop() {
        for (name in listOf(".md", ".markdown", ".txt", ".bs")) {
            assertNull(name, copyIncomingFile(ByteArrayInputStream("# Skill".toByteArray()), name, inbox))
            assertTrue(name, inbox.list().isNullOrEmpty())
        }
        // A backup under such a name is still known by its first bytes.
        val backup = byteArrayOf(0x42, 0x44, 0x59, 0x33, 0x1a)
        assertEquals("bbk", copyIncomingFile(ByteArrayInputStream(backup), ".bbk", inbox)!!.extension)
    }

    @Test fun aCopyThatFailsHalfwayLeavesNothing() {
        for (name in listOf("", "tone.md")) {
            val failing = object : InputStream() {
                var sent = 0
                override fun read(): Int = if (sent < 3) "BDY"[sent++].code else throw IOException("gone")
            }
            assertThrows(name, IOException::class.java) { copyIncomingFile(failing, name, inbox) }
            assertTrue(name, inbox.list().isNullOrEmpty())
        }
    }

    @Test fun aRefusedFileIsToldToDartWithItsDisplayName() {
        val pdf = { ByteArrayInputStream("%PDF-1.7".toByteArray()) }
        val refused = receiveIncomingFile("content", anotherApp, { "Meeting notes.pdf" }, pdf, inbox)
        assertEquals("fileRefused", refused.method)
        assertEquals("Meeting notes.pdf", refused.argument)
        // A provider without a display name still has its refusal told.
        val unnamed = receiveIncomingFile("content", anotherApp, { null }, pdf, inbox)
        assertEquals("fileRefused", unnamed.method)
        assertEquals("", unnamed.argument)
        assertTrue(inbox.list().isNullOrEmpty())
    }

    @Test fun aFileThatCannotBeReadIsToldToDartAsAnOpenFailure() {
        val skill = { ByteArrayInputStream("{}".toByteArray()) }
        val halfway = {
            object : InputStream() {
                var sent = 0
                override fun read(): Int = if (sent < 3) "BDY"[sent++].code else throw IOException("gone")
            }
        }
        val failures = listOf<Pair<() -> String?, () -> InputStream?>>(
            // Permission lost before the name query, no stream, a provider error, a failed copy.
            Pair({ throw SecurityException("revoked") }, skill),
            Pair({ "tone.bs" }, { null }),
            Pair({ "tone.bs" }, { throw FileNotFoundException("gone") }),
            Pair({ "Buddy backup" }, halfway),
        )
        for ((name, open) in failures) {
            val failed = receiveIncomingFile("content", anotherApp, name, open, inbox)
            assertEquals("fileOpenFailed", failed.method)
            assertNull(failed.argument)
        }
        assertTrue(inbox.list().isNullOrEmpty())
    }

    @Test fun aCopiedFileIsOpenedByDartFromItsPath() {
        val copied = receiveIncomingFile(
            "content", anotherApp, { "tone.bs" }, { ByteArrayInputStream("{}".toByteArray()) }, inbox)
        assertEquals("openFile", copied.method)
        assertEquals("{}", File(copied.argument!!).readText())
    }

    @Test fun aFileUriIsNeverReadEvenWhenItNamesBuddysOwnFiles() {
        // Another app can name Buddy's private files with an explicit intent,
        // which skips the manifest's content-only filter.
        val tokens = File(temp.root, "files/speech_models/kokoro-en/tokens.txt").apply {
            parentFile!!.mkdirs()
            writeText("$ 0\n")
        }
        for (scheme in listOf("file", null, "FILE", "android.resource")) {
            var opened = false
            val result = receiveIncomingFile(scheme, anotherApp, { tokens.name }, {
                opened = true
                tokens.inputStream()
            }, inbox)
            assertEquals("$scheme", "fileOpenFailed", result.method)
            assertFalse("$scheme", opened)
        }
        assertTrue(inbox.list().isNullOrEmpty())
        assertTrue(tokens.exists())
    }

    @Test fun aUriOfBuddysOwnProviderIsNeverRead() {
        // share_plus keeps the last file Buddy shared under its own name, and
        // image_picker's provider serves the whole cache folder.
        val shared = File(temp.root, "cache/share_plus/Tutor.bs").apply {
            parentFile!!.mkdirs()
            writeText("{}")
        }
        val lookups = listOf<() -> Boolean>({ true }, { throw SecurityException("lookup failed") })
        for (ownProvider in lookups) {
            var opened = false
            val result = receiveIncomingFile("content", ownProvider, { shared.name }, {
                opened = true
                shared.inputStream()
            }, inbox)
            assertEquals("fileOpenFailed", result.method)
            assertFalse(opened)
        }
        assertTrue(inbox.list().isNullOrEmpty())
        assertTrue(shared.exists())
    }

    @Test fun buddysOwnProvidersAreToldFromOtherApps() {
        val buddy = "io.github.asingingbird.buddy"
        val providers = mapOf(
            "io.github.asingingbird.buddy.flutter.image_provider" to buddy,
            "io.github.asingingbird.buddy.flutter.share_provider" to buddy,
            "com.android.providers.downloads.documents" to "com.android.providers.downloads",
        )
        val own = { authority: String? -> isBuddysOwnProvider(authority, buddy) { providers[it] } }
        assertTrue(own("io.github.asingingbird.buddy.flutter.image_provider"))
        assertTrue(own("io.github.asingingbird.buddy.flutter.share_provider"))
        // The resolver drops a user id before the authority; so does the check.
        assertTrue(own("0@io.github.asingingbird.buddy.flutter.share_provider"))
        assertFalse(own("com.android.providers.downloads.documents"))
        assertFalse(own("com.example.unknown"))
        assertFalse(own(null))
    }

    @Test fun aShareWhoseStreamIsNotAUriIsMalformedRatherThanACrash() {
        // java.net.URI stands in for android.net.Uri, which a JVM test can't make.
        val uri = URI("content://com.example.files/Tutor.bs")
        val named = handoffOf<URI> { uri }
        assertTrue(named is Handoff.Named)
        assertEquals(uri, (named as Handoff.Named).uri)
        assertEquals(Handoff.None, handoffOf<URI> { null })
        // A string, another Parcelable (a ComponentName, a Bundle), and an
        // extra that fails to unparcel (BadParcelableException).
        val malformed = listOf<() -> Any?>(
            { uri.toString() },
            { Any() },
            { throw IllegalStateException("unparcel") },
        )
        for (read in malformed) assertEquals(Handoff.Malformed, handoffOf<URI>(read))
    }

    @Test fun aNewLaunchClearsCopiesAnEndedOneLeftButKeepsItsOwn() {
        // Copies left when Android ended Buddy with a preview or Restore open:
        // a backup, and a Markdown skill in a folder of its own.
        val backup = copyIncomingFile(ByteArrayInputStream("BDY3 data".toByteArray()), "b.bbk", inbox)!!
        val skill = copyIncomingFile(ByteArrayInputStream("# Tone".toByteArray()), "Tone.md", inbox)!!
        clearIncomingCopies(inbox)
        assertFalse(backup.exists())
        assertFalse(skill.parentFile!!.exists())
        // The copy of this launch's file, made after the sweep, stays.
        val mine = copyIncomingFile(ByteArrayInputStream("{}".toByteArray()), "Tutor.bs", inbox)!!
        assertTrue(mine.exists())
        assertEquals(listOf(mine.name), inbox.list()!!.toList())
        // No inbox yet is nothing to do.
        clearIncomingCopies(File(temp.root, "none"))
    }

    @Test fun buddysOwnShareSheetsLeaveBuddyOut() {
        // Strings stand in for ComponentName, which a JVM test can't make.
        val buddy = "io.github.asingingbird.buddy/.MainActivity"
        assertArrayEquals(arrayOf(buddy), withOwnExcluded(null, buddy))
        assertArrayEquals(arrayOf(buddy), withOwnExcluded(emptyArray(), buddy))
        // What the sender left out stays out, and Buddy is listed once.
        assertArrayEquals(
            arrayOf("com.example/.Other", buddy),
            withOwnExcluded(arrayOf("com.example/.Other", buddy), buddy),
        )
    }
}
