package io.github.liu770172149.watchflash.capture

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import io.github.liu770172149.watchflash.data.AppPrefs
import io.github.liu770172149.watchflash.net.GatewayApi
import io.github.liu770172149.watchflash.parser.FlashCardParser
import io.github.liu770172149.watchflash.parser.ParsedFlashCard
import io.github.liu770172149.watchflash.parser.SensitiveFilter
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

data class CaptureLogItem(
    val time: String,
    val channel: String,
    val outcome: String
)

/**
 * Coordinates local parsing, HTTPS upload to Watch6Gateway, and optional local mirror
 * notification (synced to WATCH 6 watchface via Huawei Health). Never logs raw text.
 */
object FlashDispatcher {
    private const val CHANNEL_ID = "watch_flash_mirror"
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    private val _logs = MutableStateFlow<List<CaptureLogItem>>(emptyList())
    val logs: StateFlow<List<CaptureLogItem>> = _logs

    @Volatile
    var listenerConnected: Boolean = false

    private fun record(channel: String, outcome: String) {
        val ts = SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(Date())
        val next = (listOf(CaptureLogItem(ts, channel, outcome)) + _logs.value).take(20)
        _logs.value = next
    }

    fun onIncomingMessage(context: Context, channel: String, title: String?, body: String?) {
        if (SensitiveFilter.isBlocked(title, body)) {
            record(channel, "已拦截敏感/验证码消息")
            return
        }
        val parsed = FlashCardParser.parseAuto(title, body) ?: return
        dispatchCard(context.applicationContext, channel, parsed)
    }

    fun dispatchCard(context: Context, channel: String, card: ParsedFlashCard) {
        val appCtx = context.applicationContext
        val prefs = AppPrefs(appCtx)
        val cred = prefs.loadCredential()
        if (cred == null) {
            record(channel, "未配对网关，跳过上传")
            return
        }
        scope.launch {
            try {
                GatewayApi.upsertCard(cred.serverUrl, cred.deviceToken, card)
                record(channel, "已推送[${card.category}]")
                if (prefs.watchMirrorNotifyEnabled) {
                    postWatchMirrorNotification(appCtx, card)
                }
            } catch (e: Exception) {
                record(channel, "推送失败(${e.javaClass.simpleName})")
            }
        }
    }

    fun postWatchMirrorNotification(context: Context, card: ParsedFlashCard) {
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
        val ch = NotificationChannel(CHANNEL_ID, "腕上闪卡表盘提醒", NotificationManager.IMPORTANCE_DEFAULT).apply {
            description = "开启华为运动健康中本应用通知同步后，新闪卡将直接弹到手表表盘"
        }
        nm.createNotificationChannel(ch)
        val catLabel = when (card.category) {
            "parcel" -> "快递"
            "train" -> "高铁"
            "movie" -> "电影"
            "hospital" -> "医院"
            else -> "闪卡"
        }
        val content = buildString {
            append(card.primaryCode)
            if (card.detail.isNotEmpty()) {
                append(" · ")
                append(card.detail)
            }
        }
        val notif = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle("$catLabel · ${card.title}")
            .setContentText(content)
            .setAutoCancel(true)
            .build()
        val id = (card.dedupeKey.ifEmpty { card.primaryCode }).hashCode()
        nm.notify(id, notif)
    }
}
