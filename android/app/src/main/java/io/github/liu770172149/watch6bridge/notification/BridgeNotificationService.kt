package io.github.liu770172149.watch6bridge.notification

import android.app.Notification
import android.os.SystemClock
import android.os.Build
import java.lang.ref.WeakReference
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.github.liu770172149.watch6bridge.navigation.NavigationParser
import java.security.MessageDigest
import java.security.SecureRandom

/** No raw text, key, or exception is logged, persisted or transmitted. */
class BridgeNotificationService : NotificationListenerService() {
    companion object {
        private var current: WeakReference<BridgeNotificationService>? = null

        /** Call on the main thread, only while the user has enabled foreground diagnostics. */
        fun readAmapSnapshot(): List<SnapshotSample>? {
            val state = Diagnostics.store.state.value
            if (!state.connected || Source.AMAP !in state.selected) return null
            val service = current?.get() ?: return null
            return try {
                val selected = service.activeNotifications.filter { Source.fromPackage(it.packageName) == Source.AMAP }
                if (selected.size > 16) null else selected.map { service.sample(it) }
            } catch (_: RuntimeException) { null }
        }
    }

    private fun sample(sbn: StatusBarNotification): SnapshotSample {
        val n = sbn.notification
        val e = n.extras
        fun present(k: String) = e?.containsKey(k) == true
        val fields = ExtendedFields(
            title = present(Notification.EXTRA_TITLE), text = present(Notification.EXTRA_TEXT),
            bigText = present(Notification.EXTRA_BIG_TEXT), subText = present(Notification.EXTRA_SUB_TEXT),
            bigTitle = present(Notification.EXTRA_TITLE_BIG), critical = present("android.shortCriticalText"),
            oplus = present("oplusLiveAlertAppConfig"),
            progressStyle = e?.getString(Notification.EXTRA_TEMPLATE)?.endsWith("ProgressStyle") == true,
            promoted = Build.VERSION.SDK_INT >= 36 && (n.flags and Notification.FLAG_PROMOTED_ONGOING) != 0,
            ongoing = (n.flags and Notification.FLAG_ONGOING_EVENT) != 0,
            progress = present(Notification.EXTRA_PROGRESS)
        )
        val guidance = NavigationParser.parse(
            e?.getCharSequence(Notification.EXTRA_TITLE), e?.getCharSequence(Notification.EXTRA_TEXT),
            e?.getCharSequence(Notification.EXTRA_BIG_TEXT), e?.getCharSequence(Notification.EXTRA_SUB_TEXT),
            e?.getCharSequence(Notification.EXTRA_TITLE_BIG), e?.getCharSequence("android.shortCriticalText")
        )
        return SnapshotSample(fields, guidance)
    }

    private val salt = ByteArray(32).also { SecureRandom().nextBytes(it) }

    private fun opaqueKey(sbn: StatusBarNotification): String {
        val digest = MessageDigest.getInstance("SHA-256")
        digest.update(salt)
        return digest.digest(sbn.key.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
    }

    override fun onListenerConnected() {
        current = WeakReference(this)
        Diagnostics.store.connectionChanged(true)
    }

    override fun onListenerDisconnected() {
        if (current?.get() === this) current = null
        Diagnostics.store.connectionChanged(false)
    }

    override fun onDestroy() {
        if (current?.get() === this) current = null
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
                val guidance = if (source == Source.AMAP) sample(sbn).guidance else null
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
