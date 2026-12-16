package io.github.liu770172149.watch6bridge.navigation

enum class Direction(val label: String, val arrow: String) {
    STRAIGHT("直行", "↑"), LEFT("左转", "←"), RIGHT("右转", "→"),
    U_TURN("掉头", "↶"), KEEP_LEFT("靠左", "↖"), KEEP_RIGHT("靠右", "↗"),
    ROUNDABOUT("环岛", "⟳"), UNKNOWN("方向未知", "·")
}

enum class NavigationStatus(val label: String) {
    GUIDING("导航中"), REROUTING("重新规划"), ARRIVED("到达目的地"), ENDED("导航结束")
}

/** Only finite enums and a bounded distance can leave the parser. No raw strings. */
data class Guidance(
    val status: NavigationStatus,
    val direction: Direction = Direction.UNKNOWN,
    val distanceMeters: Int? = null
)

object NavigationParser {
    private val action = "继续直行|向左转|向右转|左转|右转|直行|掉头|靠左|靠右|进入环岛|驶出环岛|环岛"
    private val distance = """([0-9]{1,6}(?:\.[0-9]{1,3})?)\s*(公里|千米|km|米|m)"""
    private val prefix = """^(?:前方\s*|请\s*)?"""
    private val suffix = """(?=$|[\s，。；、,;！!：:]|进入|驶入|沿|至|到|后)"""
    private val distanceFirst = Regex(prefix + distance + """\s*(?:后\s*)?($action)""" + suffix, RegexOption.IGNORE_CASE)
    private val actionFirst = Regex(prefix + "($action)" + """\s*(?:前方\s*)?$distance""" + suffix, RegexOption.IGNORE_CASE)
    private val actionOnly = Regex(prefix + "($action)" + suffix)
    private val distanceOnly = Regex(prefix + distance + """\s*$""", RegexOption.IGNORE_CASE)
    private val noise = Regex("验证码|取餐码|优惠|领券|广告|签到|位置共享|后台运行|后台定位|司机|打车|订单")
    private val ended = Regex("""^(?:本次)?(?:导航已结束|导航结束|已结束导航|已退出导航|已取消导航)(?:[。！!]|$)""")
    private val arrived = Regex("""^(?:您)?(?:已到达目的地|到达目的地)(?:[。！!]|$)""")
    private val rerouting = Regex("""^(?:正在)?(?:重新规划路线|重新规划|路线重新规划中)(?:[。！!…]|$)""")
    private val generic = Regex("""^(?:正在导航|导航中|高德地图正在导航)(?:[。！!]|$)""")

    private fun direction(value: String): Direction = when (value) {
        "继续直行", "直行" -> Direction.STRAIGHT
        "向左转", "左转" -> Direction.LEFT
        "向右转", "右转" -> Direction.RIGHT
        "掉头" -> Direction.U_TURN
        "靠左" -> Direction.KEEP_LEFT
        "靠右" -> Direction.KEEP_RIGHT
        "进入环岛", "驶出环岛", "环岛" -> Direction.ROUNDABOUT
        else -> Direction.UNKNOWN
    }

    private fun meters(number: String, unit: String): Int? {
        val n = number.toDoubleOrNull() ?: return null
        val m = n * if (unit.equals("km", true) || unit == "公里" || unit == "千米") 1000 else 1
        if (!m.isFinite() || m < 0 || m > 100000) return null
        return kotlin.math.round(m).toInt()
    }

    /** Each field is inspected transiently. Contradictory guidance is not guessed.
     * Distance-only text is accepted only with a separate explicit direction,
     * and only when both fields came from the same notification callback.
     */
    fun parse(title: CharSequence?, text: CharSequence?, expanded: CharSequence?): Guidance? {
        val fields = listOfNotNull(title, text, expanded).filter { it.length in 1..512 }
            .map { it.toString().trim() }.filter { it.isNotEmpty() }
        if (fields.isEmpty() || fields.any { noise.containsMatchIn(it) }) return null
        val states = fields.mapNotNull {
            when {
                ended.containsMatchIn(it) -> NavigationStatus.ENDED
                arrived.containsMatchIn(it) -> NavigationStatus.ARRIVED
                rerouting.containsMatchIn(it) -> NavigationStatus.REROUTING
                else -> null
            }
        }.distinct()
        val pairs = mutableListOf<Guidance>()
        val directions = mutableSetOf<Direction>()
        val distances = mutableSetOf<Int>()
        var invalidDistance = false
        for (field in fields) {
            val first = distanceFirst.find(field)
            val second = actionFirst.find(field)
            if (first != null || second != null) {
                val d: Direction
                val m: Int?
                if (first != null) {
                    d = direction(first.groupValues[3])
                    m = meters(first.groupValues[1], first.groupValues[2])
                } else {
                    d = direction(second!!.groupValues[1])
                    m = meters(second.groupValues[2], second.groupValues[3])
                }
                if (m == null) invalidDistance = true
                else pairs.add(Guidance(NavigationStatus.GUIDING, d, m))
                directions.add(d)
            } else {
                actionOnly.find(field)?.let { directions.add(direction(it.groupValues[1])) }
                distanceOnly.find(field)?.let {
                    val m = meters(it.groupValues[1], it.groupValues[2])
                    if (m == null) invalidDistance = true else distances.add(m)
                }
            }
        }
        if (states.size > 1 || invalidDistance || directions.size > 1) return null
        if (states.size == 1) {
            // Terminal or rerouting text mixed with maneuver evidence is ambiguous.
            if (directions.isNotEmpty() || distances.isNotEmpty()) return null
            return Guidance(states.single())
        }
        val pairDistances = pairs.mapNotNull { it.distanceMeters }.toSet()
        if ((pairDistances + distances).size > 1) return null
        val d = directions.singleOrNull()
        if (d != null) return Guidance(NavigationStatus.GUIDING, d, (pairDistances + distances).singleOrNull())
        if (fields.any { generic.containsMatchIn(it) }) return Guidance(NavigationStatus.GUIDING)
        return null
    }
}
