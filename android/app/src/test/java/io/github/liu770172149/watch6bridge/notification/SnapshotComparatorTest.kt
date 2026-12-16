package io.github.liu770172149.watch6bridge.notification

import io.github.liu770172149.watch6bridge.navigation.*
import org.junit.Assert.*
import org.junit.Test

class SnapshotComparatorTest {
    private val sample = SnapshotSample(ExtendedFields(critical = true, oplus = true),
        Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 90))
    @Test fun baselineAndRepeat() {
        val c = SnapshotComparator()
        c.accept(listOf(sample))
        c.accept(listOf(sample))
        assertEquals(2, c.summary.reads)
        assertEquals(0, c.summary.changes)
        assertTrue(c.summary.fields.oplus)
    }
    @Test fun changedAndRemoved() {
        val c = SnapshotComparator()
        c.accept(listOf(sample))
        c.accept(listOf(sample.copy(guidance = sample.guidance!!.copy(distanceMeters = 74))))
        c.accept(emptyList())
        assertEquals(2, c.summary.changes)
        assertNull(c.summary.guidance)
    }
    @Test fun errorsNotEmptySnapshot() {
        val c = SnapshotComparator()
        c.accept(listOf(sample))
        c.accept(null)
        assertEquals(1, c.summary.errors)
        assertEquals(1, c.summary.notifications)
        assertEquals(0, c.summary.changes)
        assertNull(c.summary.guidance)
    }
    @Test fun conflictingGuidanceNotGuessed() {
        val c = SnapshotComparator()
        c.accept(listOf(sample, sample.copy(guidance = sample.guidance!!.copy(direction = Direction.RIGHT))))
        assertNull(c.summary.guidance)
    }
    @Test fun extraTextFields() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 90),
            NavigationParser.parse(null, null, null, "直行", null, "90米"))
    }
}
