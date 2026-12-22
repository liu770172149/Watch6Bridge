package io.github.liu770172149.watch6bridge.notification

import io.github.liu770172149.watch6bridge.navigation.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

/** M0 诊断只保留固定来源计数、字段存在性和有限导航枚举/距离；不保存通知正文或凭据。 */
enum class Source(val label: String, private val packages: Set<String>) {
    MEITUAN("美团", setOf("com.sankuai.meituan", "com.sankuai.meituan.takeoutnew")),
    ELEME("饿了么", setOf("me.ele")),
    AMAP("高德地图", setOf("com.autonavi.minimap"));

    companion object {
        fun fromPackage(pkg: String): Source? = entries.firstOrNull { pkg in it.packages }
    }
}

data class FieldPresence(
    val title: Boolean = false,
    val text: Boolean = false,
    val bigText: Boolean = false,
    val progress: Boolean = false
)

data class NotificationObservation(
    val fields: FieldPresence,
    val opaqueKey: String? = null,
    val guidance: Guidance? = null,
    val elapsedMs: Long = 0
)

data class Counts(
    val posted: Long = 0,
    val removed: Long = 0,
    val title: Long = 0,
    val text: Long = 0,
    val bigText: Long = 0,
    val progress: Long = 0
)

data class DiagnosticState(
    val connected: Boolean = false,
    val selected: Set<Source> = emptySet(),
    val counts: Map<Source, Counts> = emptyMap(),
    val navigation: NavigationPreview = NavigationPreview()
)

class DiagnosticStore {
    private val tracker = NavigationTracker()
    private val mutable = MutableStateFlow(DiagnosticState())
    val state = mutable.asStateFlow()

    @Synchronized fun connectionChanged(connected: Boolean) {
        tracker.reset()
        mutable.value = DiagnosticState(connected = connected)
    }

    @Synchronized fun select(source: Source, enabled: Boolean) {
        val old = mutable.value
        if (!old.connected) return
        if (!enabled && source == Source.AMAP) tracker.reset()
        mutable.value = if (enabled) old.copy(selected = old.selected + source)
        else old.copy(selected = old.selected - source, counts = old.counts - source, navigation = tracker.preview)
    }

    @Synchronized fun stop() {
        tracker.reset()
        mutable.value = DiagnosticState(connected = mutable.value.connected)
    }

    /** 白名单及用户选择均通过后才读取字段；lambda 结果不包含原始通知。 */
    fun posted(pkg: String, fields: () -> FieldPresence) = observe(pkg) { NotificationObservation(fields()) }

    @Synchronized fun observe(pkg: String, read: (Source) -> NotificationObservation) {
        val source = Source.fromPackage(pkg) ?: return
        val old = mutable.value
        if (!old.connected || source !in old.selected) return
        val observation = read(source)
        val f = observation.fields
        if (source == Source.AMAP) observation.opaqueKey?.let {
            tracker.posted(it, observation.guidance, observation.elapsedMs)
        }
        val c = old.counts[source] ?: Counts()
        val updated = c.copy(
            posted = c.posted + 1,
            title = c.title + if (f.title) 1 else 0,
            text = c.text + if (f.text) 1 else 0,
            bigText = c.bigText + if (f.bigText) 1 else 0,
            progress = c.progress + if (f.progress) 1 else 0
        )
        mutable.value = old.copy(counts = old.counts + (source to updated), navigation = tracker.preview)
    }

    @Synchronized fun removed(pkg: String, opaqueKey: (() -> String)? = null) {
        val source = Source.fromPackage(pkg) ?: return
        val old = mutable.value
        if (!old.connected || source !in old.selected) return
        val c = old.counts[source] ?: Counts()
        if (source == Source.AMAP) opaqueKey?.invoke()?.let { tracker.removed(it) }
        mutable.value = old.copy(counts = old.counts + (source to c.copy(removed = c.removed + 1)), navigation = tracker.preview)
    }
}

object Diagnostics {
    val store = DiagnosticStore()
}
