package io.github.asingingbird.buddy

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import io.flutter.plugin.common.BinaryMessenger
import java.nio.ByteBuffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * REG-240: Back at Chat finishes the activity, and Android destroys it only
 * after the next one is idle, so Buddy reopened at once configures its new
 * engine before the old activity's `cleanUpFlutterEngine` runs. That late
 * cleanup must leave the new engine's background-replies channel alone (and
 * not stop the service its replies run in); every reply then failed with
 * "Something went wrong." and stopped in the background.
 *
 * Activity and Context are allocated without their constructors (android.jar
 * stubs); [RecordingContext] counts the service stops.
 */
class StreamBackgroundRegistrationTest {
    private class FakeMessenger : BinaryMessenger {
        val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler?>()
        override fun send(channel: String, message: ByteBuffer?) {}
        override fun send(channel: String, message: ByteBuffer?, callback: BinaryMessenger.BinaryReply?) {}
        override fun setMessageHandler(channel: String, handler: BinaryMessenger.BinaryMessageHandler?) {
            handlers[channel] = handler
        }

        val handler get() = handlers["buddy/stream_background"]
    }

    open class BareActivity : Activity() {
        override fun getApplicationContext(): Context? = null
    }

    open class RecordingContext : ContextWrapper(null) {
        var stops = 0

        override fun stopService(service: Intent?): Boolean {
            stops++
            return true
        }
    }

    private fun <T> bare(type: Class<T>): T {
        val field = Class.forName("sun.misc.Unsafe").getDeclaredField("theUnsafe")
        field.isAccessible = true
        val unsafe = field.get(null)
        @Suppress("UNCHECKED_CAST")
        return unsafe.javaClass.getMethod("allocateInstance", Class::class.java).invoke(unsafe, type) as T
    }

    @Test fun aLateCleanupOfTheFinishedActivityLeavesTheNewEngineItsChannel() {
        val oldEngine = FakeMessenger()
        val newEngine = FakeMessenger()
        val old = StreamBackgroundService.register(bare(BareActivity::class.java), oldEngine)
        StreamBackgroundService.register(bare(BareActivity::class.java), newEngine)
        val context = bare(RecordingContext::class.java)

        StreamBackgroundService.unregister(context, old)

        assertNotNull("the new engine keeps its handler", newEngine.handler)
        assertNull("the old engine lets go of its own", oldEngine.handler)
        assertEquals("the new engine's replies keep their service", 0, context.stops)
    }

    @Test fun theLastEnginesCleanupStillStopsTheService() {
        val engine = FakeMessenger()
        val channel = StreamBackgroundService.register(bare(BareActivity::class.java), engine)
        val context = bare(RecordingContext::class.java)

        StreamBackgroundService.unregister(context, channel)
        assertEquals(1, context.stops)
        assertNull(engine.handler)
        // Once ended, a second cleanup of the same engine changes nothing.
        StreamBackgroundService.unregister(context, channel)
        assertEquals(1, context.stops)
    }
}
