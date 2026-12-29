package io.github.liu770172149.watchflash.parser

import io.github.liu770172149.watchflash.net.GatewayApi
import io.github.liu770172149.watchflash.capture.SentWindow
import io.github.liu770172149.watchflash.capture.shouldRetry
import io.github.liu770172149.watchflash.net.GatewayApiException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Calendar

class FlashCardParserTest {
    @Test
    fun blocksOtpAndBankingMessages() {
        assertTrue(SensitiveFilter.isBlocked("短信", "【某银行】您尾号1234的银行卡支出100.00元"))
        assertTrue(SensitiveFilter.isBlocked("通知", "您的登录验证码是 654321，5分钟内有效"))
        assertTrue(SensitiveFilter.isBlocked("Security", "Your OTP is 889900"))
        assertNull(FlashCardParser.parseAuto("短信", "【菜鸟】登录验证码 445566 请勿泄露"))
        assertNull(FlashCardParser.buildManualShareCard("测试", "支付密码 123456", 3600L))
    }

    @Test
    fun parsesParcelPickupCodesWithoutFalseBlock() {
        assertFalse(SensitiveFilter.isBlocked("菜鸟驿站", "凭取件码 12-3-4567 到东门驿站取件"))
        val c1 = FlashCardParser.parseAuto("菜鸟驿站", "您的包裹已到菜鸟驿站，凭取件码 12-3-4567 领取")
        assertNotNull(c1)
        assertEquals("parcel", c1!!.category)
        assertEquals("12-3-4567", c1.primaryCode)
        assertEquals(FlashCardParser.TTL_PARCEL_SEC, c1.ttlSec)

        val c2 = FlashCardParser.parseAuto("丰巢", "【丰巢快递柜】请凭取件码 87654321 取件")
        assertNotNull(c2)
        assertEquals("parcel", c2!!.category)
        assertEquals("87654321", c2.primaryCode)
    }

    @Test
    fun parsesTrainMovieAndHospitalNotices() {
        val train = FlashCardParser.parseAuto("铁路12306", "2026年12月30日G1234次，上海虹桥站开往杭州东站，14:20开，05车08F号，检票口A3", java.time.Instant.parse("2026-12-28T00:00:00Z").toEpochMilli())
        assertNotNull(train)
        assertEquals("train", train!!.category)
        assertEquals("train:2026-12-30:G1234", train.dedupeKey)
        assertEquals("05车08F", train.primaryCode)
        assertTrue(train.detail.contains("检票口A3"))

        val movie = FlashCardParser.parseAuto("猫眼电影", "购票成功：万达影城 6号厅5排8座，取票码：AB123456")
        assertNotNull(movie)
        assertEquals("movie", movie!!.category)
        assertEquals("AB123456", movie.primaryCode)

        val hospital = FlashCardParser.parseAuto("市一医院", "候诊提醒：内科2诊室，就诊号A028，您前面还有3人等待")
        assertNotNull(hospital)
        assertEquals("hospital", hospital!!.category)
        assertEquals("前方3人", hospital.primaryCode)
    }

    @Test
    fun handlesCrossYearShortTrainDateAndHyphenatedSubject() {
        val dec30 = Calendar.getInstance().apply {
            set(2026, Calendar.DECEMBER, 30, 10, 0, 0)
            set(Calendar.MILLISECOND, 0)
        }.timeInMillis
        val train = FlashCardParser.parseAuto(
            "网上购票系统-检票提醒",
            "1月2日G88次列车即将检票，检票口B6",
            nowMs = dec30
        )
        assertNotNull(train)
        assertEquals("train:2027-01-02:G88", train!!.dedupeKey)
        assertEquals("G88 列车", train.title)
        assertEquals("检票口B6", train.primaryCode)
    }

    @Test
    fun validatesGatewayCardIdUuidV4() {
        assertTrue(GatewayApi.isValidCardId("00010203-0405-4607-8809-0a0b0c0d0e0f"))
        assertFalse(GatewayApi.isValidCardId("../pair"))
        assertFalse(GatewayApi.isValidCardId("00010203-0405-1607-8809-0a0b0c0d0e0f"))
        assertFalse(GatewayApi.isValidCardId("not-a-uuid"))
    }

    @Test
    fun buildsManualShareCardWithLengthLimit() {
        val longText = "a".repeat(80)
        val card = FlashCardParser.buildManualShareCard("备忘", longText, 7200L)
        assertNotNull(card)
        assertEquals("note", card!!.category)
        assertEquals("phone_share", card.source)
        assertEquals(60, card.primaryCode.length)
        assertEquals(7200L, card.ttlSec)
    }

    @Test
    fun capturePolicyAndSafeTitles() {
        for (pkg in listOf("sms", "com.android.mms", "com.oplus.mms", "com.coloros.mms")) {
            assertFalse(FlashCardParser.permits(pkg, true, false, true, true))
        }
        assertFalse(FlashCardParser.permits("com.tencent.mm", true, true, false, false))
        assertFalse(FlashCardParser.permits("com.eg.android.AlipayGphone", true, true, false, false))
        assertTrue(FlashCardParser.permits("com.tencent.mm", true, true, true, false))
        assertEquals("快递取件", FlashCardParser.parseAuto("私人群聊", "取件码 123456")?.title)
        assertEquals("电影票", FlashCardParser.parseAuto("私人群聊", "电影票 取票码 123456")?.title)
        assertEquals("医院候诊", FlashCardParser.parseAuto("私人群聊", "医院 就诊号 A12")?.title)
        assertEquals("05车08A、05车08B", FlashCardParser.parseAuto("铁路", "G88次 05车08A号 05车08B号")?.primaryCode)
    }

    @Test
    fun onlySuccessfulDeliveryStartsCooldown() {
        var now = 0L
        val sent = SentWindow { now }
        assertFalse(sent.contains("fixture"))
        assertTrue(shouldRetry(java.io.IOException(), 0))
        assertFalse(sent.contains("fixture"))
        assertFalse(shouldRetry(java.io.IOException(), 2))
        sent.success("fixture")
        assertTrue(sent.contains("fixture"))
        now += 60000
        assertFalse(sent.contains("fixture"))
        val denied = GatewayApiException(401, "unauthorized", "test", "gateway")
        assertTrue(GatewayApi.revoked(denied, "gateway"))
        assertFalse(GatewayApi.revoked(denied, "other"))
        assertFalse(shouldRetry(denied, 0))
    }

    @Test
    fun isolatesTrainLegsAndUsesDepartureTime() {
        val now = java.time.Instant.parse("2026-12-28T00:00:00Z").toEpochMilli()
        val cards = FlashCardParser.parseAll("铁路", "12月30日G88次 14:00开 05车01A号 检票口C3，1月2日G89次 06车02B号 检票口B6", now)
        assertEquals(2, cards.size)
        assertEquals(60L * 3600, cards[0].ttlSec)
        assertEquals("05车01A", cards[0].primaryCode)
        assertTrue(cards[0].detail.contains("C3"))
        assertFalse(cards[0].detail.contains("B6"))
        assertEquals("train:2027-01-02:G89", cards[1].dedupeKey)
        assertEquals("06车02B", cards[1].primaryCode)
        assertNull(FlashCardParser.parseAuto("铁路", "2026年12月26日G88次 14:00开 检票口B6", now))
        assertNull(FlashCardParser.parseAuto("铁路", "2026年2月30日G88次 检票口B6", now))
    }

    @Test
    fun separatesVisitsAndLimitsOfflineMirrors() {
        val now = java.time.Instant.parse("2026-12-28T00:00:00Z").toEpochMilli()
        fun key(num: String, count: Int, source: String = "sms") =
            FlashCardParser.parseAll("医院", "2诊室 就诊号$num 前方还有${count}人", now, source).single().dedupeKey
        assertEquals(key("A12", 3), key("A12", 2))
        assertFalse(key("A12", 3) == key("B18", 3))
        assertFalse(key("A12", 3) == key("A12", 3, "com.tencent.mm"))
        val mirror = SentWindow { now }
        assertTrue(mirror.claim("first"))
        assertFalse(mirror.claim("first"))
    }
}
