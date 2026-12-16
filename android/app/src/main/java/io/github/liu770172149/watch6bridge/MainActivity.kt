package io.github.liu770172149.watch6bridge

import android.app.NotificationManager
import android.content.ComponentName
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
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
            Text(BuildConfig.VERSION_NAME + " · M0 工程预研")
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
            Text("仅勾选的应用统计新发布/更新、撤销及字段是否存在。不读取字段值，不保存正文，不发送网络请求。字段存在不代表有可用业务数据。")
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
            OutlinedButton(onClick = { Diagnostics.store.stop() }) { Text("停止诊断并清空计数") }
            Text("诊断选择仅在进程内有效。切换到其他应用测试后请返回并停止；断开监听或撤销权限会清空状态。M0 不包含配对和同步服务。")
        }
    }
}
