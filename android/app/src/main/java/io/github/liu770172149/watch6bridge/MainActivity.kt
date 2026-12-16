package io.github.liu770172149.watch6bridge

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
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
    private var access by mutableStateOf(false)
    private var network by mutableStateOf("未检查")

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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
        Column(
            Modifier.fillMaxSize().safeDrawingPadding().verticalScroll(rememberScrollState()).padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)
        ) {
            Text("Watch6Bridge", style = MaterialTheme.typography.headlineMedium)
            Text(BuildConfig.VERSION_NAME + " · M0 导航解析预研")
            Text("Android " + Build.VERSION.RELEASE + " / API " + Build.VERSION.SDK_INT)
            Text("默认网络：" + network + "（不代表手表可达）")
            Text("通知权限：" + if (access) "已授权" else "未授权")
            Text("监听服务：" + if (state.connected) "已连接" else "未连接")
            Button(onClick = { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }) {
                Text("打开通知访问设置")
            }
            OutlinedButton(onClick = { refresh() }) { Text("刷新设备状态") }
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
            }
            OutlinedButton(onClick = { Diagnostics.store.stop() }) { Text("停止诊断并清空计数") }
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
}
