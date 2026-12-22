package io.github.liu770172149.watch6bridge.notification

import io.github.liu770172149.watch6bridge.navigation.*
import org.junit.Assert.*
import org.junit.Test

class NavigationIntegrationTest {
    private val amap = "com.autonavi.minimap"
    @Test fun gateBeforeReadingAndClearWhenDeselected() {
        val s = DiagnosticStore()
        s.connectionChanged(true)
        s.observe(amap) { error("unselected") }
        s.select(Source.AMAP, true)
        s.observe(amap) {
            assertEquals(Source.AMAP, it)
            NotificationObservation(FieldPresence(text = true), "opaque",
                Guidance(NavigationStatus.GUIDING, Direction.RIGHT, 100), 10)
        }
        assertEquals(100, s.state.value.navigation.guidance?.distanceMeters)
        s.select(Source.AMAP, false)
        assertNull(s.state.value.navigation.guidance)
        assertEquals(NavigationPreview(), s.state.value.navigation)
    }

    @Test fun removalAndDisconnect() {
        val s = DiagnosticStore()
        s.connectionChanged(true)
        s.select(Source.AMAP, true)
        s.observe(amap) { NotificationObservation(FieldPresence(), "opaque",
            Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 10), 10) }
        s.removed(amap) { "other" }
        assertNotNull(s.state.value.navigation.guidance)
        s.removed(amap) { "opaque" }
        assertNull(s.state.value.navigation.guidance)
        s.connectionChanged(false)
        assertEquals(DiagnosticState(), s.state.value)
    }
}
