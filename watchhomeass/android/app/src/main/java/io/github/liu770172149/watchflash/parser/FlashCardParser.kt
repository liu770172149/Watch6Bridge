package io.github.liu770172149.watchflash.parser

import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.util.UUID
import java.util.Locale

data class ParsedFlashCard(
    val category: String,
    val title: String,
    val primaryCode: String,
    val detail: String,
    val dedupeKey: String,
    val ttlSec: Long,
    val source: String = "phone_auto"
)

/**
 * Structured parser for parcel pickup codes, 12306 train info/gates, movie tickets,
 * and hospital queue/appointment notices. Never transmits raw message text.
 */
object FlashCardParser {
    const val TTL_PARCEL_SEC = 72L * 3600L
    const val TTL_DEFAULT_SEC = 24L * 3600L

    private val smsPackages = setOf("com.android.mms", "com.oplus.mms", "com.coloros.mms")
    fun permits(pkg: String, notifications: Boolean, sms: Boolean, wechat: Boolean, alipay: Boolean): Boolean {
        if (pkg == "sms") return sms
        if (!notifications || pkg !in ALLOWED_PACKAGES) return false
        return when (pkg) {
            in smsPackages -> sms
            "com.tencent.mm" -> wechat
            "com.eg.android.AlipayGphone" -> alipay
            else -> true
        }
    }

    private val ALLOWED_PACKAGES = setOf(
        "com.cainiao.wireless",
        "com.fcbox.hivebox",
        "com.sf.activity",
        "com.MobileTicket",
        "com.taobao.movie.android",
        "com.sankuai.movie",
        "com.tencent.mm",
        "com.eg.android.AlipayGphone",
        "com.android.mms",
        "com.oplus.mms",
        "com.coloros.mms"
    )

    private val parcelHintRe = Regex("""(取件码|提货码|取货码|凭码|驿站|快递柜|丰巢|菜鸟|兔喜|妈妈驿站|近邻宝|速递易|包裹已到)""")
    private val parcelDashCodeRe = Regex("""\b(\d{1,3}-\d{1,3}-\d{3,5})\b""")
    private val parcelLabeledCodeRe = Regex("""(?:取件码|提货码|取货码|凭码|凭)[:：\s为是]*([A-Za-z0-9]{4,10}(?:-[A-Za-z0-9]{1,6}){0,2})""")
    private val parcelBrandRe = Regex("""(菜鸟驿站|丰巢快递柜|丰巢|兔喜生活|兔喜|妈妈驿站|近邻宝|速递易|顺丰|京东快递|中通|圆通|韵达|申通)""")

    private val trainHintRe = Regex("""(12306|铁路|检票口|车厢|次列车|二等座|一等座|商务座|硬卧|软卧|发车)""")
    private val trainNoRe = Regex("""\b([GDCZTKYL]\d{1,4})\b""")
    private val trainNoCnRe = Regex("""([GDCZTKYL]\d{1,4})次""")
    private val fullDateRe = Regex("""(20\d{2})[年\-/](\d{1,2})[月\-/](\d{1,2})日?""")
    private val shortDateRe = Regex("""(\d{1,2})月(\d{1,2})日""")
    private val timeRe = Regex("""(\d{1,2}):(\d{2})""")
    private val seatRe = Regex("""(\d{1,2})车(?:厢)?\s*(\d{1,3}[A-Fa-f]?号?|无座|上铺|中铺|下铺)""")
    private val gateRe = Regex("""检票口[:：\s]*([A-Za-z0-9\-]+)""")
    private val stationRe = Regex("""([\u4e00-\u9fa5]{2,8}站)\s*(?:开往|至|—|->|→|-)\s*([\u4e00-\u9fa5]{2,8}站)""")

    private val movieHintRe = Regex("""(电影票|影城|影院|取票码|淘票票|猫眼|影厅|排\d+座)""")
    private val movieCodeRe = Regex("""(?:取票码|兑换码|取票号)[:：\s为是]*([A-Za-z0-9\-]{4,16})""")
    private val movieSeatRe = Regex("""(\d+号?厅\s*\d+排\d+座)""")
    private val movieHallRe = Regex("""(\d+号厅)""")

    private val hospitalHintRe = Regex("""(医院|门诊|候诊|叫号|诊室|挂号成功|就诊号|排队|前方还有)""")
    private val hospitalQueueRe = Regex("""(?:前面|前方)(?:还有|等待)?\s*(\d+)\s*人""")
    private val hospitalRoomRe = Regex("""([A-Za-z0-9]{1,6}诊室|门诊[0-9A-Za-z一二三四五六七八九十]+楼?)""")
    private val hospitalNumRe = Regex("""(?:就诊号|排队号|序号|号码)[:：\s为是]*([A-Za-z]?\d{1,4}号?)""")

    private val chinaZone = ZoneId.of("Asia/Shanghai")
    private val legTrain = Regex("""[GDCZTKYL][0-9]{1,4}(?:次|\b)""")
    private val legDate = Regex("""20\d{2}[年/-]\d{1,2}[月/-]\d{1,2}日?|\d{1,2}月\d{1,2}日?""")

    fun parseAuto(title: String?, body: String?, nowMs: Long = System.currentTimeMillis()): ParsedFlashCard? =
        parseAll(title, body, nowMs).firstOrNull()

    fun parseAll(title: String?, body: String?, nowMs: Long, pkg: String = "sms"): List<ParsedFlashCard> {
        if (SensitiveFilter.isBlocked(title, body)) return emptyList()
        val text = cleanLine(body)
        val combined = (cleanLine(title) + " " + text).trim()
        if (combined.isEmpty()) return emptyList()
        parseParcel(combined)?.let { return listOf(it) }
        if (trainHintRe.containsMatchIn(combined)) {
            if (combined.contains("退票成功") || combined.contains("已退票")) return emptyList()
            val masked = gateRe.replace(text) { " ".repeat(it.value.length) }
            val legs = legTrain.findAll(masked).take(33).toList()
            if (legs.size > 32) return emptyList()
            if (legs.size > 1) {
                val dateFirst = legDate.containsMatchIn(text.substring(0, legs.first().range.first))
                var start = 0
                var inherited = ""
                return legs.mapIndexedNotNull { i, leg ->
                    var end = legs.getOrNull(i + 1)?.range?.first ?: text.length
                    if (dateFirst && i < legs.lastIndex) {
                        val nextDate = legDate.find(text, leg.range.last + 1)
                        if (nextDate != null && nextDate.range.first < end) end = nextDate.range.first
                    }
                    var part = text.substring(start, end)
                    start = end
                    val date = legDate.find(part)?.value
                    if (date == null) part = "$inherited $part" else inherited = date
                    parseTrain(part, nowMs)
                }
            }
            parseTrain(combined, nowMs)?.let { return listOf(it) }
        }
        parseMovie(combined)?.let { return listOf(it) }
        return listOfNotNull(parseHospital(combined, nowMs, pkg))
    }

    private fun parseParcel(combined: String): ParsedFlashCard? {
        if (!parcelHintRe.containsMatchIn(combined)) return null
        val code = parcelDashCodeRe.find(combined)?.groupValues?.get(1)
            ?: parcelLabeledCodeRe.find(combined)?.groupValues?.get(1)
            ?: return null
        val brand = parcelBrandRe.find(combined)?.groupValues?.get(1)
            ?: "快递取件"
        return ParsedFlashCard(
            category = "parcel",
            title = limitRunes(brand, 24),
            primaryCode = limitRunes(code, 32),
            detail = "快递取件码",
            dedupeKey = "parcel:${code.uppercase(Locale.ROOT)}",
            ttlSec = TTL_PARCEL_SEC
        )
    }

    private fun parseTrain(combined: String, nowMs: Long): ParsedFlashCard? {
        val trainNo = (trainNoCnRe.find(combined)?.groupValues?.get(1)
            ?: trainNoRe.find(combined)?.groupValues?.get(1))?.uppercase(Locale.ROOT)
            ?: return null

        val today = Instant.ofEpochMilli(nowMs).atZone(chinaZone).toLocalDate()
        val date = parseDate(combined, today) ?: return null
        val time = timeRe.find(combined)
        val depart = if (time == null) LocalTime.of(23, 59) else runCatching {
            LocalTime.of(time.groupValues[1].toInt(), time.groupValues[2].toInt())
        }.getOrNull() ?: return null
        val expiry = date.atTime(depart).atZone(chinaZone).plusHours(6).toEpochSecond()
        val ttl = (expiry - nowMs / 1000).coerceAtMost(16L * 86400)
        if (ttl < 60) return null
        val dateStr = date.toString()
        val seat = seatRe.findAll(combined).map {
            "${it.groupValues[1]}车${it.groupValues[2].removeSuffix("号")}"
        }.distinct().joinToString("、").ifEmpty { null }
        if (seat != null && seat.length > 64) return null
        val gate = gateRe.find(combined)?.groupValues?.get(1)
        val timeText = time?.let { "${it.groupValues[1].padStart(2, '0')}:${it.groupValues[2]}开" }
        val route = stationRe.find(combined)?.let {
            "${it.groupValues[1].removeSuffix("站")}→${it.groupValues[2].removeSuffix("站")}"
        }
        if (seat == null && gate == null && route == null) return null

        val title = if (route != null) "$trainNo $route" else "$trainNo 列车"
        val primary = seat ?: (gate?.let { "检票口$it" } ?: trainNo)
        val details = buildList {
            if (timeText != null) add(String.format(Locale.ROOT, "%02d-%02d %s", date.monthValue, date.dayOfMonth, timeText))
            if (gate != null) add("检票口$gate")
        }.joinToString(" · ")

        return ParsedFlashCard(
            category = "train",
            title = limitRunes(title, 32),
            primaryCode = limitRunes(primary, 64),
            detail = limitRunes(details, 64),
            dedupeKey = "train:$dateStr:$trainNo",
            ttlSec = ttl
        )
    }

    private fun parseDate(text: String, today: LocalDate): LocalDate? = runCatching {
        val full = fullDateRe.find(text)?.groupValues
        val short = shortDateRe.find(text)?.groupValues
        when {
            full != null -> LocalDate.of(full[1].toInt(), full[2].toInt(), full[3].toInt())
            short != null -> {
                val month = short[1].toInt()
                val day = short[2].toInt()
                val year = if (LocalDate.of(today.year, month, 1).plusDays(day - 1L) < today.minusDays(2)) today.year + 1 else today.year
                LocalDate.of(year, month, day)
            }
            else -> today
        }
    }.getOrNull()

    private fun parseMovie(combined: String): ParsedFlashCard? {
        if (!movieHintRe.containsMatchIn(combined)) return null
        val code = movieCodeRe.find(combined)?.groupValues?.get(1)
        val seat = movieSeatRe.find(combined)?.groupValues?.get(1)
        val hall = movieHallRe.find(combined)?.groupValues?.get(1)
        val primary = code ?: seat ?: return null
        val cardTitle = "电影票"
        val detail = listOfNotNull(seat?.takeIf { it != primary }, hall?.takeIf { seat == null }).joinToString(" · ")
        return ParsedFlashCard(
            category = "movie",
            title = limitRunes(cardTitle, 24),
            primaryCode = limitRunes(primary, 32),
            detail = limitRunes(detail, 64),
            dedupeKey = "movie:${primary.uppercase(Locale.ROOT)}",
            ttlSec = TTL_DEFAULT_SEC
        )
    }

    private fun parseHospital(combined: String, nowMs: Long, pkg: String): ParsedFlashCard? {
        if (!hospitalHintRe.containsMatchIn(combined)) return null
        val queue = hospitalQueueRe.find(combined)?.groupValues?.get(1)
        val room = hospitalRoomRe.find(combined)?.groupValues?.get(1)
        val num = hospitalNumRe.find(combined)?.groupValues?.get(1)
        val primary = when {
            queue != null -> "前方${queue}人"
            num != null -> "${num.removeSuffix("号")}号"
            room != null -> room
            else -> return null
        }
        val detail = listOfNotNull(
            room?.takeIf { it != primary },
            num?.takeIf { queue != null }?.let { "${it.removeSuffix("号")}号" }
        ).joinToString(" · ")
        val cardTitle = "医院候诊"
        val today = Instant.ofEpochMilli(nowMs).atZone(chinaZone).toLocalDate()
        val day = parseDate(combined, today) ?: return null
        val source = when (pkg) {
            in smsPackages -> "sms"
            "com.eg.android.AlipayGphone" -> "alipay"
            else -> pkg
        }
        // No patient name, message title or raw text enters the key.
        val visit = num?.removeSuffix("号")?.uppercase(Locale.ROOT) ?: UUID.randomUUID().toString().replace("-", "")
        return ParsedFlashCard(
            category = "hospital",
            title = limitRunes(cardTitle, 24),
            primaryCode = limitRunes(primary, 32),
            detail = limitRunes(detail, 64),
            dedupeKey = "hospital:$source:$day:${room.orEmpty()}:$visit",
            ttlSec = TTL_DEFAULT_SEC
        )
    }

    fun buildManualShareCard(
        titleInput: String,
        summaryInput: String,
        ttlSec: Long
    ): ParsedFlashCard? {
        if (SensitiveFilter.isBlocked(titleInput, summaryInput)) return null
        val summary = limitRunes(cleanLine(summaryInput), 60)
        if (summary.isEmpty()) return null
        val title = limitRunes(cleanLine(titleInput).ifEmpty { "临时闪卡" }, 24)
        val safeTtl = ttlSec.coerceIn(3600L, 72L * 3600L)
        return ParsedFlashCard(
            category = "note",
            title = title,
            primaryCode = summary,
            detail = "手机分享",
            dedupeKey = "",
            ttlSec = safeTtl,
            source = "phone_share"
        )
    }

    fun cleanLine(raw: CharSequence?): String {
        if (raw == null) return ""
        return raw.toString()
            .replace('\r', ' ')
            .replace('\n', ' ')
            .replace('\t', ' ')
            .replace(Regex("""\s+"""), " ")
            .trim()
    }

    fun limitRunes(text: String, maxCodePoints: Int): String {
        if (text.codePointCount(0, text.length) <= maxCodePoints) return text
        val end = text.offsetByCodePoints(0, maxCodePoints)
        return text.substring(0, end)
    }
}
