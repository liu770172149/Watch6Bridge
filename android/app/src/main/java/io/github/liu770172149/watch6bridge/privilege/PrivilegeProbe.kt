package io.github.liu770172149.watch6bridge.privilege

import android.content.Context
import android.content.pm.PackageManager
import rikka.shizuku.Shizuku

enum class AccessHint(val label: String) {
    UNKNOWN("未确定"), BLOCKED("声明或权限不满足"), POSSIBLE("声明权限满足，实际读取未验证")
}

object ReadPolicy {
    fun assess(enabled: Boolean, exported: Boolean, granted: Boolean?, pathRules: Boolean): AccessHint =
        when {
            !enabled || !exported || granted == false -> AccessHint.BLOCKED
            granted == null || pathRules -> AccessHint.UNKNOWN
            else -> AccessHint.POSSIBLE
        }
}

data class PrivilegeReport(
    val shizukuInstalled: Boolean = false,
    val dhizukuInstalled: Boolean = false,
    val running: Boolean = false,
    val uid: Int? = null,
    val authorized: Boolean = false,
    val status: String = "未检查",
    val umsInstalled: Boolean = false,
    val providerFound: Boolean = false,
    val exported: Boolean = false,
    val enabled: Boolean = false,
    val readPermission: String = "未知",
    val pathRules: Boolean = false,
    val appRead: AccessHint = AccessHint.UNKNOWN,
    val shellRead: AccessHint = AccessHint.UNKNOWN,
    val shellDump: Boolean? = null
)

/** Metadata and permission checks only; never read private provider rows or invoke hidden APIs. */
object PrivilegeProbe {
    private const val UMS = "com.oplus.pantanal.ums"
    private const val AUTHORITY = "com.oplus.pantanal.ums.decision"
    private const val SHELL = 2000
    const val REQUEST = 1202

    private fun installed(pm: PackageManager, name: String): Boolean = try {
        pm.getApplicationInfo(name, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    } catch (_: RuntimeException) {
        false
    }

    fun inspect(context: Context): PrivilegeReport {
        val pm = context.packageManager
        val running = runCatching { Shizuku.pingBinder() }.getOrDefault(false)
        val uid = if (running) runCatching { Shizuku.getUid() }.getOrNull() else null
        val granted = running && uid == SHELL &&
            runCatching { !Shizuku.isPreV11() && Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED }.getOrDefault(false)
        val provider = runCatching { pm.resolveContentProvider(AUTHORITY, 0) }.getOrNull()
            ?.takeIf { it.packageName == UMS }
        val permission = provider?.readPermission
        val pathRules = !provider?.pathPermissions.isNullOrEmpty()
        val enabled = provider?.let { it.enabled && it.applicationInfo.enabled } ?: false
        val appGrant = provider?.let {
            permission == null || context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
        }
        val shellGrant = if (granted && provider != null) {
            if (permission == null) true else runCatching {
                Shizuku.checkRemotePermission(permission) == PackageManager.PERMISSION_GRANTED
            }.getOrNull()
        } else null
        return PrivilegeReport(
            shizukuInstalled = installed(pm, "moe.shizuku.privileged.api"),
            dhizukuInstalled = installed(pm, "com.rosan.dhizuku"),
            running = running, uid = uid, authorized = granted,
            status = when {
                !running -> "服务未连接"
                uid != SHELL -> "非 ADB shell 模式，不启用增强权限"
                granted -> "已授权 ADB shell"
                else -> "等待用户授权"
            },
            umsInstalled = installed(pm, UMS), providerFound = provider != null,
            exported = provider?.exported == true, enabled = enabled,
            readPermission = if (provider == null) "未知" else permission ?: "未声明全局读取权限",
            pathRules = pathRules,
            appRead = provider?.let { ReadPolicy.assess(enabled, it.exported, appGrant, pathRules) } ?: AccessHint.UNKNOWN,
            shellRead = provider?.let { ReadPolicy.assess(enabled, it.exported, shellGrant, pathRules) } ?: AccessHint.UNKNOWN,
            shellDump = if (granted) runCatching {
                Shizuku.checkRemotePermission("android.permission.DUMP") == PackageManager.PERMISSION_GRANTED
            }.getOrNull() else null
        )
    }

    fun request(): Boolean = runCatching {
        if (!Shizuku.pingBinder() || Shizuku.getUid() != SHELL || Shizuku.isPreV11()) false
        else if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) true
        else if (Shizuku.shouldShowRequestPermissionRationale()) false
        else { Shizuku.requestPermission(REQUEST); true }
    }.getOrDefault(false)
}
