package io.github.liu770172149.watchflash.net

import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.net.URI
import java.net.URL
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.util.Locale
import javax.net.ssl.HttpsURLConnection

data class OtaVersionInfo(
    val versionCode: Int,
    val versionName: String,
    val gitSha: String,
    val shortSha: String,
    val commitTitle: String,
    val builtAt: String,
    val apkSize: Long,
    val apkSha256: String,
    val downloadUrl: String,
    val releaseUrl: String
)

/**
 * Checks and downloads WatchFlash APK updates from the GitHub rolling prerelease
 * (watchflash-latest), enforcing HTTPS GitHub host allowlisting and SHA-256 verification.
 */
object AppUpdater {
    const val MANIFEST_URL =
        "https://github.com/liu770172149/Watch6Bridge/releases/download/watchflash-latest/version.json"

    private const val CONNECT_TIMEOUT_MS = 10_000
    private const val MANIFEST_READ_TIMEOUT_MS = 10_000
    private const val APK_READ_TIMEOUT_MS = 25_000
    private const val MAX_REDIRECTS = 5
    private const val MAX_MANIFEST_BYTES = 32 * 1024
    private const val MAX_APK_BYTES = 32L * 1024L * 1024L
    private val SHA256_RE = Regex("^[0-9a-f]{64}$")

    fun isAllowedDownloadUrl(raw: String): Boolean {
        val uri = try {
            URI(raw.trim())
        } catch (_: Exception) {
            return false
        }
        if (!uri.scheme.equals("https", ignoreCase = true)) return false
        if (uri.userInfo != null) return false
        val host = uri.host?.lowercase(Locale.ROOT) ?: return false
        return host == "github.com" ||
            host.endsWith(".github.com") ||
            host.endsWith(".githubusercontent.com")
    }

    fun parseVersionJson(rawJson: String): OtaVersionInfo {
        val obj = JSONObject(rawJson)
        if (obj.optInt("schemaVersion", 0) != 1) {
            throw IOException("不支持的更新清单版本")
        }
        val vc = obj.optInt("versionCode", 0)
        val vn = obj.optString("versionName", "").trim()
        val sha = obj.optString("gitSha", "").trim()
        val shortSha = obj.optString("shortSha", sha.take(7)).trim()
        val apkSha256 = obj.optString("apkSha256", "").trim().lowercase(Locale.ROOT)
        val downloadUrl = obj.optString("downloadUrl", "").trim()
        val releaseUrl = obj.optString("releaseUrl", "").trim()
        val apkSize = obj.optLong("apkSize", 0L)
        if (vc < 1 || vn.isEmpty()) {
            throw IOException("更新清单缺少版本号")
        }
        if (!SHA256_RE.matches(apkSha256)) {
            throw IOException("更新清单缺少有效 SHA-256 校验值")
        }
        if (!isAllowedDownloadUrl(downloadUrl)) {
            throw IOException("更新下载地址不在 GitHub 白名单内")
        }
        if (apkSize < 0 || apkSize > MAX_APK_BYTES) {
            throw IOException("安装包体积超出允许上限")
        }
        return OtaVersionInfo(
            versionCode = vc,
            versionName = vn,
            gitSha = sha,
            shortSha = shortSha,
            commitTitle = obj.optString("commitTitle", "").trim(),
            builtAt = obj.optString("builtAt", "").trim(),
            apkSize = apkSize,
            apkSha256 = apkSha256,
            downloadUrl = downloadUrl,
            releaseUrl = if (isAllowedDownloadUrl(releaseUrl)) releaseUrl else ""
        )
    }

    fun hasNewerVersion(
        remote: OtaVersionInfo,
        currentVersionCode: Int,
        currentGitSha: String
    ): Boolean {
        if (remote.versionCode > currentVersionCode) return true
        if (remote.versionCode < currentVersionCode) return false
        val localSha = currentGitSha.trim()
        if (localSha.isEmpty() || localSha.equals("local", ignoreCase = true)) return false
        return remote.gitSha.isNotEmpty() && !remote.gitSha.equals(localSha, ignoreCase = true)
    }

    fun checkLatest(): OtaVersionInfo {
        val conn = openAllowedHttps(MANIFEST_URL, MANIFEST_READ_TIMEOUT_MS, "application/json")
        try {
            val status = conn.responseCode
            if (status == 404) {
                throw IOException("远端尚未发布可更新版本")
            }
            if (status !in 200..299) {
                throw IOException("检查更新失败 (HTTP $status)")
            }
            val out = ByteArrayOutputStream()
            val buf = ByteArray(4096)
            var total = 0
            conn.inputStream.use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n <= 0) break
                    total += n
                    if (total > MAX_MANIFEST_BYTES) {
                        throw IOException("更新清单体积超过上限")
                    }
                    out.write(buf, 0, n)
                }
            }
            return parseVersionJson(out.toString(StandardCharsets.UTF_8.name()))
        } finally {
            conn.disconnect()
        }
    }

    fun downloadAndVerifyApk(
        context: Context,
        info: OtaVersionInfo,
        onProgress: (Int) -> Unit = {}
    ): File {
        if (!isAllowedDownloadUrl(info.downloadUrl)) {
            throw IOException("非法下载地址")
        }
        val otaDir = File(context.cacheDir, "ota").apply { mkdirs() }
        val partFile = File(otaDir, "WatchFlash-update.apk.part")
        val targetFile = File(otaDir, "WatchFlash-update.apk")
        partFile.delete()

        val conn = openAllowedHttps(info.downloadUrl, APK_READ_TIMEOUT_MS, "application/vnd.android.package-archive")
        try {
            val status = conn.responseCode
            if (status !in 200..299) {
                throw IOException("下载安装包失败 (HTTP $status)")
            }
            val expectedLen = conn.contentLengthLong.takeIf { it > 0 } ?: info.apkSize
            val digest = MessageDigest.getInstance("SHA-256")
            var downloaded = 0L
            var lastPct = -1
            val buf = ByteArray(16 * 1024)
            conn.inputStream.use { input ->
                FileOutputStream(partFile).use { output ->
                    while (true) {
                        val n = input.read(buf)
                        if (n <= 0) break
                        downloaded += n
                        if (downloaded > MAX_APK_BYTES) {
                            throw IOException("安装包体积超过安全上限")
                        }
                        output.write(buf, 0, n)
                        digest.update(buf, 0, n)
                        if (expectedLen > 0) {
                            val pct = ((downloaded * 100L) / expectedLen).toInt().coerceIn(0, 100)
                            if (pct != lastPct) {
                                lastPct = pct
                                onProgress(pct)
                            }
                        }
                    }
                    output.fd.sync()
                }
            }
            if (downloaded <= 0L) {
                throw IOException("下载的安装包为空")
            }
            val actualSha = digest.digest().joinToString("") { "%02x".format(it) }
            if (!actualSha.equals(info.apkSha256, ignoreCase = true)) {
                throw IOException("安装包 SHA-256 校验失败，已中止安装")
            }
            if (targetFile.exists()) targetFile.delete()
            if (!partFile.renameTo(targetFile)) {
                throw IOException("保存安装包失败")
            }
            onProgress(100)
            return targetFile
        } catch (e: Exception) {
            partFile.delete()
            throw e
        } finally {
            conn.disconnect()
        }
    }

    fun buildInstallIntent(context: Context, apkFile: File): Intent {
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", apkFile)
        return Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
    }

    fun clearCachedApk(context: Context) {
        val otaDir = File(context.cacheDir, "ota")
        if (otaDir.isDirectory) {
            otaDir.listFiles()?.forEach { runCatching { it.delete() } }
        }
    }

    private fun openAllowedHttps(
        initialUrl: String,
        readTimeoutMs: Int,
        accept: String
    ): HttpsURLConnection {
        var current = initialUrl
        for (hop in 0..MAX_REDIRECTS) {
            if (!isAllowedDownloadUrl(current)) {
                throw IOException("拒绝重定向至非 GitHub 地址")
            }
            val conn = (URL(current).openConnection() as HttpsURLConnection).apply {
                requestMethod = "GET"
                instanceFollowRedirects = false
                useCaches = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = readTimeoutMs
                setRequestProperty("Accept", accept)
                setRequestProperty("User-Agent", "WatchFlash-Android")
            }
            val code = conn.responseCode
            if (code in listOf(301, 302, 303, 307, 308)) {
                val loc = conn.getHeaderField("Location")?.trim()
                conn.disconnect()
                if (loc.isNullOrEmpty() || hop == MAX_REDIRECTS) {
                    throw IOException("更新地址重定向异常")
                }
                current = URI(current).resolve(loc).toString()
                continue
            }
            return conn
        }
        throw IOException("更新地址重定向次数过多")
    }
}
