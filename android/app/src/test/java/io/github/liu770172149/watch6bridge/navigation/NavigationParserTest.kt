package io.github.liu770172149.watch6bridge.navigation

import org.junit.Assert.*
import org.junit.Test

class NavigationParserTest {
    private fun parse(s: String) = NavigationParser.parse(s, null, null)
    @Test fun distanceBeforeDirection() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.RIGHT, 378), parse("前方378米后右转"))
    }
    @Test fun directionBeforeDistance() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 378), parse("直行 378米"))
    }
    @Test fun kilometersConvert() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.LEFT, 1200), parse("1.2公里后左转"))
    }
    @Test fun splitFields() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.STRAIGHT, 378),
            NavigationParser.parse("继续直行", "378米", null))
    }
    @Test fun directionOnlyDoesNotInventDistance() {
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.U_TURN), parse("请掉头"))
    }
    @Test fun distanceOnlyIsNotGuidance() {
        assertNull(parse("378米"))
        assertNull(parse("剩余378米"))
    }
    @Test fun conflictsRejected() {
        assertNull(NavigationParser.parse("直行 378米", "右转 100米", null))
        assertNull(NavigationParser.parse("直行 378米", "直行 400米", null))
        assertNull(NavigationParser.parse("导航结束", "直行 100米", null))
    }
    @Test fun marketingAndUnrelatedRejected() {
        assertNull(parse("领券优惠，前方378米右转"))
        assertNull(parse("正在后台运行"))
        assertNull(parse("司机距离378米"))
        assertNull(parse("前方378米后右转广告"))
        assertNull(parse("直行路"))
        assertNull(parse("100001米后右转"))
        assertNull(parse("0".repeat(600)))
    }
    @Test fun statusOnly() {
        assertEquals(Guidance(NavigationStatus.REROUTING), parse("正在重新规划路线"))
        assertEquals(Guidance(NavigationStatus.ARRIVED), parse("已到达目的地"))
        assertEquals(Guidance(NavigationStatus.ENDED), parse("导航已结束"))
        assertEquals(Guidance(NavigationStatus.GUIDING), parse("导航中"))
        assertNull(parse("即将到达目的地"))
    }
    @Test fun noUntrustedTextInResult() {
        val value = parse("前方100米右转，进入示例路")
        assertEquals(Guidance(NavigationStatus.GUIDING, Direction.RIGHT, 100), value)
        assertFalse(value.toString().contains("示例路"))
    }
}
