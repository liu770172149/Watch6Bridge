package io.github.liu770172149.watchflash.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class PhoneCredential(
    val serverUrl: String,
    val gatewayId: String,
    val deviceId: String,
    val deviceToken: String,
    val expiresAt: Long = 0
)

/**
 * Stores gateway token encrypted with Android Keystore AES-GCM and local toggle preferences.
 */
class AppPrefs(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences("watch_flash_prefs", Context.MODE_PRIVATE)

    companion object {
        private const val KEY_ALIAS = "watchflash_token_aes_v1"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    }

    fun permits(pkg: String) = io.github.liu770172149.watchflash.parser.FlashCardParser.permits(
        pkg, notifyCaptureEnabled, smsCaptureEnabled, wechatEnabled, alipayEnabled
    )

    var wechatEnabled: Boolean
        get() = prefs.getBoolean("wechat", false)
        set(value) { prefs.edit().putBoolean("wechat", value).apply() }

    var alipayEnabled: Boolean
        get() = prefs.getBoolean("alipay", false)
        set(value) { prefs.edit().putBoolean("alipay", value).apply() }

    var showDetails: Boolean
        get() = prefs.getBoolean("show_details", false)
        set(value) { prefs.edit().putBoolean("show_details", value).apply() }

    var notifyCaptureEnabled: Boolean
        get() = prefs.getBoolean("notify_capture_enabled", false)
        set(value) { prefs.edit().putBoolean("notify_capture_enabled", value).apply() }

    var smsCaptureEnabled: Boolean
        get() = prefs.getBoolean("sms_capture_enabled", false)
        set(value) { prefs.edit().putBoolean("sms_capture_enabled", value).apply() }

    var watchMirrorNotifyEnabled: Boolean
        get() = prefs.getBoolean("watch_mirror_notify_enabled", false)
        set(value) { prefs.edit().putBoolean("watch_mirror_notify_enabled", value).apply() }

    var lastServerUrl: String
        get() = prefs.getString("last_server_url", "https://") ?: "https://"
        set(value) { prefs.edit().putString("last_server_url", value).apply() }

    fun getOrCreateClientId(): String {
        val existing = prefs.getString("client_uuid", null)
        if (!existing.isNullOrBlank()) return existing
        val created = UUID.randomUUID().toString()
        prefs.edit().putString("client_uuid", created).apply()
        return created
    }

    fun saveCredential(cred: PhoneCredential) = synchronized(AppPrefs::class.java) {
        val (ivB64, ctB64) = encryptToken(cred.deviceToken)
        prefs.edit()
            .putInt("cred_schema_version", 1)
            .putString("cred_server_url", cred.serverUrl)
            .putString("cred_gateway_id", cred.gatewayId)
            .putString("cred_device_id", cred.deviceId)
            .putLong("cred_expiry", cred.expiresAt)
            .putString("cred_token_iv", ivB64)
            .putString("cred_token_ct", ctB64)
            .putString("last_server_url", cred.serverUrl)
            .commit()
    }

    fun loadCredential(): PhoneCredential? = synchronized(AppPrefs::class.java) {
        val url = prefs.getString("cred_server_url", null) ?: return null
        val gw = prefs.getString("cred_gateway_id", null) ?: return null
        val dev = prefs.getString("cred_device_id", null) ?: return null
        val iv = prefs.getString("cred_token_iv", null) ?: return null
        val ct = prefs.getString("cred_token_ct", null) ?: return null
        val token = decryptToken(iv, ct) ?: return null
        PhoneCredential(url, gw, dev, token, prefs.getLong("cred_expiry", 0))
    }

    fun wasCleared(deviceId: String): Boolean = prefs.getString("cred_device_id", null) != deviceId

    fun clearCredential(deviceId: String) = synchronized(AppPrefs::class.java) {
        if (prefs.getString("cred_device_id", null) != deviceId) return@synchronized
        prefs.edit()
            .remove("cred_server_url")
            .remove("cred_gateway_id")
            .remove("cred_device_id")
            .remove("cred_expiry")
            .remove("cred_token_iv")
            .remove("cred_token_ct")
            .commit()
    }

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = ks.getKey(KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    internal fun encryptToken(token: String, purpose: String = ""): Pair<String, String> {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        if (purpose.isNotEmpty()) cipher.updateAAD(purpose.toByteArray())
        val ct = cipher.doFinal(token.toByteArray(StandardCharsets.UTF_8))
        val ivB64 = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val ctB64 = Base64.encodeToString(ct, Base64.NO_WRAP)
        return ivB64 to ctB64
    }

    internal fun decryptToken(ivB64: String, ctB64: String, purpose: String = ""): String? {
        return try {
            val iv = Base64.decode(ivB64, Base64.NO_WRAP)
            val ct = Base64.decode(ctB64, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
            if (purpose.isNotEmpty()) cipher.updateAAD(purpose.toByteArray())
            String(cipher.doFinal(ct), StandardCharsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }
}
