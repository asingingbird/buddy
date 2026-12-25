package io.github.asingingbird.buddy

import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.print.HtmlPdfWriter
import android.view.WindowManager
import android.webkit.MimeTypeMap
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileNotFoundException

class MainActivity : FlutterActivity() {
    private val channelName = "incoming_file"
    private var channel: MethodChannel? = null
    // This engine's background-replies channel (StreamBackgroundService).
    private var streamBackground: MethodChannel? = null
    private val pendingPaths = java.util.ArrayDeque<String>()
    // A refused or unreadable file before Dart's first pull, told at that pull.
    private var noticeBeforeDart: IncomingFile? = null
    private var dartReady = false
    // Null for a new activity; for one Android re-created with saved state (it
    // ended Buddy in the background, or "Don't keep activities" destroyed
    // it), the handoffs the destroyed instance still owed Dart.
    private var savedOwed: List<String>? = null
    // The handoffs Dart hasn't taken yet: their copies run, they wait for
    // Dart's first pull, they wait in Dart's queue, or their Import
    // confirmation or Restore page is open (SHARE-KILLED B).
    private val owed = OwedHandoffs()
    // The reply Back up & restore's picker (pickBackup) or a file picker
    // (pickFiles) owes Dart while the document picker is open, and the size
    // pickFiles keeps files up to.
    private var pickReply: MethodChannel.Result? = null
    private var pickLimit: Long? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Set before super.onCreate, which calls configureFlutterEngine.
        savedOwed = savedInstanceState?.let { it.getStringArrayList(OWED_HANDOFFS) ?: emptyList<String>() }
        // Queued before super.onCreate, so it runs before the copy of the file
        // this launch's Open with or Share hands over.
        copies.incoming { clearIncomingCopies(File(cacheDir, "incoming")) }
        // Once per process: the picked copies an earlier process left
        // (REG-249 line 5).
        copies.sweepPicks(File(cacheDir, "incoming/$PICKED_FOLDER"))
        super.onCreate(savedInstanceState)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putStringArrayList(OWED_HANDOFFS, owed.saved())
    }

    // Every share sheet Buddy opens (share_plus starts its chooser from this
    // activity) leaves Buddy out: Buddy takes files by Share, and Android
    // never answers a share Buddy sends to itself, so share_plus would wait
    // for good. Android 7+ honours EXTRA_EXCLUDE_COMPONENTS.
    override fun startActivityForResult(intent: Intent, requestCode: Int, options: Bundle?) {
        if (intent.action == Intent.ACTION_CHOOSER) {
            val excluded = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableArrayExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, ComponentName::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableArrayExtra(Intent.EXTRA_EXCLUDE_COMPONENTS)
                    ?.filterIsInstance<ComponentName>()?.toTypedArray()
            }
            intent.putExtra(Intent.EXTRA_EXCLUDE_COMPONENTS, withOwnExcluded(excluded, componentName))
        }
        super.startActivityForResult(intent, requestCode, options)
    }

    // This activity is exported (the launcher and Open with need it), so any
    // installed app can start it with the extras FlutterActivity reads from
    // the launching intent. Buddy takes none of them and fixes each to what a
    // plain launch gets: `dart_entrypoint_args` would reach Dart's main as
    // paths to open and delete, `route` would open any page (Call included),
    // `dart_entrypoint` would run another Dart function, `cached_engine_id` and
    // `cached_engine_group_id` naming no cached engine end the launch with an
    // exception, `destroy_engine_with_activity` would keep the engine alive,
    // `background_mode` would make the window transparent, and
    // `enable_state_restoration` would turn restoration off. Files arrive only
    // through the incoming_file channel below.
    override fun getDartEntrypointArgs(): List<String>? = null

    override fun getInitialRoute(): String = "/"

    override fun getDartEntrypointFunctionName(): String = "main"

    override fun getCachedEngineId(): String? = null

    override fun getCachedEngineGroupId(): String? = null

    override fun shouldDestroyEngineWithHost(): Boolean = true

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.opaque

    override fun shouldRestoreAndSaveState(): Boolean = true

    // Back at Chat's root, which no page of Buddy's takes, reaches the system
    // as SystemNavigator.pop, which Flutter answers by finishing this activity:
    // with shouldDestroyEngineWithHost, the engine went with it, and so did
    // every reply, call, download or drawing still running (Android 15 and
    // older; Android 16 sends Buddy to the background there itself, before
    // Flutter hears of it). So Back sends Buddy to the background on every
    // Android, as Home does: nothing stops, and Buddy opens again as it was
    // left (owner, 2026-11-30, APP-33 A). Quit on the start-up screens closes
    // Buddy through buddy/app's "quit" instead (configureFlutterEngine).
    override fun popSystemNavigator(): Boolean {
        moveTaskToBack(true)
        return true
    }

    // Engine flags (`enable-impeller`, `trace-startup`, `dart-flags`, …) from
    // the intent stay for `flutter run` in debug and profile builds, not
    // release builds. Flutter 3.50 drops them in release itself, and reads
    // `enable-software-rendering` there as off; this keeps the guarantee in
    // Buddy's own code. getFlutterEngineFlags replaced the deprecated
    // getFlutterShellArgs, whose override Flutter warns about at every launch.
    override fun getFlutterEngineFlags(): List<String> =
        if (io.flutter.BuildConfig.RELEASE) emptyList() else super.getFlutterEngineFlags()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ChatImageThumbnail.register(flutterEngine.dartExecutor.binaryMessenger)
        SystemFonts.register(flutterEngine.dartExecutor.binaryMessenger)
        streamBackground = StreamBackgroundService.register(this, flutterEngine.dartExecutor.binaryMessenger)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getPendingFile" -> {
                    dartReady = true
                    result.success(pendingPaths.pollFirst())
                    // Files kept after the first (a re-created activity hands
                    // over all it still owed) go as they would now.
                    while (true) {
                        val file = IncomingFile.Copied(pendingPaths.pollFirst() ?: break)
                        channel?.invokeMethod(file.method, file.argument)
                    }
                    noticeBeforeDart?.let {
                        noticeBeforeDart = null
                        channel?.invokeMethod(it.method, it.argument)
                    }
                    owed.pulled()
                }
                // Dart took a copy (PLAT-25 line 1): the user answered its
                // Import confirmation or Restore page, or Dart dropped it
                // unshown (SHARE-KILLED B).
                "fileTaken" -> {
                    (call.arguments as? String)?.let { owed.taken(it) }
                    result.success(null)
                }
                "pickBackup" -> pickBackup(result)
                "pickFiles" -> pickFiles(call, result)
                else -> result.notImplemented()
            }
        }
        // Recents reopens a task that Open with or Share started by replaying
        // that intent (with FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY), and Android
        // recreates an activity it ended in the background with that intent
        // and its saved state. The file was handed over the first time, so
        // neither opens it again (REG-237 line 6); a re-created activity hands
        // over instead what the destroyed instance saved it still owed Dart,
        // its launch's file or one onNewIntent brought while Buddy ran (REG-247
        // line 24, REG-249 line 13), a file whose confirmation was open
        // included (SHARE-KILLED B).
        val fromHistory = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        val again = handoffsAtStart(savedOwed, fromHistory)
        if (again == null) {
            handleIntent(intent)
        } else {
            for (uri in again) hand(if (uri == null) Handoff.Malformed else Handoff.Named(Uri.parse(uri)))
        }
        // The share screen's PDF, printed from its web page (html_pdf.dart).
        // Both are files Dart names: as channel bytes a large share's page
        // or PDF went whole into the Java heap and ended Buddy (PLAT-38).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "html_pdf")
            .setMethodCallHandler { call, result ->
                val page = call.argument<String>("page")
                val pdf = call.argument<String>("pdf")
                if (call.method != "print" || page == null || pdf == null) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                HtmlPdfWriter(this).print(File(page), File(pdf)) { pages, error ->
                    if (error == null) {
                        result.success(mapOf("pages" to pages))
                    } else {
                        result.error("not_printed", error, null)
                    }
                }
            }
        // Quit on the start-up screens (database recovery, "already
        // running"), the one place Buddy closes itself on Android: Back no
        // longer does (popSystemNavigator, APP-33 A).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "buddy/app")
            .setMethodCallHandler { call, result ->
                if (call.method == "quit") {
                    result.success(null)
                    finish()
                } else {
                    result.notImplemented()
                }
            }
        // The ABIs this device runs, best first, which an .apk build's
        // Download version reads to mark the APK best for it and grey out
        // those it can't run (lib/services/update/device_abis.dart, CH-10).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "buddy/device_abis")
            .setMethodCallHandler { call, result ->
                if (call.method == "supportedAbis") {
                    result.success(Build.SUPPORTED_ABIS.toList())
                } else {
                    result.notImplemented()
                }
            }
        // A live call keeps the screen on, so the phone's auto-lock doesn't
        // pause it mid-conversation; it may sleep again once the call pauses
        // or ends (owner, 2026-11-30, CALL-57 A;
        // lib/services/screen_awake.dart). The flag holds only while this
        // window shows.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "buddy/screen_awake")
            .setMethodCallHandler { call, result ->
                val on = call.arguments as? Boolean
                if (call.method != "keepOn" || on == null) {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (on) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        streamBackground?.let { StreamBackgroundService.unregister(applicationContext, it) }
        streamBackground = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        StreamBackgroundService.onRequestPermissionsResult(this, requestCode, permissions, grantResults)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIntent(intent)
    }

    /**
     * Back up & restore's Choose backup file… and Change file…. file_selector
     * reads the whole picked file into memory and copies it twice more for
     * Dart, so a backup of a few dozen MiB ended Buddy with an OutOfMemoryError.
     * Buddy opens the document picker itself and streams the picked file into
     * its inbox, as Open with does (see [onActivityResult]).
     */
    private fun pickBackup(result: MethodChannel.Result) {
        // The type file_selector asked for: Android knows no MIME type for .bbk.
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("application/octet-stream")
        startPick(intent, PICK_BACKUP_REQUEST, null, result)
    }

    /**
     * Chat's, the Workshop's and agent Test's File, Agents → Import and the
     * skill editor's import (`lib/ui/file_picking.dart`), which file_selector
     * would read whole into memory, ending Buddy for a file of a few dozen MiB
     * or several smaller ones (PLAT-23). It opens the document picker as
     * file_selector did, for the `mimeTypes` and `extensions` of the call's
     * type group, `multiple` when it takes several files, and streams each
     * picked file into the inbox; one larger than the call's `limit` is not
     * copied (see [pickedFile]).
     */
    private fun pickFiles(call: MethodCall, result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
        if (call.argument<Boolean>("multiple") == true) intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        // As file_selector sets them: its type group's MIME types and those of
        // its extensions, "*/*" with the list when there are several.
        val extensions = call.argument<List<String>>("extensions").orEmpty()
        val types = (call.argument<List<String>>("mimeTypes").orEmpty() +
            extensions.mapNotNull { MimeTypeMap.getSingleton().getMimeTypeFromExtension(it) }).toSet()
        when (types.size) {
            0 -> intent.setType("*/*")
            1 -> intent.setType(types.first())
            else -> intent.setType("*/*").putExtra(Intent.EXTRA_MIME_TYPES, types.toTypedArray())
        }
        startPick(intent, PICK_FILES_REQUEST, call.argument<Number>("limit")?.toLong(), result)
    }

    private fun startPick(intent: Intent, requestCode: Int, limit: Long?, result: MethodChannel.Result) {
        if (pickReply != null) {
            result.error("busy", "A file picker is already open", null)
            return
        }
        pickReply = result
        pickLimit = limit
        try {
            startActivityForResult(intent, requestCode)
        } catch (e: ActivityNotFoundException) {
            pickReply = null
            result.error("unavailable", e.message, null)
        }
    }

    /**
     * Answers [pickBackup] with the path of the picked file's copy in the
     * inbox (it keeps the display name, so Restore shows it), null when the
     * picker was cancelled, or an `unreadable` error; and [pickFiles] with its
     * picked files (see [pickedFile]), none when cancelled, or `unreadable`,
     * which leaves none of that pick's copies behind ([copyPicks]).
     * Each pick's copy runs on a thread of its own, in the inbox's picked
     * folder, which no launch sweep empties, so neither a stalled Open with
     * nor a later launch holds or removes it (REG-247 line 25). An answer with
     * no reply waiting (Android recreated Buddy, and its engine, while the
     * picker was open) has nobody to tell and copies nothing.
     */
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        // Plugins (share_plus) get their results through this too.
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_BACKUP_REQUEST && requestCode != PICK_FILES_REQUEST) return
        val reply = pickReply ?: return
        pickReply = null
        val limit = pickLimit
        pickLimit = null
        val clips = data?.clipData
        val uris = if (clips != null) List(clips.itemCount) { clips.getItemAt(it).uri } else listOfNotNull(data?.data)
        val dir = File(cacheDir, "incoming/$PICKED_FOLDER")
        if (requestCode == PICK_FILES_REQUEST) {
            if (resultCode != RESULT_OK || uris.isEmpty()) {
                reply.success(emptyList<Any>())
                return
            }
            copies.pick(dir) {
                // A file that can't be read fails the pick, and takes the
                // copies already made with it (copyPicks).
                val files = try {
                    copyPicks(uris, dir) { pickedFile(it, limit, dir) }
                } catch (_: Exception) {
                    null
                }
                runOnUiThread {
                    if (files != null) reply.success(files) else reply.error("unreadable", null, null)
                }
            }
            return
        }
        val uri = uris.firstOrNull()
        if (resultCode != RESULT_OK || uri == null) {
            reply.success(null)
            return
        }
        copies.pick(dir) {
            val path = try {
                val input = contentResolver.openInputStream(uri) ?: throw FileNotFoundException("no stream")
                input.use { copyPickedBackup(it, queryNameAndSize(uri).first, dir) }.absolutePath
            } catch (_: Exception) {
                null
            }
            runOnUiThread {
                if (path != null) reply.success(path) else reply.error("unreadable", null, null)
            }
        }
    }

    /**
     * Copies the picked file at [uri] into [dir] (see [copyPickedFile]) and
     * names it for Dart: its display `name`, the copy's `path`, and its
     * `size`. A file over [limit] has no path: one whose provider gives its
     * size is not read at all, and one whose size is unknown is read only one
     * byte past [limit] (its `size` is then that). Dart refuses it by its
     * size, as it refused file_selector's.
     */
    private fun pickedFile(uri: Uri, limit: Long?, dir: File): Map<String, Any?> {
        val (name, size) = queryNameAndSize(uri)
        if (limit != null && size != null && size > limit) {
            return mapOf("name" to name, "path" to null, "size" to size)
        }
        val suffix = contentResolver.getType(uri)
            ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
            ?.let { ".$it" } ?: ""
        val input = contentResolver.openInputStream(uri) ?: throw FileNotFoundException("no stream")
        val copy = input.use { copyPickedFile(it, name, suffix, dir, limit) }
            ?: return mapOf("name" to name, "path" to null, "size" to limit!! + 1)
        return mapOf("name" to name, "path" to copy.absolutePath, "size" to copy.length())
    }

    private fun handleIntent(intent: Intent?) {
        if (intent == null) return
        // Any app can send Buddy a Share whose extra isn't a URI; handoffOf
        // checks it rather than cast it, so such a Share is told as a file
        // Buddy couldn't open instead of crashing Buddy.
        hand(when (intent.action) {
            Intent.ACTION_VIEW -> handoffOf<Uri> { intent.data }
            Intent.ACTION_SEND -> handoffOf<Uri> { intent.extras?.get(Intent.EXTRA_STREAM) }
            else -> Handoff.None
        })
    }

    /**
     * Hands Dart the file [handoff] names, owed ([owed]) until Dart takes it.
     * A re-created activity hands its saved ones over the same way, so one
     * whose URI can't be read any more (its grant went with a process death)
     * is told as a file Buddy couldn't open, as is one whose URI is too long
     * to save with the activity's state (REG-250 line 2).
     */
    private fun hand(handoff: Handoff<Uri>) {
        when (handoff) {
            Handoff.None -> return
            Handoff.Malformed -> deliver(IncomingFile.Unreadable, owed.owe(null))
            is Handoff.Named -> {
                val uri = handoff.uri
                val text = uri.toString()
                if (OwedHandoffs.isTooLong(text)) {
                    deliver(IncomingFile.Unreadable, owed.owe(null))
                    return
                }
                val owing = owed.owe(text)
                // content:// URIs aren't real file paths and aren't readable by
                // Dart's File, so the stream is copied into app cache for Dart.
                // An explicit intent skips the manifest's filters, so
                // receiveIncomingFile checks the scheme itself.
                copies.incoming {
                    val file = receiveIncomingFile(
                        scheme = uri.scheme,
                        ownProvider = {
                            isBuddysOwnProvider(uri.authority, packageName) {
                                packageManager.resolveContentProvider(it, 0)?.packageName
                            }
                        },
                        name = { queryNameAndSize(uri).first },
                        open = { contentResolver.openInputStream(uri) },
                        dir = File(cacheDir, "incoming"))
                    runOnUiThread { deliver(file, owing) }
                }
            }
        }
    }

    /**
     * Tells Dart about [file], or keeps it for Dart's first pull; [owing] is
     * owed until Dart takes the copy, or, for a notice, has it.
     */
    private fun deliver(file: IncomingFile, owing: OwedHandoffs.Owed) {
        when {
            dartReady -> channel?.invokeMethod(file.method, file.argument)
            file is IncomingFile.Copied -> pendingPaths.addLast(file.path)
            else -> noticeBeforeDart = file
        }
        owed.arrived(owing, (file as? IncomingFile.Copied)?.path, toDart = dartReady)
    }

    /** The display name and size (null when unknown) of the file at [uri]. */
    private fun queryNameAndSize(uri: Uri): Pair<String?, Long?> {
        return contentResolver.query(uri, null, null, null, null)?.use { c ->
            if (!c.moveToFirst()) return@use null
            val name = c.getColumnIndex(android.provider.OpenableColumns.DISPLAY_NAME)
            val size = c.getColumnIndex(android.provider.OpenableColumns.SIZE)
            Pair(
                if (name >= 0) c.getString(name) else null,
                if (size >= 0 && !c.isNull(size)) c.getLong(size) else null,
            )
        } ?: Pair(null, null)
    }

    companion object {
        // The copy threads of every activity instance: a copy an earlier,
        // finishing instance still makes runs before the inbox sweep a new
        // instance queues, and no sweep overtakes a copy.
        private val copies = CopyThreads()

        // Back up & restore's document picker and the file pickers.
        private const val PICK_BACKUP_REQUEST = 30507
        private const val PICK_FILES_REQUEST = 30508

        // The handoffs this activity still owed Dart (saved state).
        private const val OWED_HANDOFFS = "io.github.asingingbird.buddy.owedHandoffs"
    }
}
