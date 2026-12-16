package io.github.liu770172149.watch6bridge.notification

import android.app.Notification
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

/** 仅诊断字段是否存在，不读取字段值，不日志记录，不同步，不枚举旧通知。 */
class BridgeNotificationService : NotificationListenerService() {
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
        Diagnostics.store.posted(sbn.packageName) {
            // 个别第三方 Bundle 可能无法解包；丢弃字段诊断，绝不输出异常内容。
            try {
                val extras = sbn.notification.extras
                FieldPresence(
                    title = extras?.containsKey(Notification.EXTRA_TITLE) == true,
                    text = extras?.containsKey(Notification.EXTRA_TEXT) == true,
                    bigText = extras?.containsKey(Notification.EXTRA_BIG_TEXT) == true,
                    progress = extras?.containsKey(Notification.EXTRA_PROGRESS) == true
                )
            } catch (_: RuntimeException) {
                FieldPresence()
            }
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        Diagnostics.store.removed(sbn.packageName)
    }
}
