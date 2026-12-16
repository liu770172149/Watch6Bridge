package io.github.liu770172149.watch6bridge.notification

import io.github.liu770172149.watch6bridge.navigation.Guidance

/** Only fixed schema labels, counts and bounded navigation values are visible. */
data class ExtendedFields(
    val title: Boolean = false, val text: Boolean = false, val bigText: Boolean = false,
    val subText: Boolean = false, val bigTitle: Boolean = false, val critical: Boolean = false,
    val oplus: Boolean = false, val progressStyle: Boolean = false,
    val promoted: Boolean = false, val ongoing: Boolean = false,
    val progress: Boolean = false
)

data class SnapshotSample(val fields: ExtendedFields, val guidance: Guidance?)
data class SnapshotSummary(
    val reads: Int = 0, val changes: Int = 0, val errors: Int = 0,
    val notifications: Int = 0, val fields: ExtendedFields = ExtendedFields(),
    val guidance: Guidance? = null
)

/** Compares only structured observations, not raw notification content or identifiers.
 * A change in an unparsed raw string of the same field shape is intentionally not counted.
 */
class SnapshotComparator {
    private var previous: Map<SnapshotSample, Int>? = null
    var summary = SnapshotSummary()
        private set

    fun accept(samples: List<SnapshotSample>?) {
        if (samples == null) {
            summary = summary.copy(errors = summary.errors + 1, guidance = null)
            return
        }
        val shape = samples.groupingBy { it }.eachCount()
        val changed = previous?.let { it != shape } == true
        previous = shape
        val f = samples.map { it.fields }
        summary = summary.copy(
            reads = summary.reads + 1, changes = summary.changes + if (changed) 1 else 0,
            notifications = samples.size,
            fields = ExtendedFields(
                f.any { it.title }, f.any { it.text }, f.any { it.bigText },
                f.any { it.subText }, f.any { it.bigTitle }, f.any { it.critical },
                f.any { it.oplus }, f.any { it.progressStyle }, f.any { it.promoted },
                f.any { it.ongoing }, f.any { it.progress }
            ),
            guidance = samples.mapNotNull { it.guidance }.distinct().singleOrNull()
        )
    }
}
