package io.github.asingingbird.buddy

import java.io.File
import java.io.FileNotFoundException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.Future

/**
 * The size past which Agents → Import refuses a file (`_maxImportBytes`,
 * `lib/features/agents/agent_sharing.dart`): an agent or skill is text.
 */
internal const val AGENT_IMPORT_LIMIT = 20L * 1024 * 1024

/** "BDY", the start of every Buddy backup container. */
private val backupMagic = byteArrayOf(0x42, 0x44, 0x59)

/**
 * Skills written as Markdown or plain text. One without a front-matter name is
 * named after its file, so a copy keeps the sender's name.
 */
private val textExtensions = setOf("md", "markdown", "txt")

/**
 * Names Buddy keeps: Buddy share files (`.bs`, an agent, a skill or an MCP
 * server, told apart by the JSON's `format`; owner, 2026-11-21) and backups.
 * A `.json` is kept as an agent or skill whatever it holds; Agents → Import
 * decides, as for its picker.
 */
private val buddyExtensions = setOf("bs", "bbk", "json") + textExtensions

/**
 * Whether a copy can keep [name]: one path component other than `..`, without
 * control characters, within the 255-byte limit.
 */
private fun isFileName(name: String): Boolean =
    name.isNotEmpty() && name != "." && name != ".." &&
        name.none { it == '/' || it == '\\' || it < ' ' || it == '\u007f' } &&
        name.toByteArray(Charsets.UTF_8).size <= 255

/**
 * Whether a handed-over file's copy can keep [name]: a file name (see
 * [isFileName]) with a stem before its last dot, since Dart reads no
 * extension in `.md` and opens the copy by its extension.
 */
private fun isKeptName(name: String): Boolean = name.lastIndexOf('.') > 0 && isFileName(name)

/**
 * Whether [header], the first bytes of an incoming file, start like a Buddy
 * backup. Any container version counts, as in the Linux MIME rule (`BDY` at
 * offset 0): Dart restores the current BDY3 format and explains that older
 * ones are no longer supported.
 */
internal fun isBuddyBackupHeader(header: ByteArray): Boolean =
    header.size >= backupMagic.size && backupMagic.indices.all { header[it] == backupMagic[it] }

/**
 * Copies [input], a file another app handed Buddy under the display [name],
 * into a new file in [dir], or returns null to refuse it. Buddy keeps a file
 * named as an agent, skill, MCP server or backup, and one that starts like a
 * backup (as a `.bbk`). Of any other file it reads only those first bytes, so
 * it refuses even a large one without copying it. A Markdown or text skill
 * (one without a front-matter name is named after its file) and a `.bbk`
 * (Restore shows the name) keep [name] in a folder of their own when that
 * name can name a file; other copies get a generated name. An agent, skill or
 * MCP server copy stops one byte past [AGENT_IMPORT_LIMIT], so a stream that
 * never ends can't fill the storage, and its importer refuses the copy as it
 * refuses any file over its limit (REG-247 line 25); a backup is copied
 * whole. A failed copy is deleted and its error thrown.
 */
internal fun copyIncomingFile(input: InputStream, name: String, dir: File): File? {
    val header = ByteArray(backupMagic.size)
    var size = 0
    while (size < header.size) {
        val count = input.read(header, size, header.size - size)
        if (count < 0) break
        size += count
    }
    // As on desktop, a name whose only dot comes first (".md") has no extension;
    // a backup under such a name is still known by its first bytes.
    val extension = if (name.lastIndexOf('.') > 0) name.substringAfterLast('.').lowercase() else ""
    val suffix = when {
        extension in buddyExtensions -> ".$extension"
        isBuddyBackupHeader(header.copyOf(size)) -> ".bbk"
        else -> return null
    }
    val keptName = name.takeIf { (extension in textExtensions || extension == "bbk") && isKeptName(it) }
    val limit = if (suffix == ".bbk") null else AGENT_IMPORT_LIMIT + 1
    return writeCopy(input, header.copyOf(size), keptName, suffix, dir, limit)
}

/**
 * Copies [input], the file the user picked in Back up & restore under the
 * display [name], into a new file in [dir], streamed as Open with's copies are.
 * Nothing is refused: Restore reads the copy and says when it isn't a backup
 * Buddy restores. The copy keeps [name] in a folder of its own when that name
 * can name a file, so Restore shows it, and is a generated `.bbk` otherwise. A
 * failed copy is deleted and its error thrown.
 */
internal fun copyPickedBackup(input: InputStream, name: String?, dir: File): File =
    writeCopy(input, ByteArray(0), name?.takeIf(::isFileName), ".bbk", dir, null)

/**
 * Copies [input], a file the user picked under the display [name] (a Chat
 * document, an agent or skill to import), into a new file in [dir], streamed,
 * never read whole (PLAT-23). The copy keeps [name] in a folder of its own
 * when that name can name a file, since Dart reads the file's kind and shows
 * its name from it, and is generated with [suffix] otherwise. With a [limit],
 * a file larger than that is not kept: the copy stops one byte past it, is
 * deleted, and null is returned. A failed copy is deleted and its error
 * thrown.
 */
internal fun copyPickedFile(input: InputStream, name: String?, suffix: String, dir: File, limit: Long?): File? {
    val copy = writeCopy(input, ByteArray(0), name?.takeIf(::isFileName), suffix, dir, limit?.plus(1))
    if (limit == null || copy.length() <= limit) return copy
    deleteCopy(copy, dir)
    return null
}

/**
 * Copies each of a multi-file pick's [picks] in turn with [copy], which names
 * the copy it made in [dir] by its `path` (null when none was kept). When one
 * can't be read, the copies already made are deleted, with their folders, and
 * its error is thrown: Dart gets no paths from a failed pick, so it can't
 * delete them, and nothing else would until the next process start.
 */
internal fun <T> copyPicks(picks: List<T>, dir: File, copy: (T) -> Map<String, Any?>): List<Map<String, Any?>> {
    val files = ArrayList<Map<String, Any?>>(picks.size)
    try {
        for (pick in picks) files += copy(pick)
    } catch (e: Throwable) {
        for (file in files) (file["path"] as String?)?.let { deleteCopy(File(it), dir) }
        throw e
    }
    return files
}

/**
 * Writes [header] and then the rest of [input] into a new file in [dir]: named
 * [keptName] in a folder of its own, or generated with [suffix] when there is
 * no kept name (or its folder can't be made). With a [limit], it writes no more
 * than that many bytes and stops reading there. A failed copy is deleted, with
 * its folder, and its error thrown.
 */
private fun writeCopy(
    input: InputStream, header: ByteArray, keptName: String?, suffix: String, dir: File, limit: Long?,
): File {
    dir.mkdirs()
    val folder = keptName?.let { File(dir, "buddy-import-${UUID.randomUUID()}").takeIf { it.mkdir() } }
    val copy = if (folder != null && keptName != null) File(folder, keptName) else File.createTempFile("buddy-import-", suffix, dir)
    try {
        copy.outputStream().use { output ->
            output.write(header)
            if (limit == null) input.copyTo(output) else copyAtMost(input, output, limit - header.size)
        }
    } catch (e: Throwable) {
        (folder ?: copy).deleteRecursively()
        throw e
    }
    return copy
}

/** Copies at most [max] bytes of [input] into [output], reading no further. */
private fun copyAtMost(input: InputStream, output: OutputStream, max: Long) {
    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
    var left = max
    while (left > 0) {
        val count = input.read(buffer, 0, minOf(buffer.size.toLong(), left).toInt())
        if (count < 0) return
        output.write(buffer, 0, count)
        left -= count
    }
}

/** Deletes [copy], made by [writeCopy] in [dir], with its own folder. */
private fun deleteCopy(copy: File, dir: File) {
    val folder = copy.parentFile
    if (folder != null && folder != dir) folder.deleteRecursively() else copy.delete()
}

/**
 * Empties the inbox [dir] of the copies earlier launches left: a copy is
 * deleted when its preview or Restore page closes, so one survives only when
 * Android ended Buddy while that page was open. Each Buddy engine lives and
 * dies with its activity, so when a new activity starts, no copy in the inbox
 * is still open; the activity runs this before it copies its own file. The
 * folder of picked copies ([PICKED_FOLDER]) is left alone: this sweep runs on
 * the inbox's thread, where a stalled copy can hold it until a pick of the new
 * activity has landed, so [CopyThreads.sweepPicks] empties that folder once
 * per process instead.
 */
internal fun clearIncomingCopies(dir: File) {
    dir.listFiles()?.forEach { if (it.name != PICKED_FOLDER) it.deleteRecursively() }
}

/**
 * The inbox's folder for the files the user picks (Back up & restore's backup,
 * Chat's documents, agents and skills to import), out of the launch sweep's
 * way (`incoming/picked`, which Dart's `deleteInboxCopy` knows). Dart deletes
 * each copy once it has read it (Back up & restore's when its page closes or
 * another file replaces it), Delete all data empties the folder, and the
 * process's first activity empties it of what a process death left
 * ([CopyThreads.sweepPicks]; REG-249 line 5).
 */
internal const val PICKED_FOLDER = "picked"

/**
 * The threads Buddy copies files on. Open with's and Share's copies run one at
 * a time on one thread with the inbox sweep each activity queues first
 * ([incoming]), so no sweep overtakes a copy. Each picked file is copied on a
 * thread of its own ([pick]), so a handed-over stream that stalls or never
 * ends holds no pick back, nor does another pick (REG-247 line 25).
 */
internal class CopyThreads {
    private val inbox: ExecutorService = Executors.newSingleThreadExecutor()
    private val picks: ExecutorService = Executors.newCachedThreadPool()
    private var pickSweep: Future<*>? = null

    fun incoming(copy: () -> Unit) = inbox.execute(copy)

    /**
     * Empties [dir], the folder of picked copies, of the copies earlier
     * processes left, once per process: the first call starts it and later
     * ones return the same sweep. The process's first activity calls it as it
     * starts, so a copy a process death left goes at the next launch, not at
     * that process's first pick (REG-249 line 5). No page of this process
     * has a copy open yet then; later activities never sweep it, since a page
     * may still read a copy this process made.
     */
    fun sweepPicks(dir: File): Future<*> = synchronized(this) {
        pickSweep ?: picks.submit { dir.listFiles()?.forEach { it.deleteRecursively() } }.also { pickSweep = it }
    }

    /**
     * Runs [copy], a picked file's copy into [dir], on a thread of its own,
     * once the process's sweep of [dir] ([sweepPicks]) has run.
     */
    fun pick(dir: File, copy: () -> Unit) {
        val sweep = sweepPicks(dir)
        picks.execute {
            sweep.get()
            copy()
        }
    }
}

/**
 * The components a chooser should leave out: those the sender already left out
 * ([excluded], a chooser's `EXTRA_EXCLUDE_COMPONENTS`) and [own], the activity
 * that opens it. Buddy takes agents, skills and backups by Share, so its own
 * share sheets would list Buddy itself, and Android never answers a share
 * Buddy sends to itself.
 */
internal inline fun <reified C> withOwnExcluded(excluded: Array<out C>?, own: C): Array<C> =
    (excluded.orEmpty().filter { it != own } + own).toTypedArray()

/** What Buddy tells Dart's `incoming_file` channel about a handed-over file. */
internal sealed class IncomingFile(val method: String, val argument: String?) {
    /** Copied to [path] for Dart to open. */
    class Copied(val path: String) : IncomingFile("openFile", path)

    /** Refused by [copyIncomingFile]; Dart names its kind from the display name. */
    class Refused(name: String) : IncomingFile("fileRefused", name)

    /** Couldn't be read: a provider error, or permission lost mid-share. */
    object Unreadable : IncomingFile("fileOpenFailed", null)
}

/** What an intent hands Buddy: a file's URI, nothing, or something else. */
internal sealed class Handoff<out U> {
    /** A file at [uri], read by [receiveIncomingFile]. */
    class Named<U>(val uri: U) : Handoff<U>()

    /** No file: a plain launch, or a Share that names none. */
    object None : Handoff<Nothing>()

    /** Not a URI, or an extra that can't be read: told as [IncomingFile.Unreadable]. */
    object Malformed : Handoff<Nothing>()
}

/**
 * Reads with [read] what an intent names as its file (Open with's data, a
 * Share's `EXTRA_STREAM`) and checks that it is a [U]. The sender chooses what
 * a Share's extra holds, so another Parcelable there (a ComponentName, a
 * Bundle), a string, or an extra that fails to unparcel (a class Buddy doesn't
 * have) is [Handoff.Malformed], never a crash.
 */
internal inline fun <reified U : Any> handoffOf(read: () -> Any?): Handoff<U> =
    try {
        when (val named = read()) {
            null -> Handoff.None
            is U -> Handoff.Named(named)
            else -> Handoff.Malformed
        }
    } catch (_: RuntimeException) {
        Handoff.Malformed
    }

/**
 * Whether a `content://` URI with [authority] is served by Buddy itself:
 * [packageOf] names the package of the provider an authority belongs to, and
 * [buddy] is Buddy's. Buddy would read such a URI with its own access, and its
 * providers reach its own files: image_picker's serves the whole cache folder,
 * share_plus's the last file Buddy shared. A URI can start its authority with
 * a user id (`0@…`), which the resolver drops, so the lookup drops it too.
 */
internal fun isBuddysOwnProvider(authority: String?, buddy: String, packageOf: (String) -> String?): Boolean =
    authority != null && packageOf(authority.substringAfterLast('@')) == buddy

/**
 * Reads the display [name] and the stream [open] gives for a file another app
 * handed Buddy at a URI with [scheme], and copies or refuses it into [dir] (see
 * [copyIncomingFile]). Only a `content://` URI is read: a `file://` path would
 * be opened with Buddy's own permissions, so any app could name a file only
 * Buddy can read (a model's `tokens.txt`) and have it shown in an Import
 * preview. Since Android 7 no app sends one without turning off its own
 * StrictMode check. For the same reason a URI of one of Buddy's own providers
 * ([ownProvider], see [isBuddysOwnProvider]) isn't read either. Any other
 * scheme, Buddy's own provider, and any error on the way make it
 * [IncomingFile.Unreadable].
 */
internal fun receiveIncomingFile(
    scheme: String?, ownProvider: () -> Boolean, name: () -> String?, open: () -> InputStream?, dir: File
): IncomingFile {
    if (scheme != "content") return IncomingFile.Unreadable
    return try {
        if (ownProvider()) return IncomingFile.Unreadable
        val displayName = name() ?: ""
        val input = open() ?: throw FileNotFoundException("no stream")
        val copy = input.use { copyIncomingFile(it, displayName, dir) }
        if (copy == null) IncomingFile.Refused(displayName) else IncomingFile.Copied(copy.absolutePath)
    } catch (_: Exception) {
        IncomingFile.Unreadable
    }
}
