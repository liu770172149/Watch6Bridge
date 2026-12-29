package io.github.liu770172149.watchflash

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.liu770172149.watchflash.capture.FlashDispatcher
import io.github.liu770172149.watchflash.data.AppPrefs
import io.github.liu770172149.watchflash.net.GatewayApi
import io.github.liu770172149.watchflash.parser.FlashCardParser
import io.github.liu770172149.watchflash.parser.SensitiveFilter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * Handles Android system Share (ACTION_SEND) and text selection (ACTION_PROCESS_TEXT)
 * with <=60 rune summary editing, OTP firewall check, and selectable TTL (2h / 24h / 72h).
 */
class ShareActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val rawText = when (intent?.action) {
            Intent.ACTION_SEND -> intent.getStringExtra(Intent.EXTRA_TEXT)
            Intent.ACTION_PROCESS_TEXT -> intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT)?.toString()
            else -> ""
        } ?: ""

        val prefillSummary = FlashCardParser.limitRunes(FlashCardParser.cleanLine(rawText), 60)
        val prefs = AppPrefs(this)

        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxWidth()) {
                    val scope = rememberCoroutineScope()
                    var title by remember { mutableStateOf("临时闪卡") }
                    var summary by remember { mutableStateOf(prefillSummary) }
                    var ttlSec by remember { mutableLongStateOf(24L * 3600L) }
                    var busy by remember { mutableStateOf(false) }
                    var errorText by remember { mutableStateOf("") }

                    Column(
                        modifier = Modifier.padding(16.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Text("发送到手表临时闪卡", style = MaterialTheme.typography.titleLarge)
                        OutlinedTextField(
                            value = title,
                            onValueChange = { title = FlashCardParser.limitRunes(it, 24) },
                            label = { Text("卡片标题") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth()
                        )
                        OutlinedTextField(
                            value = summary,
                            onValueChange = { summary = FlashCardParser.limitRunes(it, 60) },
                            label = { Text("核心内容（≤60 字，禁止验证码）") },
                            modifier = Modifier.fillMaxWidth()
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            listOf(
                                "2 小时" to 2L * 3600L,
                                "24 小时" to 24L * 3600L,
                                "72 小时" to 72L * 3600L
                            ).forEach { (label, sec) ->
                                FilterChip(
                                    selected = ttlSec == sec,
                                    onClick = { ttlSec = sec },
                                    label = { Text(label) }
                                )
                            }
                        }
                        if (errorText.isNotEmpty()) {
                            Text(errorText, color = MaterialTheme.colorScheme.error)
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            OutlinedButton(enabled = !busy, onClick = { finish() }) { Text("取消") }
                            Button(
                                enabled = !busy && summary.isNotBlank(),
                                onClick = {
                                    if (SensitiveFilter.isBlocked(title, summary)) {
                                        errorText = "检测到验证码/银行/支付敏感词，已拦截"
                                        return@Button
                                    }
                                    val cred = prefs.loadCredential()
                                    if (cred == null) {
                                        errorText = "请先打开「腕上闪卡」完成飞牛网关配对"
                                        return@Button
                                    }
                                    if (cred.expiresAt > 0 && cred.expiresAt <= System.currentTimeMillis() / 1000) {
                                        errorText = "授权已过期，请重新配对"
                                        return@Button
                                    }
                                    val card = FlashCardParser.buildManualShareCard(title, summary, ttlSec)
                                    if (card == null) {
                                        errorText = "内容无效或被安全策略拦截"
                                        return@Button
                                    }
                                    scope.launch {
                                        busy = true
                                        errorText = ""
                                        try {
                                            withContext(Dispatchers.IO) {
                                                GatewayApi.upsertCard(cred.serverUrl, cred.deviceToken, card)
                                            }
                                            if (prefs.watchMirrorNotifyEnabled) {
                                                runCatching { FlashDispatcher.postWatchMirrorNotification(this@ShareActivity, card) }
                                            }
                                            finish()
                                        } catch (e: Exception) {
                                            if (GatewayApi.revoked(e, cred.gatewayId)) {
                                                prefs.clearCredential(cred.deviceId)
                                                errorText = "授权已失效，请重新配对"
                                            } else errorText = e.message ?: "发送失败"
                                            busy = false
                                        }
                                    }
                                }
                            ) { Text(if (busy) "发送中…" else "发到手表") }
                        }
                    }
                }
            }
        }
    }
}
