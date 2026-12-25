package io.github.asingingbird.buddy

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.content.res.Configuration
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.Locale

/** Owns execution only; the existing Flutter engine owns the reply streams. */
class StreamBackgroundService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var foreground = false

    private fun updateNotificationChannel(context: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(
                    NOTIFICATION_CHANNEL,
                    context.getString(R.string.stream_background_channel),
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = context.getString(R.string.stream_background_channel_description)
                    setShowBadge(false)
                },
            )
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val activeStreams = intent?.getIntExtra(ACTIVE_STREAMS, 0) ?: 0
        if (activeStreams <= 0) {
            finishStreams()
            return START_NOT_STICKY
        }
        try {
            val context = notificationContext(intent?.getStringExtra(LANGUAGE_CODE))
            updateNotificationChannel(context)
            val notification = notification(context, activeStreams)
            if (!foreground) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
                foreground = true
            } else {
                getSystemService(NotificationManager::class.java)
                    .notify(NOTIFICATION_ID, notification)
            }
            if (wakeLock == null) {
                wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "buddy:finishing_reply")
                    .apply {
                        setReferenceCounted(false)
                        acquire()
                    }
            }
        } catch (_: RuntimeException) {
            // A denied foreground-service start must interrupt/persist in Dart,
            // not crash the process or leave a CPU lock behind.
            expireStreams()
        }
        // Never resurrect a service after OS termination without Dart streams.
        return START_NOT_STICKY
    }

    private fun notificationContext(languageCode: String?): Context {
        if (languageCode.isNullOrBlank()) return this
        val configuration = Configuration(resources.configuration)
        configuration.setLocale(Locale.forLanguageTag(languageCode))
        return createConfigurationContext(configuration)
    }

    private fun notification(context: Context, activeStreams: Int): Notification {
        val openApp = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, NOTIFICATION_CHANNEL)
        } else {
            Notification.Builder(context)
        }
        return builder
            .setSmallIcon(R.drawable.ic_stream_background)
            .setContentTitle(context.getString(R.string.stream_background_title))
            .setContentText(
                context.resources.getQuantityString(R.plurals.stream_background_replies, activeStreams, activeStreams),
            )
            .setContentIntent(openApp)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setPriority(Notification.PRIORITY_LOW)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .build()
    }

    // Android 15+ imposes a shared background budget on dataSync services.
    override fun onTimeout(startId: Int, fgsType: Int) {
        expireStreams()
    }

    private fun expireStreams() {
        expirationChannel?.invokeMethod("expired", null)
        finishStreams()
    }

    private fun finishStreams() {
        releaseWakeLock()
        if (foreground) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            foreground = false
        }
        stopSelf()
    }

    private fun releaseWakeLock() {
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    companion object {
        private const val ACTIVE_STREAMS = "activeStreams"
        private const val LANGUAGE_CODE = "languageCode"
        private const val NOTIFICATION_CHANNEL = "finishing_replies"
        private const val NOTIFICATION_ID = 30505
        // The channel of the engine configured last, which Android's `expired`
        // goes to.
        private var expirationChannel: MethodChannel? = null
        // The start for the replies running now (null when none run), sent
        // again to show their notification once Android lets Buddy post it,
        // and the channel whose count it came from.
        private var current: Intent? = null
        private var currentOwner: MethodChannel? = null

        /**
         * Takes [messenger]'s count updates (an activity's engine) and returns
         * the channel, which [unregister] ends when that engine goes.
         */
        fun register(activity: Activity, messenger: BinaryMessenger): MethodChannel {
            val context = activity.applicationContext
            val channel = MethodChannel(messenger, "buddy/stream_background")
            expirationChannel = channel
            var requestedNotifications = false
            channel.setMethodCallHandler { call, result ->
                if (call.method != "updateActiveStreams") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val count = call.argument<Number>(ACTIVE_STREAMS)?.toLong()
                if (count == null || count !in 0..Int.MAX_VALUE.toLong()) {
                    result.error("invalid_stream_count", "Expected a nonnegative stream count", null)
                    return@setMethodCallHandler
                }
                try {
                    val service = Intent(context, StreamBackgroundService::class.java)
                    if (count == 0L) {
                        current = null
                        currentOwner = null
                        context.stopService(service)
                    } else {
                        // Denial does not block reply execution: Android still
                        // exposes the FGS in its active-apps/task-manager surface.
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                            !requestedNotifications &&
                            activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                            PackageManager.PERMISSION_GRANTED
                        ) {
                            requestedNotifications = true
                            activity.requestPermissions(
                                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                                NOTIFICATION_PERMISSION_REQUEST,
                            )
                        }
                        service.putExtra(ACTIVE_STREAMS, count.toInt())
                        service.putExtra(LANGUAGE_CODE, call.argument<String>(LANGUAGE_CODE))
                        // In the background Android may refuse the start (past
                        // its dataSync time limit, the service already ended),
                        // so nothing keeps Buddy running: the replies are saved
                        // and stopped, as at the limit itself, rather than told
                        // as an error. Once Buddy is in front, a reply starts
                        // the service again.
                        if (startUnlessRefused { start(context, service) }) {
                            current = service
                            currentOwner = channel
                        } else {
                            current = null
                            currentOwner = null
                            channel.invokeMethod("expired", null)
                        }
                    }
                    result.success(null)
                } catch (error: RuntimeException) {
                    result.error("stream_background_failed", error.message, null)
                }
            }
            return channel
        }

        /**
         * The notification prompt [register] showed was answered. When the
         * answer comes after Android posted the service's notification (it
         * defers a dataSync service's by about 10 s), that one was dropped
         * while notifications were denied, so it is posted again.
         */
        fun onRequestPermissionsResult(
            context: Context,
            requestCode: Int,
            permissions: Array<out String>,
            grantResults: IntArray,
        ) {
            if (!notificationsGranted(requestCode, permissions, grantResults)) return
            val service = current ?: return
            // Buddy is in front when the prompt is answered.
            startUnlessRefused { start(context.applicationContext, service) }
        }

        private fun start(context: Context, service: Intent) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(service)
            } else {
                context.startService(service)
            }
        }

        /**
         * Ends [channel]'s registration as its engine goes (the activity's
         * `cleanUpFlutterEngine`). Back at Chat finishes the activity, and
         * Android destroys it only after the next one is idle, so Buddy
         * reopened at once has configured a new engine first (REG-240): an
         * older channel then only lets go of its own engine, and stops the
         * service only when its own count started it. The newest channel's
         * end stops the service, as every engine is gone.
         */
        fun unregister(context: Context, channel: MethodChannel) {
            channel.setMethodCallHandler(null)
            val newest = channel === expirationChannel
            if (newest) expirationChannel = null
            if (!newest && channel !== currentOwner) return
            current = null
            currentOwner = null
            context.stopService(Intent(context, StreamBackgroundService::class.java))
        }
    }
}

/** Buddy's request for the notification permission (the service's id). */
internal const val NOTIFICATION_PERMISSION_REQUEST = 30505

/**
 * Runs [start] (a service start); false when Android refused it, which it
 * does with an [IllegalStateException]: `ForegroundServiceStartNotAllowedException`
 * from Android 12, "app is in background" before. Other failures propagate.
 */
internal inline fun startUnlessRefused(start: () -> Unit): Boolean =
    try {
        start()
        true
    } catch (_: IllegalStateException) {
        false
    }

/** Whether [requestCode]'s answer granted Buddy's notification permission. */
internal fun notificationsGranted(
    requestCode: Int,
    permissions: Array<out String>,
    grantResults: IntArray,
): Boolean {
    if (requestCode != NOTIFICATION_PERMISSION_REQUEST) return false
    val index = permissions.indexOf(Manifest.permission.POST_NOTIFICATIONS)
    return index in grantResults.indices && grantResults[index] == PackageManager.PERMISSION_GRANTED
}
