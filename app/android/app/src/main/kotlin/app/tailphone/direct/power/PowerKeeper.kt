package app.tailphone.direct.power

import android.annotation.SuppressLint
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.util.Log

/**
 * 后台存活保障：国产 ROM（MIUI/HyperOS、EMUI、ColorOS、OriginOS、Flyme…）会主动清理后台、
 * 息屏后断开 Wi-Fi、限制网络唤醒。这里把能由应用自己做的部分集中处理：
 *
 *  - Wi-Fi 高性能锁 + 部分唤醒锁：通话/托管期间保持网络与 CPU 可用；
 *  - 电池优化白名单：引导用户把应用加入「不受限制」；
 *  - 厂商自启动/后台管理页：按机型打开对应设置页，让用户手动放行；
 *  - 网络回调：网络切换或恢复时通知 Go 侧重新枚举接口（tsnet netmon.Poll）。
 *
 * 不能自动完成的部分（厂商自启动开关）会明确告诉用户点哪里，不假装已经解决。
 */
object PowerKeeper {
    private const val TAG = "TailPhonePower"
    private var wifiLock: WifiManager.WifiLock? = null
    private var wakeLock: PowerManager.WakeLock? = null

    /** 通话或托管期间调用；重复调用安全。 */
    @SuppressLint("WakelockTimeout")
    fun acquire(context: Context) {
        try {
            val power = context.getSystemService(PowerManager::class.java)
            if (wakeLock == null) {
                wakeLock = power?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "TailPhone:session")
            }
            if (wakeLock?.isHeld == false) wakeLock?.acquire(60 * 60 * 1000L)
        } catch (error: Throwable) {
            Log.w(TAG, "wake lock unavailable: ${error.message}")
        }
        try {
            val wifi = context.applicationContext.getSystemService(WifiManager::class.java)
            if (wifiLock == null) {
                wifiLock = wifi?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "TailPhone:wifi")
            }
            if (wifiLock?.isHeld == false) wifiLock?.acquire()
        } catch (error: Throwable) {
            Log.w(TAG, "wifi lock unavailable: ${error.message}")
        }
    }

    fun release() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Throwable) {
        }
        wifiLock = null
    }

    fun isBatteryUnrestricted(context: Context): Boolean {
        val power = context.getSystemService(PowerManager::class.java) ?: return false
        return power.isIgnoringBatteryOptimizations(context.packageName)
    }

    /** 打开系统「电池优化」页；已白名单时直接返回 true。 */
    fun requestIgnoreBatteryOptimizations(context: Context): Boolean {
        if (isBatteryUnrestricted(context)) return true
        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        return startSafely(context, intent)
    }

    /**
     * 打开厂商自启动/后台管理页。按常见 ROM 依次尝试，全部失败则回退到应用详情页。
     * 返回实际打开的页面标识，便于诊断里显示。
     */
    fun openAutoStartSettings(context: Context): String {
        val candidates = listOf(
            // Xiaomi / Redmi (MIUI, HyperOS)
            "com.miui.securitycenter" to "com.miui.permcenter.autostart.AutoStartManagementActivity",
            // Huawei / Honor
            "com.huawei.systemmanager" to "com.huawei.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            "com.hihonor.systemmanager" to "com.hihonor.systemmanager.startupmgr.ui.StartupNormalAppListActivity",
            // OPPO / OnePlus / realme
            "com.coloros.safecenter" to "com.coloros.safecenter.permission.startup.StartupAppListActivity",
            "com.oplus.safecenter" to "com.oplus.safecenter.startupapp.StartupAppListActivity",
            // vivo / iQOO
            "com.vivo.permissionmanager" to "com.vivo.permissionmanager.activity.BgStartUpManagerActivity",
            "com.iqoo.secure" to "com.iqoo.secure.ui.phoneoptimize.AddWhiteListActivity",
            // Meizu
            "com.meizu.safe" to "com.meizu.safe.permission.SmartBGActivity",
            // Samsung
            "com.samsung.android.lool" to "com.samsung.android.sm.ui.battery.BatteryActivity",
        )
        for ((pkg, cls) in candidates) {
            val intent = Intent().apply {
                component = ComponentName(pkg, cls)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (startSafely(context, intent)) return "$pkg/$cls"
        }
        val detail = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
            data = Uri.parse("package:${context.packageName}")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startSafely(context, detail)
        return "app_details"
    }

    /**
     * 打开能真正解除国产 ROM 墓碑冻结的“后台行为”设置页。
     *
     * ColorOS / Android 17 的“耗电行为控制”默认是“智能优化后台运行”，切后台几秒后
     * OplusHansManager 会冻结整个 uid、强制释放唤醒锁并让 netd 销毁该应用的 socket；
     * 普通电池优化白名单在这一层并不生效。这里直接跳到该应用的耗电管理页，让用户
     * 选择“完全允许后台行为”。找不到厂商页面时退回自启动/应用详情页。
     */
    fun openBackgroundSettings(context: Context): String {
        val candidates = listOf(
            // ColorOS / OxygenOS：按包名显示 TailPhone 的“耗电行为控制”。
            Triple(
                "com.oplus.battery",
                "com.oplus.powermanager.fuelgaue.PowerControlActivity",
                "power_control",
            ),
            Triple(
                "com.coloros.battery",
                "com.oplus.powermanager.fuelgaue.PowerControlActivity",
                "power_control",
            ),
        )
        for ((pkg, cls, opened) in candidates) {
            val intent = Intent().apply {
                component = ComponentName(pkg, cls)
                putExtra("packageName", context.packageName)
                putExtra("pkgName", context.packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            if (startSafely(context, intent)) return opened
        }
        return openAutoStartSettings(context)
    }

    /** 系统版本与 ROM 说明，供诊断页展示（不臆造已生效）。 */
    fun describe(context: Context): Map<String, Any?> = linkedMapOf(
        "manufacturer" to Build.MANUFACTURER,
        "brand" to Build.BRAND,
        "model" to Build.MODEL,
        "android" to Build.VERSION.RELEASE,
        "sdk" to Build.VERSION.SDK_INT,
        "batteryUnrestricted" to isBatteryUnrestricted(context),
        "wakeLockHeld" to (wakeLock?.isHeld == true),
        "wifiLockHeld" to (wifiLock?.isHeld == true),
        "note" to "厂商自启动开关必须由用户在系统设置中手动放行；本应用只能引导到对应页面。",
    )

    private fun startSafely(context: Context, intent: Intent): Boolean = try {
        context.startActivity(intent)
        true
    } catch (error: Throwable) {
        Log.d(TAG, "intent unavailable: ${intent.component?.flattenToShortString() ?: intent.action}")
        false
    }
}
