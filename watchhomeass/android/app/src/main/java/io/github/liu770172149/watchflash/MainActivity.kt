package io.github.liu770172149.watchflash

import android.Manifest
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.service.notification.NotificationListenerService
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import android.net.Uri
import io.github.liu770172149.watchflash.capture.FlashDispatcher
import io.github.liu770172149.watchflash.capture.FlashNotificationService
import io.github.liu770172149.watchflash.data.AppPrefs
import io.github.liu770172149.watchflash.data.PhoneCredential
import io.github.liu770172149.watchflash.net.AppUpdater
import io.github.liu770172149.watchflash.net.GatewayApi
import io.github.liu770172149.watchflash.net.GatewayApiException
import io.github.liu770172149.watchflash.net.OtaVersionInfo
import io.github.liu770172149.watchflash.net.RemoteFlashCard
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.File
import java.util.Locale

class MainActivity : ComponentActivity() {
    private val smsPermFlow = MutableStateFlow(false)
    private val notifyGrantedFlow = MutableStateFlow(false)

    private val permLauncher = registerForActivityResult(
        ActivityResultContracts.RequestMultiplePermissions()
    ) {
        refreshPermissionState()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        AppUpdater.clearCachedApk(this)
        refreshPermissionState()
        val prefs = AppPrefs(this)
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    MainScreen(
                        prefs = prefs,
                        onRequestRuntimePerms = { requestRuntimePermissions() },
                        onOpenNotificationAccess = {
                            startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                        },
                        onDownloadOta = { info, onProgress ->
                            AppUpdater.downloadAndVerifyApk(applicationContext, info, onProgress)
                        },
                        onInstallOta = { apkFile -> installOtaApk(apkFile) },
                        smsPermissionFlow = smsPermFlow,
                        notifyGrantedFlow = notifyGrantedFlow
                    )
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        refreshPermissionState()
    }

    private fun refreshPermissionState() {
        smsPermFlow.value =
            checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED
        val nm = getSystemService(NotificationManager::class.java)
        val listener = ComponentName(this, FlashNotificationService::class.java)
        val granted = nm?.isNotificationListenerAccessGranted(listener) == true
        notifyGrantedFlow.value = granted
        if (granted && !FlashDispatcher.listenerConnected.value) {
            runCatching { NotificationListenerService.requestRebind(listener) }
        }
    }

    private fun installOtaApk(apkFile: File): Boolean {
        if (!packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
            )
            return false
        }
        startActivity(AppUpdater.buildInstallIntent(this, apkFile))
        return true
    }

    private fun requestRuntimePermissions() {
        val reqs = mutableListOf(Manifest.permission.RECEIVE_SMS)
        if (Build.VERSION.SDK_INT >= 33) {
            reqs.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        permLauncher.launch(reqs.toTypedArray())
    }
}

@Composable
private fun MainScreen(
    prefs: AppPrefs,
    onRequestRuntimePerms: () -> Unit,
    onOpenNotificationAccess: () -> Unit,
    onDownloadOta: (OtaVersionInfo, (Int) -> Unit) -> File,
    onInstallOta: (File) -> Boolean,
    smsPermissionFlow: StateFlow<Boolean>,
    notifyGrantedFlow: StateFlow<Boolean>
) {
    val scope = rememberCoroutineScope()
    val logs by FlashDispatcher.logs.collectAsState()
    val listenerConnected by FlashDispatcher.listenerConnected.collectAsState()
    val hasSmsPerm by smsPermissionFlow.collectAsState()
    val hasNotifyGrant by notifyGrantedFlow.collectAsState()

    var cred by remember { mutableStateOf(prefs.loadCredential()) }
    var serverUrl by remember { mutableStateOf(prefs.lastServerUrl) }
    var pairCode by remember { mutableStateOf("") }
    var statusText by remember { mutableStateOf("") }
    var confirmForget by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var cards by remember { mutableStateOf<List<RemoteFlashCard>>(emptyList()) }

    var otaChecking by remember { mutableStateOf(false) }
    var otaDownloading by remember { mutableStateOf(false) }
    val otaProgressFlow = remember { MutableStateFlow(0) }
    val otaProgress by otaProgressFlow.collectAsState()
    var otaMessage by remember { mutableStateOf("") }
    var otaLatest by remember { mutableStateOf<OtaVersionInfo?>(null) }
    var downloadedApk by remember { mutableStateOf<File?>(null) }

    var notifyOn by remember { mutableStateOf(prefs.notifyCaptureEnabled) }
    var smsOn by remember { mutableStateOf(prefs.smsCaptureEnabled) }
    var wechat by remember { mutableStateOf(prefs.wechatEnabled) }
    var alipay by remember { mutableStateOf(prefs.alipayEnabled) }
    var details by remember { mutableStateOf(prefs.showDetails) }
    var mirrorOn by remember { mutableStateOf(prefs.watchMirrorNotifyEnabled) }

    fun invalidate(c: PhoneCredential) {
        if (cred?.deviceId != c.deviceId) return
        prefs.clearCredential(c.deviceId)
        cred = null
        cards = emptyList()
        statusText = "设备授权已失效，请重新配对"
    }

    fun refreshCards(changed: Boolean = false) {
        val c = cred ?: return
        scope.launch {
            busy = true
            try {
                val result = withContext(Dispatchers.IO) { GatewayApi.listCards(c.serverUrl, c.deviceToken) }
                if (cred?.deviceId != c.deviceId) return@launch
                cards = result
                statusText = if (changed) "闪卡已变化，请重新核对后销毁" else "已同步 ${cards.size} 张活跃闪卡"
            } catch (e: Exception) {
                if (GatewayApi.revoked(e, c.gatewayId)) invalidate(c) else statusText = e.message ?: "刷新失败"
            } finally {
                busy = false
            }
        }
    }

    LaunchedEffect(logs) {
        val active = cred ?: return@LaunchedEffect
        if (prefs.wasCleared(active.deviceId)) invalidate(active)
    }

    LaunchedEffect(cred) {
        confirmForget = false
        val c = cred ?: return@LaunchedEffect
        val remaining = c.expiresAt * 1000 - System.currentTimeMillis()
        if (c.expiresAt > 0 && remaining <= 0) {
            invalidate(c)
            return@LaunchedEffect
        }
        refreshCards()
        if (c.expiresAt > 0) {
            delay(remaining)
            invalidate(c)
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)
    ) {
        Text("腕上闪卡 · 手机伴侣", style = MaterialTheme.typography.headlineSmall)
        Text(
            "自动提取快递取件码、12306 行程/检票口、影票与候诊提醒并推送到飞牛网关；仅上传提取字段，关键词过滤可能误判。请按需授权，配对设备共享闪卡。",
            style = MaterialTheme.typography.bodySmall
        )

        if (statusText.isNotEmpty()) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Text(statusText, modifier = Modifier.padding(12.dp), style = MaterialTheme.typography.bodyMedium)
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("1. 飞牛网关配对（仅闪卡角色）", style = MaterialTheme.typography.titleMedium)
                if (cred == null) {
                    OutlinedTextField(
                        value = serverUrl,
                        onValueChange = { serverUrl = it },
                        label = { Text("公网 HTTPS 域名（如 https://gw.example.com）") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    OutlinedTextField(
                        value = pairCode,
                        onValueChange = { pairCode = it.filter { ch -> ch.isDigit() }.take(6) },
                        label = { Text("6 位手机闪卡配对码") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                    Button(
                        enabled = !busy && pairCode.length == 6,
                        onClick = {
                            scope.launch {
                                busy = true
                                try {
                                    val normalized = GatewayApi.normalizeHttpsOrigin(serverUrl)
                                    val res = withContext(Dispatchers.IO) {
                                        GatewayApi.pair(normalized, pairCode, prefs.getOrCreateClientId(), Build.MODEL ?: "Android")
                                    }
                                    val saved = PhoneCredential(normalized, res.gatewayId, res.deviceId, res.deviceToken, res.expiresAt)
                                    prefs.saveCredential(saved)
                                    cred = saved
                                    pairCode = ""
                                    statusText = "配对成功（仅闪卡权限）"
                                } catch (e: Exception) {
                                    statusText = e.message ?: "配对失败"
                                } finally {
                                    busy = false
                                }
                            }
                        }
                    ) { Text(if (busy) "配对中…" else "配对飞牛网关") }
                } else {
                    Text("已连接：${cred!!.serverUrl}", style = MaterialTheme.typography.bodyMedium)
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(enabled = !busy, onClick = { refreshCards() }) { Text("刷新闪卡") }
                        OutlinedButton(
                            enabled = !busy,
                            onClick = {
                                val current = cred ?: return@OutlinedButton
                                scope.launch {
                                    busy = true
                                    try {
                                        withContext(Dispatchers.IO) {
                                            GatewayApi.unpair(current.serverUrl, current.deviceToken, current.gatewayId)
                                        }
                                        prefs.clearCredential(current.deviceId)
                                        cred = null
                                        cards = emptyList()
                                        statusText = "已解除配对并清除本机令牌"
                                    } catch (e: Exception) {
                                        if (GatewayApi.revoked(e, current.gatewayId)) invalidate(current)
                                        else statusText = "远端撤销未确认，已保留配对。请重试或到飞牛管理页撤销。"
                                    } finally {
                                        busy = false
                                    }
                                }
                            }
                        ) { Text("解除配对") }
                    }
                    if (confirmForget) {
                        Text("仅清除本机不会撤销网关授权。请在飞牛管理页另行撤销。")
                        Row {
                            TextButton(enabled = !busy, onClick = { confirmForget = false }) { Text("取消") }
                            TextButton(enabled = !busy, onClick = {
                                val current = cred ?: return@TextButton
                                prefs.clearCredential(current.deviceId)
                                cred = null
                                cards = emptyList()
                                confirmForget = false
                                statusText = "已清除本机凭据，远端授权未撤销"
                            }) { Text("确认仅清除本机") }
                        }
                    } else {
                        TextButton(enabled = !busy, onClick = { confirmForget = true }) { Text("仅清除本机") }
                    }
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("2. 自动监听与权限设置", style = MaterialTheme.typography.titleMedium)
                ToggleRow("白名单 App 通知监听（菜鸟/丰巢/12306 等）", notifyOn) {
                    notifyOn = it; prefs.notifyCaptureEnabled = it
                }
                ToggleRow("短信自动监听（取件码/影票/医院短信）", smsOn) {
                    smsOn = it; prefs.smsCaptureEnabled = it
                }
                ToggleRow("允许解析微信通知", wechat) { wechat = it; prefs.wechatEnabled = it }
                ToggleRow("允许解析支付宝通知", alipay) { alipay = it; prefs.alipayEnabled = it }
                ToggleRow("在镜像通知中显示号码和详情", details) { details = it; prefs.showDetails = it }
                ToggleRow("识别后立即本地提醒（可经运动健康同步到手表）", mirrorOn) {
                    mirrorOn = it; prefs.watchMirrorNotifyEnabled = it
                }
                val notifyStatus = when {
                    !hasNotifyGrant -> "未授权"
                    listenerConnected -> "已连接"
                    else -> "已授权(连接中)"
                }
                Text(
                    "通知服务：$notifyStatus ｜ 短信权限：${if (hasSmsPerm) "已授予" else "未授予"}",
                    style = MaterialTheme.typography.bodySmall
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(onClick = onOpenNotificationAccess) { Text("通知读取权限") }
                    OutlinedButton(onClick = onRequestRuntimePerms) { Text("短信/通知权限") }
                }
                Text(
                    "ColorOS 16 提示：首次需在「应用信息 → 右上角 → 允许受限设置」放开权限，并在耗电管理中允许后台运行。",
                    style = MaterialTheme.typography.bodySmall
                )
            }
        }

        if (cred != null) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text("3. 当前活跃闪卡（${cards.size}）", style = MaterialTheme.typography.titleMedium)
                    if (cards.isEmpty()) {
                        Text("暂无活跃闪卡。可在任意 App 选中文字点「分享 → 发到手表闪卡」手动推送。", style = MaterialTheme.typography.bodySmall)
                    } else {
                        for (card in cards) {
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.SpaceBetween,
                                verticalAlignment = Alignment.CenterVertically
                            ) {
                                Column(modifier = Modifier.weight(1f)) {
                                    Text("${card.title} · ${card.primaryCode}", style = MaterialTheme.typography.titleSmall)
                                    if (card.detail.isNotEmpty()) {
                                        Text(card.detail, style = MaterialTheme.typography.bodySmall)
                                    }
                                }
                                OutlinedButton(
                                    enabled = !busy,
                                    onClick = {
                                        val c = cred ?: return@OutlinedButton
                                        scope.launch {
                                            busy = true
                                            try {
                                                withContext(Dispatchers.IO) { GatewayApi.deleteCard(c.serverUrl, c.deviceToken, card.id, card.version) }
                                                refreshCards()
                                            } catch (e: Exception) {
                                                if (e is GatewayApiException && e.status in listOf(404, 409)) {
                                                    refreshCards(changed = true)
                                                    return@launch
                                                }
                                                if (GatewayApi.revoked(e, c.gatewayId)) invalidate(c) else statusText = e.message ?: "删除失败"
                                                busy = false
                                            }
                                        }
                                    }
                                ) { Text("销毁") }
                            }
                        }
                    }
                }
            }
        }

        if (logs.isNotEmpty()) {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text("最近脱敏解析记录（不含原文）", style = MaterialTheme.typography.titleSmall)
                    for (item in logs.take(8)) {
                        Text("${item.time} [${item.channel}] ${item.outcome}", style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }

        Card(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("4. 应用版本与在线更新", style = MaterialTheme.typography.titleMedium)
                val shortLocalSha = BuildConfig.GIT_SHA.take(7)
                Text(
                    "当前版本：v${BuildConfig.VERSION_NAME} (code ${BuildConfig.VERSION_CODE} · $shortLocalSha)",
                    style = MaterialTheme.typography.bodySmall
                )
                if (otaMessage.isNotEmpty()) {
                    Text(otaMessage, style = MaterialTheme.typography.bodySmall)
                }
                val latest = otaLatest
                if (latest != null) {
                    val sizeMb = if (latest.apkSize > 0) {
                        String.format(Locale.ROOT, "%.2f MB", latest.apkSize / (1024.0 * 1024.0))
                    } else ""
                    Text(
                        buildString {
                            append("远端新版：v${latest.versionName} (${latest.shortSha})")
                            if (sizeMb.isNotEmpty()) append(" · $sizeMb")
                        },
                        style = MaterialTheme.typography.titleSmall
                    )
                    if (latest.commitTitle.isNotEmpty()) {
                        Text("更新说明：${latest.commitTitle}", style = MaterialTheme.typography.bodySmall)
                    }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedButton(
                        enabled = !otaChecking && !otaDownloading,
                        onClick = {
                            scope.launch {
                                otaChecking = true
                                otaMessage = "正在从 GitHub 查询最新构建…"
                                try {
                                    val info = withContext(Dispatchers.IO) { AppUpdater.checkLatest() }
                                    val newer = AppUpdater.hasNewerVersion(
                                        info,
                                        BuildConfig.VERSION_CODE,
                                        BuildConfig.GIT_SHA
                                    )
                                    if (newer) {
                                        otaLatest = info
                                        downloadedApk = null
                                        otaMessage = "发现新版本，校验 SHA-256 后可直接覆盖安装并保留飞牛配对"
                                    } else {
                                        otaLatest = null
                                        downloadedApk = null
                                        otaMessage = "已是最新版本（远端 v${info.versionName} · ${info.shortSha}）"
                                    }
                                } catch (e: Exception) {
                                    otaMessage = e.message ?: "检查更新失败，请确认可访问 GitHub"
                                } finally {
                                    otaChecking = false
                                }
                            }
                        }
                    ) { Text(if (otaChecking) "检查中…" else "检查更新") }

                    if (latest != null) {
                        val readyApk = downloadedApk?.takeIf { it.isFile }
                        Button(
                            enabled = !otaChecking && !otaDownloading,
                            onClick = {
                                if (readyApk != null) {
                                    val started = onInstallOta(readyApk)
                                    otaMessage = if (started) {
                                        "已唤起系统安装器，请确认覆盖更新"
                                    } else {
                                        "请先在系统设置允许「腕上闪卡」安装应用更新，返回后点「立即安装」"
                                    }
                                    return@Button
                                }
                                scope.launch {
                                    otaDownloading = true
                                    otaProgressFlow.value = 0
                                    otaMessage = "正在下载并校验安装包…"
                                    try {
                                        val file = withContext(Dispatchers.IO) {
                                            onDownloadOta(latest) { pct -> otaProgressFlow.value = pct }
                                        }
                                        downloadedApk = file
                                        val started = onInstallOta(file)
                                        otaMessage = if (started) {
                                            "校验通过，已唤起系统安装器（覆盖安装将保留配对信息）"
                                        } else {
                                            "安装包已校验就绪；请先允许安装未知应用，返回后点「立即安装」"
                                        }
                                    } catch (e: Exception) {
                                        downloadedApk = null
                                        otaMessage = e.message ?: "下载或校验失败"
                                    } finally {
                                        otaDownloading = false
                                    }
                                }
                            }
                        ) {
                            Text(
                                when {
                                    otaDownloading -> "下载中 ${otaProgress}%…"
                                    readyApk != null -> "立即安装"
                                    else -> "下载并更新"
                                }
                            )
                        }
                    }
                }
            }
        }

        Spacer(modifier = Modifier.height(24.dp))
    }
}

@Composable
private fun ToggleRow(label: String, checked: Boolean, onCheckedChange: (Boolean) -> Unit) {
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically
    ) {
        Text(label, modifier = Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium)
        Switch(checked = checked, onCheckedChange = onCheckedChange)
    }
}
