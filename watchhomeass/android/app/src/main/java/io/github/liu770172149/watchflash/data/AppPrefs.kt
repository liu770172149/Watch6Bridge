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
    val deviceToken: String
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

    var notifyCaptureEnabled: Boolean
        get() = prefs.getBoolean("notify_capture_enabled", true)
        set(value) { prefs.edit().putBoolean("notify_capture_enabled", value).apply() }

    var smsCaptureEnabled: Boolean
        get() = prefs.getBoolean("sms_capture_enabled", true)
        set(value) { prefs.edit().putBoolean("sms_capture_enabled", value).apply() }

    var watchMirrorNotifyEnabled: Boolean
        get() = prefs.getBoolean("watch_mirror_notify_enabled", true)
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

    fun saveCredential(cred: PhoneCredential) {
        val (ivB64, ctB64) = encryptToken(cred.deviceToken)
        prefs.edit()
            .putString("cred_server_url", cred.serverUrl)
            .putString("cred_gateway_id", cred.gatewayId)
            .putString("cred_device_id", cred.deviceId)
            .putString("cred_token_iv", ivB64)
            .putString("cred_token_ct", ctB64)
            .putString("last_server_url", cred.serverUrl)
            .apply()
    }

    fun loadCredential(): PhoneCredential? {
        val url = prefs.getString("cred_server_url", null) ?: return null
        val gw = prefs.getString("cred_gateway_id", null) ?: return null
        val dev = prefs.getString("cred_device_id", null) ?: return null
        val iv = prefs.getString("cred_token_iv", null) ?: return null
        val ct = prefs.getString("cred_token_ct", null) ?: return null
        val token = decryptToken(iv, ct) ?: return null
        return PhoneCredential(url, gw, dev, token)
    }

    fun clearCredential() {
        prefs.edit()
            .remove("cred_server_url")
            .remove("cred_gateway_id")
            .remove("cred_device_id")
            .remove("cred_token_iv")
            .remove("cred_token_ct")
            .apply()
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

    private fun encryptToken(token: String): Pair<String, String> {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val ct = cipher.doFinal(token.toByteArray(StandardCharsets.UTF_8))
        val ivB64 = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
        val ctB64 = Base64.encodeToString(ct, Base64.NO_WRAP)
        return ivB64 to ctB64
    }

    private fun decryptToken(ivB64: String, ctB64: String): String? {
        return try {
            val iv = Base64.decode(ivB64, Base64.NO_WRAP)
            val ct = Base64.decode(ctB64, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ct), StandardCharsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }
}
