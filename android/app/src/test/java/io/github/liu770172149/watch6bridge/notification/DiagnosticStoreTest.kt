package io.github.liu770172149.watch6bridge.notification

import org.junit.Assert.*
import org.junit.Test

class DiagnosticStoreTest {
    @Test fun rejectsUnselectedAndUnknownBeforeReadingFields() {
        val store = DiagnosticStore()
        store.connectionChanged(true)
        store.select(Source.AMAP, true)
        store.posted("me.ele") { error("must not read") }
        store.posted("unknown.app") { error("must not read") }
        assertTrue(store.state.value.counts.isEmpty())
    }

    @Test fun countsPresenceAndRemovalOnlyForSelectedSource() {
        val store = DiagnosticStore()
        store.connectionChanged(true)
        store.select(Source.MEITUAN, true)
        store.posted("com.sankuai.meituan.takeoutnew") { FieldPresence(title = true, progress = true) }
        store.removed("com.sankuai.meituan")
        assertEquals(Counts(posted = 1, removed = 1, title = 1, progress = 1), store.state.value.counts[Source.MEITUAN])
        store.select(Source.MEITUAN, false)
        assertTrue(store.state.value.counts.isEmpty())
    }

    @Test fun disconnectAndStopClearSelectionAndCounts() {
        val store = DiagnosticStore()
        store.connectionChanged(true)
        store.select(Source.AMAP, true)
        store.posted("com.autonavi.minimap") { FieldPresence(text = true) }
        store.stop()
        assertEquals(DiagnosticState(connected = true), store.state.value)
        store.connectionChanged(false)
        store.select(Source.AMAP, true)
        assertEquals(DiagnosticState(), store.state.value)
    }
}
