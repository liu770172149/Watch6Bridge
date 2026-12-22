package io.github.liu770172149.watch6bridge.privilege

import org.junit.Assert.*
import org.junit.Test

class ReadPolicyTest {
    @Test fun nonExportedBlocked() { assertEquals(AccessHint.BLOCKED, ReadPolicy.assess(true, false, true, false)) }
    @Test fun deniedBlocked() { assertEquals(AccessHint.BLOCKED, ReadPolicy.assess(true, true, false, false)) }
    @Test fun disabledBlocked() { assertEquals(AccessHint.BLOCKED, ReadPolicy.assess(false, true, true, false)) }
    @Test fun missingAuthorizationUnknown() { assertEquals(AccessHint.UNKNOWN, ReadPolicy.assess(true, true, null, false)) }
    @Test fun pathRulesUnknown() { assertEquals(AccessHint.UNKNOWN, ReadPolicy.assess(true, true, true, true)) }
    @Test fun declaredAccessNotRuntimeProof() { assertEquals(AccessHint.POSSIBLE, ReadPolicy.assess(true, true, true, false)) }
}
