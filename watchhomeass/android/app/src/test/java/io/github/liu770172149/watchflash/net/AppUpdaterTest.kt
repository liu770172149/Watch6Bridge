package io.github.liu770172149.watchflash.net

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class AppUpdaterTest {
    @Test
    fun enforcesGithubHttpsHostAllowlist() {
        assertTrue(AppUpdater.isAllowedDownloadUrl("https://github.com/liu770172149/Watch6Bridge/releases/download/watchflash-latest/WatchFlash-debug.apk"))
        assertTrue(AppUpdater.isAllowedDownloadUrl("https://objects.githubusercontent.com/github-production-release-asset-123/file.apk"))
        assertTrue(AppUpdater.isAllowedDownloadUrl("https://release-assets.githubusercontent.com/abc"))
        assertFalse(AppUpdater.isAllowedDownloadUrl("http://github.com/a/b"))
        assertFalse(AppUpdater.isAllowedDownloadUrl("https://evil-github.com/a/b"))
        assertFalse(AppUpdater.isAllowedDownloadUrl("https://github.com.evil.com/a/b"))
        assertFalse(AppUpdater.isAllowedDownloadUrl("https://user:pass@github.com/a/b"))
    }

    @Test
    fun parsesValidManifestAndRejectsTamperedFields() {
        val validSha = "a".repeat(64)
        val json = """
            {
              "schemaVersion": 1,
              "versionCode": 6,
              "versionName": "0.1.5-dev",
              "gitSha": "1234567890abcdef1234567890abcdef12345678",
              "shortSha": "1234567",
              "commitTitle": "添加手机端 OTA 更新",
              "builtAt": "2026-12-30T12:00:00Z",
              "apkSize": 9650000,
              "apkSha256": "$validSha",
              "downloadUrl": "https://github.com/liu770172149/Watch6Bridge/releases/download/watchflash-latest/WatchFlash-debug.apk",
              "releaseUrl": "https://github.com/liu770172149/Watch6Bridge/releases/tag/watchflash-latest"
            }
        """.trimIndent()
        val info = AppUpdater.parseVersionJson(json)
        assertEquals(6, info.versionCode)
        assertEquals("0.1.5-dev", info.versionName)
        assertEquals(validSha, info.apkSha256)

        try {
            AppUpdater.parseVersionJson(json.replace(validSha, "not-a-sha256"))
            fail("expected invalid sha256 to throw")
        } catch (_: Exception) {
        }

        try {
            AppUpdater.parseVersionJson(json.replace("https://github.com", "https://evil.example.com"))
            fail("expected non-github host to throw")
        } catch (_: Exception) {
        }
    }

    @Test
    fun comparesVersionsWithoutOfferingDowngrade() {
        val remote = OtaVersionInfo(
            versionCode = 6,
            versionName = "0.1.5-dev",
            gitSha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            shortSha = "aaaaaaa",
            commitTitle = "test",
            builtAt = "2026-12-30T12:00:00Z",
            apkSize = 1000L,
            apkSha256 = "b".repeat(64),
            downloadUrl = "https://github.com/liu770172149/Watch6Bridge/releases/download/watchflash-latest/WatchFlash-debug.apk",
            releaseUrl = ""
        )
        assertTrue(AppUpdater.hasNewerVersion(remote, 5, "1111111111111111111111111111111111111111"))
        assertTrue(AppUpdater.hasNewerVersion(remote, 6, "1111111111111111111111111111111111111111"))
        assertFalse(AppUpdater.hasNewerVersion(remote, 6, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        assertFalse(AppUpdater.hasNewerVersion(remote, 6, "local"))
        assertFalse(AppUpdater.hasNewerVersion(remote, 7, "1111111111111111111111111111111111111111"))
    }
}
