package app.tailphone.direct.privilege

import android.content.Context
import android.content.pm.PackageManager
import android.util.Log
import rikka.shizuku.Shizuku

/**
 * Shizuku 可用性探测与授权申请封装（`dev.rikka.shizuku:api` 13.1.5）。
 *
 * 职责边界（重要）：
 *  - 本对象只负责「Shizuku 服务是否在运行」「本应用是否已获授权」以及发起授权申请；
 *  - 它**不**提供 `adoptShellPermissionIdentity`（那是 UiAutomation 的能力），
 *    也**不**改变本进程 uid / 不给本进程授予任何权限；
 *
 * 线程：Shizuku 的监听器默认在主线程回调；本对象的查询方法可在任意线程调用。
 */
object ShizukuPrivilege {
    private const val TAG = "TailPhoneShizuku"

    /** 授权请求码；仅需在本应用内唯一。 */
    const val DEFAULT_REQUEST_CODE = 0x5450

    /**
     * Shizuku 服务是否在运行（binder 是否已送达本进程）。
     *
     * @param context 目前不参与判定；保留参数是为了后续支持多进程
     *        （`ShizukuProvider.enableMultiProcessSupport()`）时接口不破坏兼容。
     */
    fun isAvailable(context: Context): Boolean = try {
        Shizuku.pingBinder()
    } catch (error: Throwable) {
        Log.w(TAG, "pingBinder failed: ${error.javaClass.simpleName}")
        false
    }

    /** 本应用是否已被用户授予 Shizuku 权限。 */
    fun hasPermission(): Boolean {
        if (!isAvailableReady()) return false
        return try {
            Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        } catch (error: Throwable) {
            Log.w(TAG, "checkSelfPermission failed: ${error.javaClass.simpleName}")
            false
        }
    }

    /**
     * 申请 Shizuku 授权。授权结果通过 [listener] 异步回调（主线程）。
     *
     * 调用方必须在合适的生命周期点调用 [removePermissionListener] 注销，避免泄漏；
     * 典型的 Activity/Service 用法是在 onCreate 注册、onDestroy 注销。
     *
     * @return true 表示请求已发出；false 表示 Shizuku 服务不可用（未安装/未启动）。
     */
    fun requestPermission(
        listener: Shizuku.OnRequestPermissionResultListener,
        requestCode: Int = DEFAULT_REQUEST_CODE,
    ): Boolean {
        if (!isAvailableReady()) return false
        Shizuku.addRequestPermissionResultListener(listener)
        return try {
            Shizuku.requestPermission(requestCode)
            true
        } catch (error: Throwable) {
            Shizuku.removeRequestPermissionResultListener(listener)
            Log.w(TAG, "requestPermission failed: ${error.javaClass.simpleName}")
            false
        }
    }

    /** 注销授权结果监听器。 */
    fun removePermissionListener(listener: Shizuku.OnRequestPermissionResultListener) {
        try {
            Shizuku.removeRequestPermissionResultListener(listener)
        } catch (error: Throwable) {
            // 服务端已死时注销失败无副作用，忽略。
        }
    }

    private fun isAvailableReady(): Boolean = try {
        Shizuku.pingBinder()
    } catch (error: Throwable) {
        false
    }
}
