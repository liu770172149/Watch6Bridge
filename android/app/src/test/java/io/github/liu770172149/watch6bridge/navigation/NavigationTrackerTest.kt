package io.github.liu770172149.watch6bridge.navigation

import org.junit.Assert.*
import org.junit.Test

class NavigationTrackerTest {
    private val first = Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 378)
    private val second = first.copy(distanceMeters = 200)

    @Test fun updatesAndDeduplicates() {
        val t = NavigationTracker()
        t.posted("a", first, 10)
        t.posted("a", first, 20)
        assertEquals(1L, t.preview.changes)
        assertEquals(1L, t.preview.duplicates)
        assertEquals(20L, t.preview.observedElapsedMs)
        t.posted("a", second, 30)
        assertEquals(second, t.preview.guidance)
        assertEquals(2L, t.preview.changes)
    }

    @Test fun unrelatedRemovalAndUnknownDoNotEraseCard() {
        val t = NavigationTracker()
        t.posted("a", first, 10)
        t.posted("b", null, 20)
        t.removed("b")
        assertEquals(first, t.preview.guidance)
        t.removed("a")
        assertNull(t.preview.guidance)
        assertEquals(NavigationEvent.REMOVED, t.preview.event)
    }

    @Test fun sameKeyUnknownClearsObsoleteDirection() {
        val t = NavigationTracker()
        t.posted("a", first, 10)
        t.posted("a", null, 20)
        assertNull(t.preview.guidance)
        assertNull(t.preview.observedElapsedMs)
    }

    @Test fun newKeyOldRemovalAndExplicitEnd() {
        val t = NavigationTracker()
        t.posted("a", first, 10)
        t.posted("b", second, 20)
        t.removed("a")
        t.posted("a", Guidance(NavigationStatus.ENDED), 25)
        assertEquals(second, t.preview.guidance)
        t.posted("b", Guidance(NavigationStatus.ARRIVED), 30)
        assertNull(t.preview.guidance)
        assertEquals(NavigationEvent.ENDED, t.preview.event)
        t.reset()
        assertEquals(NavigationPreview(), t.preview)
    }
}
