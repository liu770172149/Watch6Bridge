package io.github.liu770172149.watchflash.capture

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import io.github.liu770172149.watchflash.data.AppPrefs

/**
 * Receives incoming SMS broadcasts when SMS capture is enabled, merges multipart segments,
 * and hands off to local privacy-filtered parsing.
 */
class FlashSmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context?, intent: Intent?) {
        if (context == null || intent == null) return
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        if (!AppPrefs(context).smsCaptureEnabled) return

        val messages = Telephony.Sms.Intents.getMessagesFromIntent(intent) ?: return
        if (messages.isEmpty()) return
        val fullBody = buildString {
            for (msg in messages) {
                msg?.messageBody?.let { append(it) }
            }
        }
        if (fullBody.isBlank()) return
        val pending = goAsync()
        val dispatched = FlashDispatcher.onIncomingMessage(context, "短信", null, fullBody) {
            pending.finish()
        }
        if (!dispatched) {
            pending.finish()
        }
    }
}
