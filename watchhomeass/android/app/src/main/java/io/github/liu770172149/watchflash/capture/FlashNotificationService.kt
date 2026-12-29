package io.github.liu770172149.watchflash.capture

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import io.github.liu770172149.watchflash.data.AppPrefs
import io.github.liu770172149.watchflash.parser.FlashCardParser

/**
 * Reads whitelisted app notifications locally and forwards only parsed structured fields.
 */
class FlashNotificationService : NotificationListenerService() {
    override fun onListenerConnected() {
        FlashDispatcher.setListenerConnected(true)
    }

    override fun onListenerDisconnected() {
        FlashDispatcher.setListenerConnected(false)
    }

    override fun onDestroy() {
        FlashDispatcher.setListenerConnected(false)
        super.onDestroy()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return
        val pkg = sbn.packageName ?: return
        // Never process our own watch-mirror notifications to prevent feedback loops.
        if (pkg == packageName) return
        if (pkg !in FlashCardParser.ALLOWED_PACKAGES) return
        if (!AppPrefs(this).notifyCaptureEnabled) return

        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString()
        val text = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()
        val body = if (!bigText.isNullOrBlank()) bigText else text
        FlashDispatcher.onIncomingMessage(this, "通知", title, body)
    }
}
