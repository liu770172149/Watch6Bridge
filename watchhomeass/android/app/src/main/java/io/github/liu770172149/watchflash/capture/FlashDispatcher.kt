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
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequest
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.github.liu770172149.watchflash.net.GatewayApiException
import org.json.JSONObject
import java.util.concurrent.TimeUnit
import java.security.MessageDigest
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

    private val _listenerConnected = MutableStateFlow(false)
    val listenerConnected: StateFlow<Boolean> = _listenerConnected

    private val sent = SentWindow()
    private val mirrored = SentWindow()

    fun setListenerConnected(connected: Boolean) {
        _listenerConnected.value = connected
    }

    internal fun record(channel: String, outcome: String) {
        val ts = SimpleDateFormat("HH:mm:ss", Locale.ROOT).format(Date())
        _logs.update { prev -> (listOf(CaptureLogItem(ts, channel, outcome)) + prev).take(20) }
    }

    // The SMS broadcast waits only for local work registration, never for HTTP.
    fun onIncomingMessage(
        context: Context, pkg: String, title: String?, body: String?, onComplete: (() -> Unit)? = null
    ) {
        val app = context.applicationContext
        val capturedAt = System.currentTimeMillis()
        scope.launch {
            val channel = if (pkg == "sms") "短信" else "通知"
            try {
                val prefs = AppPrefs(app)
                if (!prefs.permits(pkg)) return@launch
                if (SensitiveFilter.isBlocked(title, body)) {
                    record(channel, "已拦截敏感消息")
                    return@launch
                }
                val cards = FlashCardParser.parseAll(title, body, capturedAt, pkg)
                val cred = prefs.loadCredential() ?: return@launch
                if (cred.expiresAt > 0 && cred.expiresAt <= System.currentTimeMillis() / 1000) return@launch
                val deadline = android.os.SystemClock.elapsedRealtime() + 4000L
                for (card in cards) {
                    val remaining = deadline - android.os.SystemClock.elapsedRealtime()
                    val identity = listOf(cred.deviceId, card.dedupeKey, card.primaryCode, card.detail).joinToString("|")
                    val key = MessageDigest.getInstance("SHA-256").digest(identity.toByteArray())
                        .joinToString("") { "%02x".format(it) }
                    if (sent.contains(key)) continue
                    if (prefs.watchMirrorNotifyEnabled && mirrored.claim(key)) {
                        runCatching { postWatchMirrorNotification(app, card) }
                            .onFailure { record(channel, "本地提醒失败") }
                    }
                    val payload = JSONObject().put("pkg", pkg).put("category", card.category)
                        .put("title", card.title).put("primary", card.primaryCode).put("detail", card.detail)
                        .put("dedupe", card.dedupeKey).put("until", capturedAt / 1000 + card.ttlSec)
                        .put("eventMs", capturedAt).put("eventId", java.util.UUID.randomUUID().toString())
                    val (iv, cipher) = prefs.encryptToken(payload.toString(), "flash:" + cred.deviceId)
                    val input = Data.Builder().putString("device", cred.deviceId).putString("key", key)
                        .putString("iv", iv).putString("cipher", cipher).build()
                    val work = OneTimeWorkRequest.Builder(FlashUploadWorker::class.java)
                        .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                        .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 15, TimeUnit.SECONDS)
                        .setInputData(input).build()
                    WorkManager.getInstance(app).enqueueUniqueWork("flash-$key", ExistingWorkPolicy.KEEP, work)
                        .result.get(remaining.coerceAtLeast(1L), TimeUnit.MILLISECONDS)
                }
            } catch (_: Exception) {
                record(channel, "后台任务登记未确认")
            } finally {
                onComplete?.invoke()
            }
        }
    }

    internal fun alreadySent(key: String) = sent.contains(key)
    internal fun markSent(key: String) = sent.success(key)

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
        val details = AppPrefs(context).showDetails
        val notif = Notification.Builder(context, CHANNEL_ID)
            .setSmallIcon(io.github.liu770172149.watchflash.R.drawable.ic_stat_flash)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentTitle(if (details) "$catLabel · ${card.title}" else "腕上闪卡")
            .setContentText(if (details) content else "收到新闪卡，联网后同步")
            .setAutoCancel(true)
            .build()
        val id = (card.dedupeKey.ifEmpty { card.primaryCode }).hashCode()
        nm.notify(id, notif)
    }
}

internal class SentWindow(private val clock: () -> Long = { android.os.SystemClock.elapsedRealtime() }) {
    private val recent = LinkedHashMap<String, Long>()

    @Synchronized fun contains(key: String): Boolean {
        val time = recent[key] ?: return false
        return clock() - time < 60_000L
    }

    @Synchronized fun claim(key: String): Boolean {
        if (contains(key)) return false
        success(key)
        return true
    }

    @Synchronized fun success(key: String) {
        if (recent.size >= 128) recent.remove(recent.keys.first())
        recent[key] = clock()
    }
}

class FlashUploadWorker(context: Context, params: WorkerParameters) : Worker(context, params) {
    override fun doWork(): Result {
        val prefs = AppPrefs(applicationContext)
        val cred = prefs.loadCredential() ?: return Result.failure()
        if (cred.deviceId != inputData.getString("device")) return Result.failure()
        val key = inputData.getString("key") ?: return Result.failure()
        if (FlashDispatcher.alreadySent(key)) return Result.success()
        val now = System.currentTimeMillis() / 1000
        if (cred.expiresAt > 0 && cred.expiresAt <= now) return Result.failure()
        val text = prefs.decryptToken(inputData.getString("iv") ?: return Result.failure(),
            inputData.getString("cipher") ?: return Result.failure(), "flash:" + cred.deviceId)
            ?: return Result.failure()
        val payload = JSONObject(text)
        if (!prefs.permits(payload.getString("pkg"))) return Result.failure()
        val ttl = payload.getLong("until") - now
        if (ttl < 60) return Result.failure()
        val card = ParsedFlashCard(payload.getString("category"), payload.getString("title"),
            payload.getString("primary"), payload.getString("detail"), payload.getString("dedupe"), ttl)
        try {
            // 0.1.1 stored an absolute deadline based on a fixed lifetime.
            val oldTtl = if (card.category == "parcel") FlashCardParser.TTL_PARCEL_SEC else FlashCardParser.TTL_DEFAULT_SEC
            val eventMs = payload.optLong("eventMs", (payload.getLong("until") - oldTtl) * 1000)
            val eventId = payload.optString("eventId", id.toString())
            GatewayApi.upsertCard(cred.serverUrl, cred.deviceToken, card, eventMs, eventId)
        } catch (e: Exception) {
            if (e is GatewayApiException && e.status == 409 && e.code == "event_superseded" && e.gatewayId == cred.gatewayId) {
                FlashDispatcher.record("后台", "重复或过时的更新已忽略")
                return Result.success()
            }
            if (GatewayApi.revoked(e, cred.gatewayId)) {
                prefs.clearCredential(cred.deviceId)
                FlashDispatcher.record("后台", "授权失效，请重新配对")
                return Result.failure()
            }
            val retry = shouldRetry(e, runAttemptCount)
            FlashDispatcher.record("后台", if (retry) "网络异常，等待重试" else "闪卡上传未确认")
            return if (retry) Result.retry() else Result.failure()
        }
        FlashDispatcher.markSent(key)
        FlashDispatcher.record("后台", "已推送[${card.category}]")
        return Result.success()
    }
}

internal fun shouldRetry(e: Exception, attempts: Int): Boolean =
    attempts < 2 && (e is java.io.IOException || (e is GatewayApiException && (e.status == 429 || e.status >= 500)))
