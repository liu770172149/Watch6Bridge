package io.github.liu770172149.watch6bridge.notification

import android.app.Notification
import android.os.SystemClock
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.github.liu770172149.watch6bridge.navigation.NavigationParser
import java.security.MessageDigest
import java.security.SecureRandom

/** No raw text, key, or exception is logged, persisted or transmitted. */
class BridgeNotificationService : NotificationListenerService() {
    private val salt = ByteArray(32).also { SecureRandom().nextBytes(it) }

    private fun opaqueKey(sbn: StatusBarNotification): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(salt)
        return digest.digest(sbn.key.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    override fun onListenerConnected() {
        Diagnostics.store.connectionChanged(true)
    }

    override fun onListenerDisconnected() {
        Diagnostics.store.connectionChanged(false)
    }

    override fun onDestroy() {
        Diagnostics.store.connectionChanged(false)
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        Diagnostics.store.observe(sbn.packageName) { source ->
            val key = if (source == Source.AMAP) opaqueKey(sbn) else null
            val now = SystemClock.elapsedRealtime()
            try {
                val extras = sbn.notification.extras
                val fields = FieldPresence(
                    title = extras?.containsKey(Notification.EXTRA_TITLE) == true,
                    text = extras?.containsKey(Notification.EXTRA_TEXT) == true,
                    bigText = extras?.containsKey(Notification.EXTRA_BIG_TEXT) == true,
                    progress = extras?.containsKey(Notification.EXTRA_PROGRESS) == true
                )
                // Only explicitly selected AMap is allowed to read the three standard text fields.
                val guidance = if (source == Source.AMAP) NavigationParser.parse(
                    extras?.getCharSequence(Notification.EXTRA_TITLE),
                    extras?.getCharSequence(Notification.EXTRA_TEXT),
                    extras?.getCharSequence(Notification.EXTRA_BIG_TEXT)
                ) else null
                NotificationObservation(fields, key, guidance, now)
            } catch (_: RuntimeException) {
                NotificationObservation(FieldPresence(), key, null, now)
            }
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        Diagnostics.store.removed(sbn.packageName) { opaqueKey(sbn) }
    }
}
