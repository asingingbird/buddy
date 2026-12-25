package io.github.asingingbird.buddy

/**
 * The files Open with and Share handed a MainActivity that Dart hasn't taken
 * yet: the launch's and every later one ([MainActivity.onNewIntent]), while its
 * copy runs, it waits for Dart's first pull, it waits in Dart's queue behind a
 * file Dart shows (PLAT-25 line 1), or its Import confirmation or Restore
 * page is open, unanswered: Dart takes a file only once that ends, imported,
 * cancelled or closed (owner, 2026-11-29, SHARE-KILLED B). The activity
 * saves them with its state ([saved]), so one Android re-creates (it ended
 * Buddy in the background, or Don't keep activities destroyed it) hands them
 * over again ([handoffsAtStart]) and Dart shows the same confirmation again;
 * the destroyed instance's copies and Dart's queue went to its engine, which
 * went with it, and the new instance's inbox sweep deletes the copies
 * (REG-247 line 24, REG-249 line 13). Each is kept by its URI's text, or
 * null for a Share whose extra Buddy can't read, which is told as a file
 * Buddy couldn't open.
 */
internal class OwedHandoffs {
    /** One handoff, from [owe] until Dart takes it. */
    class Owed internal constructor(val uri: String?) {
        // The inbox copy Dart was handed or will be at its first pull.
        internal var path: String? = null
        // A notice that waits for Dart's first pull.
        internal var waiting = false
    }

    private val owed = ArrayList<Owed>()

    /** Starts owing Dart the file at [uri] (null: a Share Buddy can't read). */
    fun owe(uri: String?): Owed = Owed(uri).also { owed.add(it) }

    /**
     * [handoff] has reached Dart ([toDart]) or waits for Dart's first pull:
     * as the inbox copy at [path], owed until Dart takes it ([taken]), since
     * Dart may queue it behind a file it shows or show its confirmation; or,
     * with no [path], as the notice that it couldn't be opened, owed no
     * longer once Dart has it.
     */
    fun arrived(handoff: Owed, path: String?, toDart: Boolean) {
        when {
            path != null -> handoff.path = path
            toDart -> owed.remove(handoff)
            else -> handoff.waiting = true
        }
    }

    /** Dart's first pull took every notice that waited for it. */
    fun pulled() {
        owed.removeAll { it.waiting }
    }

    /**
     * Dart took the copy at [path]: the user answered its Import
     * confirmation or Restore page (imported, cancelled or closed; owner,
     * 2026-11-29, SHARE-KILLED B), or Dart dropped it unshown, so a
     * re-created activity doesn't open it again (REG-237 line 6). Until then
     * one does, and the same confirmation shows again.
     */
    fun taken(path: String) {
        owed.firstOrNull { it.path == path }?.let { owed.remove(it) }
    }

    /**
     * For the activity's saved state: each owed URI in order, "" for null.
     * Android ends an app whose saved state passes its binder limit (about
     * 1 MB), so the list keeps at most [MAX_SAVED] entries and
     * [MAX_SAVED_CHARS] characters; any left out are saved as one "", so the
     * re-created activity tells them as a file Buddy couldn't open rather
     * than dropping them silently (REG-250 line 2).
     */
    fun saved(): ArrayList<String> {
        val kept = ArrayList<String>()
        var chars = 0
        var leftOut = false
        for (handoff in owed) {
            val uri = handoff.uri.orEmpty()
            if (kept.size < MAX_SAVED - 1 && chars + uri.length <= MAX_SAVED_CHARS) {
                kept.add(uri)
                chars += uri.length
            } else {
                leftOut = true
            }
        }
        if (leftOut) kept.add("")
        return kept
    }

    companion object {
        // A content URI is well under a few hundred characters; one longer
        // than this is told as a file Buddy couldn't open ([isTooLong]).
        const val MAX_URI_CHARS = 8 * 1024

        // About 128 KiB as a Parcel (UTF-16), well under the binder limit.
        const val MAX_SAVED_CHARS = 64 * 1024
        const val MAX_SAVED = 64

        /**
         * Whether Buddy treats the handoff at [uri] as one it can't read: so
         * long a URI would fill the saved state (REG-250 line 2).
         */
        fun isTooLong(uri: String): Boolean = uri.length > MAX_URI_CHARS
    }
}

/**
 * What a MainActivity hands Dart as it starts: null for the file its launching
 * intent names, else the URIs (null: one Buddy can't read) to hand over again.
 * A new activity hands over its launch's file, unless Recents replayed the
 * intent of a task Open with or Share started ([fromHistory]), whose file Dart
 * already had (REG-237 line 6). One Android re-created with [saved] state
 * ([OwedHandoffs.saved]) hands over only what the destroyed instance still
 * owed Dart, its launch's file and the later ones alike, never its launching
 * intent again (REG-247 line 24, REG-249 line 13).
 */
internal fun handoffsAtStart(saved: List<String>?, fromHistory: Boolean): List<String?>? = when {
    saved != null -> saved.map { it.ifEmpty { null } }
    fromHistory -> emptyList()
    else -> null
}
