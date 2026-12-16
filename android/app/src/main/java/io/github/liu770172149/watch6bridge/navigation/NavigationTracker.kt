package io.github.liu770172149.watch6bridge.navigation

enum class NavigationEvent(val label: String) {
    WAITING("等待通知"), UPDATED("已更新"), DUPLICATE("重复通知"), UNRECOGNIZED("未识别导航字段"),
    REMOVED("通知已撤销"), ENDED("导航已结束")
}

data class NavigationPreview(
    val guidance: Guidance? = null,
    val observedElapsedMs: Long? = null,
    val changes: Long = 0,
    val duplicates: Long = 0,
    val unrecognized: Long = 0,
    val event: NavigationEvent = NavigationEvent.WAITING
)

/** One current preview; caller serializes access. Key is a process-local opaque digest.
 * An unrelated removal never clears the current card. Same-key unrecognized updates
 * invalidate the previous guidance instead of replaying an obsolete maneuver.
 */
class NavigationTracker {
    private var activeKey: String? = null
    var preview = NavigationPreview()
        private set

    fun reset() {
        activeKey = null
        preview = NavigationPreview()
    }

    fun posted(key: String, guidance: Guidance?, now: Long) {
        val old = preview
        if (guidance == null) {
            preview = old.copy(
                guidance = if (activeKey == key) null else old.guidance,
                observedElapsedMs = if (activeKey == key) null else old.observedElapsedMs,
                unrecognized = old.unrecognized + 1,
                event = NavigationEvent.UNRECOGNIZED
            )
            return
        }
        if (guidance.status == NavigationStatus.ENDED || guidance.status == NavigationStatus.ARRIVED) {
            if (activeKey != null && activeKey != key) return
            val repeated = old.guidance == null && old.event == NavigationEvent.ENDED
            activeKey = null
            preview = old.copy(guidance = null, observedElapsedMs = null,
                changes = old.changes + if (repeated) 0 else 1,
                duplicates = old.duplicates + if (repeated) 1 else 0,
                event = NavigationEvent.ENDED)
            return
        }
        val same = old.guidance == guidance && activeKey == key
        activeKey = key
        preview = old.copy(
            guidance = guidance, observedElapsedMs = now,
            changes = old.changes + if (same) 0 else 1,
            duplicates = old.duplicates + if (same) 1 else 0,
            event = if (same) NavigationEvent.DUPLICATE else NavigationEvent.UPDATED
        )
    }

    fun removed(key: String) {
        if (activeKey != key) return
        activeKey = null
        preview = preview.copy(guidance = null, observedElapsedMs = null,
            changes = preview.changes + 1, event = NavigationEvent.REMOVED)
    }
}
