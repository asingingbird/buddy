package io.github.asingingbird.buddy

import android.Manifest
import android.content.pm.PackageManager
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** CHK-69 step 2 (2026-11-10 emulator Fails F2 and F3). */
class StreamBackgroundServiceTest {
    /** As Android 12+'s ForegroundServiceStartNotAllowedException is. */
    private class StartNotAllowed : IllegalStateException("startForegroundService() not allowed")

    @Test fun aStartAndroidRefusesIsNotAnError() {
        // F3: after the dataSync limit ended the service, the next count's
        // start from the background is refused; the replies are then expired.
        assertFalse(startUnlessRefused { throw StartNotAllowed() })
        assertFalse(startUnlessRefused { throw IllegalStateException("app is in background") })
    }

    @Test fun aStartThatRunsIsStarted() {
        var started = 0
        assertTrue(startUnlessRefused { started++ })
        assertTrue(started == 1)
    }

    @Test fun otherStartFailuresStillReachDart() {
        assertThrows(SecurityException::class.java) {
            startUnlessRefused { throw SecurityException("no FOREGROUND_SERVICE") }
        }
    }

    @Test fun onlyAGrantOfBuddysNotificationRequestPostsTheNotificationAgain() {
        // F2: Allow tapped after Android dropped the deferred notification.
        val notifications = arrayOf(Manifest.permission.POST_NOTIFICATIONS)
        val granted = intArrayOf(PackageManager.PERMISSION_GRANTED)
        val denied = intArrayOf(PackageManager.PERMISSION_DENIED)
        assertTrue(notificationsGranted(NOTIFICATION_PERMISSION_REQUEST, notifications, granted))
        assertFalse(notificationsGranted(NOTIFICATION_PERMISSION_REQUEST, notifications, denied))
        assertFalse(notificationsGranted(1, notifications, granted))
        // A dismissed prompt answers with no results.
        assertFalse(notificationsGranted(NOTIFICATION_PERMISSION_REQUEST, emptyArray(), intArrayOf()))
        assertFalse(
            notificationsGranted(
                NOTIFICATION_PERMISSION_REQUEST,
                arrayOf(Manifest.permission.CAMERA),
                granted,
            ),
        )
    }
}
