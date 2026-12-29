package io.github.liu770172149.watchflash.net

import io.github.liu770172149.watchflash.parser.ParsedFlashCard
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import javax.net.ssl.HttpsURLConnection

data class PairResult(
    val gatewayId: String,
    val deviceId: String,
    val deviceToken: String,
    val role: String,
    val expiresAt: Long
)

data class RemoteFlashCard(
    val id: String,
    val category: String,
    val title: String,
    val primaryCode: String,
    val detail: String,
    val source: String,
    val expiresAt: Long,
    val version: String = ""
)

class GatewayApiException(val status: Int, val code: String, message: String, val gatewayId: String = "") : Exception(message)

/**
 * Minimal HTTPS-only client for Watch6Gateway /watch/v1 phone-role endpoints.
 */
object GatewayApi {
    private const val CONNECT_TIMEOUT_MS = 8000
    private const val READ_TIMEOUT_MS = 8000
    private const val MAX_RESPONSE_BYTES = 128 * 1024
    private val UUID_V4_RE = Regex("^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$")

    fun revoked(e: Exception, gateway: String): Boolean = e is GatewayApiException &&
        e.status == 401 && e.code == "unauthorized" && e.gatewayId == gateway && gateway.isNotBlank()

    fun isValidCardId(cardId: String): Boolean = UUID_V4_RE.matches(cardId)

    fun normalizeHttpsOrigin(raw: String): String {
        val trimmed = raw.trim().trimEnd('/')
        val uri = URI(trimmed)
        if (!uri.scheme.equals("https", ignoreCase = true) || uri.host.isNullOrBlank()) {
            throw IllegalArgumentException("仅支持 https:// 域名地址")
        }
        if (uri.userInfo != null || !uri.rawQuery.isNullOrEmpty() || !uri.rawFragment.isNullOrEmpty()) {
            throw IllegalArgumentException("网关地址不能包含凭据、查询参数或片段")
        }
        if (!uri.path.isNullOrEmpty() && uri.path != "/") {
            throw IllegalArgumentException("请填写根域名，不要包含路径")
        }
        val portPart = if (uri.port > 0) ":${uri.port}" else ""
        return "https://${uri.host}$portPart"
    }

    fun pair(serverUrl: String, pairCode: String, clientId: String, deviceName: String): PairResult {
        val base = normalizeHttpsOrigin(serverUrl)
        val payload = JSONObject()
            .put("pairCode", pairCode.trim())
            .put("deviceId", clientId)
            .put("deviceName", deviceName)
        val obj = requestJson("POST", "$base/watch/v1/pair", null, payload)
        val role = obj.optString("role", "")
        if (role != "phone") {
            throw GatewayApiException(403, "wrong_role", "请使用飞牛管理界面生成的「手机闪卡配对码」")
        }
        return PairResult(
            gatewayId = obj.getString("gatewayId"),
            deviceId = obj.getString("deviceId"),
            deviceToken = obj.getString("deviceToken"),
            role = role,
            expiresAt = obj.optLong("expiresAt", 0L)
        )
    }

    fun listCards(serverUrl: String, token: String): List<RemoteFlashCard> {
        val base = normalizeHttpsOrigin(serverUrl)
        val obj = requestJson("GET", "$base/watch/v1/cards", token, null)
        val arr = obj.optJSONArray("flashCards") ?: JSONArray()
        val out = ArrayList<RemoteFlashCard>(arr.length())
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            out.add(
                RemoteFlashCard(
                    id = item.optString("id", ""),
                    version = item.optString("version", ""),
                    category = item.optString("category", "note"),
                    title = item.optString("title", ""),
                    primaryCode = item.optString("primaryCode", ""),
                    detail = item.optString("detail", ""),
                    source = item.optString("source", ""),
                    expiresAt = item.optLong("expiresAt", 0L)
                )
            )
        }
        return out
    }

    fun upsertCard(serverUrl: String, token: String, card: ParsedFlashCard, eventMs: Long = 0, eventId: String = ""): RemoteFlashCard {
        val base = normalizeHttpsOrigin(serverUrl)
        val payload = JSONObject()
            .put("category", card.category)
            .put("title", card.title)
            .put("primaryCode", card.primaryCode)
            .put("detail", card.detail)
            .put("source", card.source)
            .put("ttlSec", card.ttlSec)
        if (eventMs > 0 && eventId.isNotBlank()) {
            payload.put("eventMs", eventMs).put("eventId", eventId)
        }
        if (card.dedupeKey.isNotEmpty()) {
            payload.put("dedupeKey", card.dedupeKey)
        }
        val obj = requestJson("POST", "$base/watch/v1/cards", token, payload)
        val c = obj.getJSONObject("card")
        return RemoteFlashCard(
            id = c.getString("id"),
            version = c.optString("version", ""),
            category = c.getString("category"),
            title = c.getString("title"),
            primaryCode = c.getString("primaryCode"),
            detail = c.optString("detail", ""),
            source = c.optString("source", card.source),
            expiresAt = c.optLong("expiresAt", 0L)
        )
    }

    fun deleteCard(serverUrl: String, token: String, cardId: String, version: String) {
        val base = normalizeHttpsOrigin(serverUrl)
        if (!isValidCardId(cardId)) {
            throw IllegalArgumentException("非法的闪卡 ID")
        }
        require(version.matches(Regex("[0-9a-f]{64}"))) { "请先升级网关并刷新闪卡" }
        requestJson("DELETE", "$base/watch/v1/cards/$cardId", token, null, version)
    }

    fun unpair(serverUrl: String, token: String, gateway: String) {
        val base = normalizeHttpsOrigin(serverUrl)
        val reply = requestJson("DELETE", "$base/watch/v1/pair", token, null)
        check(reply.optBoolean("ok") && reply.optString("gatewayId") == gateway) { "远端撤销未确认" }
    }

    private fun readBoundedText(stream: java.io.InputStream): String {
        val out = java.io.ByteArrayOutputStream()
        val buf = ByteArray(4096)
        var total = 0
        stream.use { input ->
            while (true) {
                val n = input.read(buf)
                if (n <= 0) break
                total += n
                if (total > MAX_RESPONSE_BYTES) {
                    throw GatewayApiException(502, "response_too_large", "网关响应体积超过上限")
                }
                out.write(buf, 0, n)
            }
        }
        return out.toString(StandardCharsets.UTF_8.name())
    }

    private fun requestJson(method: String, urlStr: String, token: String?, body: JSONObject?, version: String? = null): JSONObject {
        val conn = (URL(urlStr).openConnection() as HttpsURLConnection).apply {
            requestMethod = method
            if (version != null) setRequestProperty("X-Flash-Version", version)
            if (method == "POST" && token == null) setRequestProperty("X-Watch-Role", "phone")
            instanceFollowRedirects = false
            useCaches = false
            connectTimeout = CONNECT_TIMEOUT_MS
            readTimeout = READ_TIMEOUT_MS
            setRequestProperty("Accept", "application/json")
            if (!token.isNullOrEmpty()) {
                setRequestProperty("Authorization", "Bearer $token")
            }
            if (body != null) {
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
            }
        }
        try {
            if (body != null) {
                val bytes = body.toString().toByteArray(StandardCharsets.UTF_8)
                conn.outputStream.use { it.write(bytes) }
            }
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val text = if (stream != null) readBoundedText(stream) else ""
            val json = try {
                if (text.isNotBlank()) JSONObject(text) else JSONObject()
            } catch (_: Exception) {
                JSONObject()
            }
            if (json.optInt("schemaVersion") != 1 || json.optString("gatewayId").isBlank()) {
                throw GatewayApiException(502, "invalid_response", "网关响应未确认")
            }
            if (status !in 200..299) {
                val code = json.optString("code", "http_$status")
                throw GatewayApiException(status, code, "网关返回 $status", json.optString("gatewayId"))
            }
            return json
        } finally {
            conn.disconnect()
        }
    }
}
