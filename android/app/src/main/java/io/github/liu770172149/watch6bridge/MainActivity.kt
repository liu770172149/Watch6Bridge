package io.github.liu770172149.watch6bridge

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import io.github.liu770172149.watch6bridge.privilege.*
import rikka.shizuku.Shizuku
import androidx.compose.ui.text.font.FontWeight
import kotlinx.coroutines.delay
import io.github.liu770172149.watch6bridge.navigation.NavigationPreview
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import io.github.liu770172149.watch6bridge.notification.*

class MainActivity : ComponentActivity() {
    private var privilege by mutableStateOf(PrivilegeReport())
    private var snapshotRunning by mutableStateOf(false)
    private var snapshot by mutableStateOf(SnapshotSummary())
    private var requestNote by mutableStateOf("")
    private val binderReceived = Shizuku.OnBinderReceivedListener { refreshPrivilege() }
    private val binderDead = Shizuku.OnBinderDeadListener { refreshPrivilege() }
    private val permissionResult = Shizuku.OnRequestPermissionResultListener { code, _ ->
        if (code == PrivilegeProbe.REQUEST) refreshPrivilege()
    }

    private fun refreshPrivilege() { privilege = PrivilegeProbe.inspect(this) }

    private var access by mutableStateOf(false)
    private var network by mutableStateOf("未检查")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Shizuku.addBinderReceivedListenerSticky(binderReceived)
        Shizuku.addBinderDeadListener(binderDead)
        Shizuku.addRequestPermissionResultListener(permissionResult)
        setContent {
            MaterialTheme {
                Surface(modifier = Modifier.fillMaxSize()) {
                    Home()
                }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        refresh()
        refreshPrivilege()
    }

    override fun onPause() {
        snapshotRunning = false
        super.onPause()
    }

    override fun onDestroy() {
        Shizuku.removeBinderReceivedListener(binderReceived)
        Shizuku.removeBinderDeadListener(binderDead)
        Shizuku.removeRequestPermissionResultListener(permissionResult)
        super.onDestroy()
    }

    private fun refresh() {
        val nm = getSystemService(NotificationManager::class.java)
        access = nm.isNotificationListenerAccessGranted(ComponentName(this, BridgeNotificationService::class.java))
        if (!access) Diagnostics.store.connectionChanged(false)
        val cm = getSystemService(ConnectivityManager::class.java)
        val cap = cm.getNetworkCapabilities(cm.activeNetwork)
        network = when {
            cap == null -> "无默认网络"
            cap.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            cap.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "移动网络"
            cap.hasTransport(NetworkCapabilities.TRANSPORT_BLUETOOTH) -> "蓝牙网络"
            else -> "其他网络"
        }
    }

    @Composable
    private fun Home() {
        val state by Diagnostics.store.state.collectAsState()
        val allowed = access && state.connected && Source.AMAP in state.selected
        LaunchedEffect(allowed, snapshotRunning) {
            if (!allowed) { snapshotRunning = false; snapshot = SnapshotSummary() }
            else if (snapshotRunning) {
                val comparator = SnapshotComparator()
                val started = SystemClock.elapsedRealtime()
                while (snapshotRunning && SystemClock.elapsedRealtime() - started < 60000) {
                    comparator.accept(BridgeNotificationService.readAmapSnapshot())
                    snapshot = comparator.summary
                    delay(1000)
                }
                snapshotRunning = false
            }
        }
        Column(
            Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text("Watch6Bridge", style = MaterialTheme.typography.headlineMedium)
            Text(BuildConfig.VERSION_NAME + " · M0 Shizuku 增强诊断")
            Text("Android " + Build.VERSION.RELEASE + " / API " + Build.VERSION.SDK_INT)
            Text("默认网络：" + network + "（不代表手表可达）")
            Text("通知权限：" + if (access) "已授权" else "未授权")
            Text("监听服务：" + if (state.connected) "已连接" else "未连接")
            Button(onClick = { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }) {
                Text("打开通知访问设置")
            }
            OutlinedButton(onClick = { refresh() }) { Text("刷新设备状态") }
            PrivilegeCard()
            HorizontalDivider()
            Text("通知能力预研", style = MaterialTheme.typography.titleLarge)
            Text("仅勾选的应用统计通知事件和字段存在性。仅高德额外读取标准标题/正文以提取有限方向、距离、状态。不保存原文、不联网；无法识别时不猜测。")
            for (source in Source.entries) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Checkbox(
                        checked = source in state.selected,
                        enabled = access && state.connected,
                        onCheckedChange = { Diagnostics.store.select(source, it) }
                    )
                    Text(source.label)
                }
                val c = state.counts[source]
                if (c != null) {
                    Text("发布/更新 " + c.posted + "，撤销 " + c.removed)
                    Text("标题 " + c.title + "，正文 " + c.text + "，展开正文 " + c.bigText + "，进度 " + c.progress)
                }
            }
            if (Source.AMAP in state.selected) {
                NavigationCard(state.navigation)
                SnapshotCard(allowed)
            }
            OutlinedButton(onClick = { snapshotRunning = false; snapshot = SnapshotSummary(); Diagnostics.store.stop() }) { Text("停止诊断并清空计数") }
            Text("诊断选择仅在进程内有效。切换到其他应用测试后请返回并停止；断开监听或撤销权限会清空状态。M0 不包含配对和同步服务。")
        }
    }

    @Composable
    private fun NavigationCard(preview: NavigationPreview) {
        var now by remember { mutableLongStateOf(SystemClock.elapsedRealtime()) }
        LaunchedEffect(preview.observedElapsedMs) {
            while (true) {
                now = SystemClock.elapsedRealtime()
                delay(1000)
            }
        }
        val age = preview.observedElapsedMs?.let { ((now - it).coerceAtLeast(0) / 1000) }
        val stale = age != null && age >= 30
        Card(modifier = Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("高德导航 · 本机预览", style = MaterialTheme.typography.titleLarge)
                val guidance = preview.guidance
                if (guidance == null) {
                    Text("暂无可确认的导航指令")
                } else if (stale) {
                    Text("最近 30 秒未确认新通知，隐藏旧导航指令。")
                } else {
                    Row(verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        Text(guidance.direction.arrow, style = MaterialTheme.typography.displayMedium)
                        Column {
                            Text(guidance.distanceMeters?.let { "$it 米" } ?: "距离未知",
                                style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold)
                            Text(guidance.direction.label + " · " + guidance.status.label)
                        }
                    }
                }
                age?.let { Text("距上次通知确认 $it 秒") }
                Text("最近事件：" + preview.event.label)
                Text("状态变化 ${preview.changes} · 重复 ${preview.duplicates} · 未识别 ${preview.unrecognized}")
                Text("仅解析公开通知，不读取流体云私有数据；不作为独立导航依据。")
            }
        }
    }

    @Composable
    private fun PrivilegeCard() {
        val r = privilege
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Shizuku / UMS 能力诊断", style = MaterialTheme.typography.titleLarge)
                Text("Shizuku 安装：" + if (r.shizukuInstalled) "已安装" else "未检测到")
                Text("Dhizuku 安装：" + if (r.dhizukuInstalled) "已安装" else "未检测到")
                Text("服务：" + r.status + " · UID " + (r.uid?.toString() ?: "未知"))
                Button(enabled = r.running && r.uid == 2000 && !r.authorized, onClick = {
                    requestNote = if (PrivilegeProbe.request()) "已请求，请确认系统授权" else "无法请求，请检查 Shizuku 设置"
                    refreshPrivilege()
                }) { Text("申请 Shizuku 授权") }
                OutlinedButton(onClick = { refreshPrivilege() }) { Text("刷新 UMS 权限诊断") }
                if (requestNote.isNotEmpty()) Text(requestNote)
                Text("Pantanal UMS：" + if (r.umsInstalled) "已检测到" else "未检测到")
                Text("Decision Provider：" + if (r.providerFound) "已检测到" else "未检测到")
                if (r.providerFound) {
                    Text("导出 ${r.exported} · 启用 ${r.enabled} · 路径权限 ${r.pathRules}")
                    Text("声明读取权限：" + r.readPermission)
                    Text("普通应用：" + r.appRead.label)
                    Text("ADB shell：" + r.shellRead.label)
                }
                Text("Shell DUMP 权限：" + (r.shellDump?.toString() ?: "未检查"))
                Text("仅检查组件声明和权限，不查询私有 Provider 数据，不执行 shell 命令，不申请设备管理权限。权限满足不代表实际接口可读。")
            }
        }
    }

    @Composable
    private fun SnapshotCard(allowed: Boolean) {
        val s = snapshot
        val f = s.fields
        Card(Modifier.fillMaxWidth()) {
            Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("高德活动通知快照", style = MaterialTheme.typography.titleLarge)
                Button(enabled = allowed, onClick = {
                    if (snapshotRunning) snapshotRunning = false
                    else { snapshot = SnapshotSummary(); snapshotRunning = true }
                }) { Text(if (snapshotRunning) "停止快照" else "开始 60 秒诊断（1秒/次）") }
                Text("成功读取 ${s.reads} · 结构化变化 ${s.changes} · 失败 ${s.errors}")
                Text("当前高德通知 ${s.notifications} · 首次快照为基线")
                val rows = listOf("Title" to f.title, "Text" to f.text, "BigText" to f.bigText,
                    "SubText" to f.subText, "BigTitle" to f.bigTitle, "ShortCriticalText" to f.critical,
                    "OPLUS Live Alert" to f.oplus, "ProgressStyle" to f.progressStyle,
                    "Promoted Ongoing" to f.promoted, "Ongoing" to f.ongoing, "Progress" to f.progress)
                for ((label, present) in rows) {
                    Text(label + "：" + if (s.reads == 0) "未检测" else if (present) "有" else "无")
                }
                val g = s.guidance
                Text("快照解析：" + if (g == null) "暂无确认指令" else
                    g.direction.label + " / " + (g.distanceMeters?.let { "$it 米" } ?: "距离未知") + " / " + g.status.label)
                Text("离开界面自动停止；快照与被动回调独立计数。只比较字段存在性和有限导航值，未解析原文变化可能无法检测。OPLUS 字段仅检查存在性。")
            }
        }
    }
}
