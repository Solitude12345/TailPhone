package app.tailphone.direct.update

import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File

/**
 * 应用内更新（自 GitHub Releases 下载 APK）的原生支持。
 *
 * 安全约束：
 * - 只安装位于应用私有缓存目录 `cacheDir/updates` 下的 `.apk`；路径来自 Dart 的
 *   下载结果，但是这里仍然以规范路径复核，防止任意文件被当作安装包递出去。
 * - 通过 FileProvider 授予系统安装器临时读权限（`${'$'}{applicationId}.fileprovider`），
 *   不暴露 file:// URI，也不申请任何存储权限。
 * - Android 8+ 需要用户在系统设置中允许本应用「安装未知应用」；未允许时返回
 *   `install_permission_required`，由 Dart 引导用户去设置页后再重试。
 */
object AppUpdateManager {
    private const val UPDATE_DIR = "updates"

    private fun updateDir(context: Context): File {
        val dir = File(context.cacheDir, UPDATE_DIR)
        if (!dir.exists()) dir.mkdirs()
        return dir
    }

    /** 供设置页/关于页展示的构建信息。字段名与 Dart `AppBuildInfo.fromMap` 对齐。 */
    fun appInfo(context: Context): Map<String, Any?> {
        val pm = context.packageManager
        val packageName = context.packageName
        val info = pm.getPackageInfo(packageName, 0)
        @Suppress("DEPRECATION")
        val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }
        val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
        return linkedMapOf(
            "ok" to true,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to versionCode,
            "packageName" to packageName,
            "isDebuggable" to debuggable,
            "abis" to Build.SUPPORTED_ABIS.toList(),
            "sdkInt" to Build.VERSION.SDK_INT,
            "deviceModel" to (Build.MODEL ?: ""),
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "updateCacheDir" to updateDir(context).absolutePath,
        )
    }

    /** 调起系统安装器。返回 {ok} 或 {ok:false, code}。 */
    fun install(context: Context, rawPath: String): Map<String, Any?> {
        val file = File(rawPath)
        if (!file.isFile || file.length() <= 0L) {
            return linkedMapOf(
                "ok" to false,
                "code" to "update_not_found",
                "message" to "安装包不存在或为空，请重新下载。",
            )
        }
        val dir = try {
            updateDir(context).canonicalFile
        } catch (error: Throwable) {
            return linkedMapOf("ok" to false, "code" to "invalid_arguments", "message" to "更新目录不可用")
        }
        val canonical = try {
            file.canonicalFile
        } catch (error: Throwable) {
            return linkedMapOf("ok" to false, "code" to "invalid_arguments", "message" to "安装包路径不可用")
        }
        if (canonical.parentFile != dir || !canonical.name.endsWith(".apk")) {
            return linkedMapOf(
                "ok" to false,
                "code" to "invalid_arguments",
                "message" to "只允许安装本应用更新缓存目录中的 APK",
            )
        }
        // 在交给系统安装器之前先确认这个 APK 确实是本应用的新版本：
        // Android 会在安装阶段校验签名是否一致，这里补上包名与版本号的前置检查，
        // 避免把无关的 APK（或降级包）直接递给系统安装器。
        val archive = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.packageManager.getPackageArchiveInfo(
                    canonical.path,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getPackageArchiveInfo(canonical.path, 0)
            }
        } catch (error: Throwable) {
            null
        }
        if (archive == null || archive.packageName != context.packageName) {
            return linkedMapOf(
                "ok" to false,
                "code" to "invalid_package",
                "message" to "更新包不是有效的 TailPhone 安装包",
            )
        }
        val installedVersion = try {
            context.packageManager.getPackageInfo(context.packageName, 0).longVersionCode
        } catch (error: Throwable) {
            -1L
        }
        if (installedVersion >= 0 && archive.longVersionCode <= installedVersion) {
            return linkedMapOf(
                "ok" to false,
                "code" to "same_or_older",
                "message" to "更新包版本不高于当前已安装版本",
            )
        }
        if (!context.packageManager.canRequestPackageInstalls()) {
            return linkedMapOf(
                "ok" to false,
                "code" to "install_permission_required",
                "message" to "需要允许 TailPhone 安装未知应用",
            )
        }
        return try {
            val uri = FileProvider.getUriForFile(context, "${context.packageName}.fileprovider", canonical)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                // 部分 ROM 只认 ClipData 上的 URI 授权；补上更稳。
                clipData = ClipData.newRawUri("TailPhone update", uri)
            }
            context.startActivity(intent)
            linkedMapOf("ok" to true, "started" to true)
        } catch (error: Throwable) {
            linkedMapOf(
                "ok" to false,
                "code" to "install_failed",
                "message" to "无法启动系统安装器：${error.javaClass.simpleName}",
            )
        }
    }

    /** 打开本应用的「安装未知应用」授权页。 */
    fun openInstallPermissionSettings(context: Context): Map<String, Any?> {
        return try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${context.packageName}"),
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            linkedMapOf("ok" to true, "opened" to true)
        } catch (error: Throwable) {
            linkedMapOf(
                "ok" to false,
                "code" to "settings_unavailable",
                "message" to "无法打开系统设置：${error.javaClass.simpleName}",
            )
        }
    }

    /** 用系统浏览器打开外部 https 链接（关于页的项目主页等）。 */
    fun openExternalUrl(context: Context, rawUrl: String): Map<String, Any?> {
        val url = rawUrl.trim()
        val uri = try {
            Uri.parse(url)
        } catch (error: Throwable) {
            return linkedMapOf("ok" to false, "code" to "invalid_arguments", "message" to "无效的链接")
        }
        if (uri.scheme != "https" || uri.host.isNullOrEmpty()) {
            return linkedMapOf("ok" to false, "code" to "invalid_arguments", "message" to "只允许打开 https 链接")
        }
        return try {
            val intent = Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            context.startActivity(intent)
            linkedMapOf("ok" to true, "opened" to url)
        } catch (error: Throwable) {
            linkedMapOf(
                "ok" to false,
                "code" to "browser_unavailable",
                "message" to "无法打开浏览器：${error.javaClass.simpleName}",
            )
        }
    }
}
