package app.tailphone.direct.service

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log
import app.tailphone.direct.notify.NotificationChannels
import app.tailphone.direct.role.DeviceRoleGuard
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager
import app.tailphone.direct.tailnet.TailnetController

/**
 * 主控角色 (role=client) 的前台保活服务。
 *
 * - 仅由普通进程启动；onStartCommand 再次验证 role==CLIENT && generation 匹配 && switchState==IDLE；
 * - 使用 connectedDevice 前台服务类型（已声明 FOREGROUND_SERVICE_CONNECTED_DEVICE + CHANGE_NETWORK_STATE），
 *   持续通知说明 Tailnet 连接状态，不申请电话权限、不触碰麦克风、不启动 HostService；
 * - START_NOT_STICKY：进程被杀或重启后不会由系统自动拉起，只能由前台的 setRole/UI 重新启动。
 */
class ControllerForegroundService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var startedGeneration: Long = -1L

    override fun onCreate() {
        super.onCreate()
        instance = this
        NotificationChannels.ensure(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        val generation = intent?.getLongExtra(EXTRA_GENERATION, -1L) ?: -1L
        // 只要是被 startForegroundService 拉起的，就必须在 5 秒内调用 startForeground()，否则
        // Android 12+ 会抛 ForegroundServiceDidNotStartInTimeException 直接打崩进程。
        // 之前 STOP / 角色代次不匹配两条分支在 startForeground 之前就 return 会让主控端在
        // Android 12+ 上一启动就崩。这里先无条件满足契约（失败也不致命），再做校验。
        runCatching {
            val notification = NotificationChannels.buildControllerNotification(
                this,
                TailnetController.get(this).currentState(),
            )
            startForeground(
                NotificationChannels.FGS_ID_CONTROLLER,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
            )
        }
        if (action == ACTION_STOP) {
            shutdown()
            return START_NOT_STICKY
        }
        if (!DeviceRoleGuard.accepts(Role.CLIENT, generation, this)) {
            Log.w(TAG, "ControllerForegroundService rejected: role/generation mismatch")
            shutdown()
            return START_NOT_STICKY
        }
        startedGeneration = generation
        return try {
            running = true
            START_NOT_STICKY
        } catch (error: Throwable) {
            Log.e(TAG, "Controller foreground start failed", error)
            RoleManager.get(applicationContext).onServiceStartFailed("controller", generation, error.message ?: error.javaClass.simpleName)
            stopSelf()
            START_NOT_STICKY
        }
    }

    override fun onDestroy() {
        running = false
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun updateNotification() {
        if (!running) return
        val generation = startedGeneration
        if (!DeviceRoleGuard.accepts(Role.CLIENT, generation, this)) {
            shutdown()
            return
        }
        val notification = NotificationChannels.buildControllerNotification(this, TailnetController.get(this).currentState())
        val nm = getSystemService(android.app.NotificationManager::class.java) ?: return
        nm.notify(NotificationChannels.FGS_TAG_CONTROLLER, NotificationChannels.FGS_ID_CONTROLLER, notification)
    }

    /** 同步清理：移除前台通知并停止服务。RoleManager 在主线程调用，可直接执行。 */
    private fun shutdown() {
        running = false
        instance = null
        startedGeneration = -1L
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            val nm = getSystemService(android.app.NotificationManager::class.java)
            nm?.cancel(NotificationChannels.FGS_TAG_CONTROLLER, NotificationChannels.FGS_ID_CONTROLLER)
        } catch (_: Throwable) {
        }
        stopSelf()
    }

    companion object {
        private const val TAG = "TailPhoneController"
        const val ACTION_START = "app.tailphone.direct.action.START_CONTROLLER"
        const val ACTION_STOP = "app.tailphone.direct.action.STOP_CONTROLLER"
        const val EXTRA_GENERATION = "generation"

        @Volatile
        var running: Boolean = false
            private set

        @Volatile
        private var instance: ControllerForegroundService? = null

        @JvmStatic
        fun refreshNotification() {
            val current = instance ?: return
            if (Looper.myLooper() == Looper.getMainLooper()) current.updateNotification()
            else current.main.post { current.updateNotification() }
        }

        /** 在主线程同步停止当前实例并移除通知；可在 RoleManager 内直接调用。 */
        @JvmStatic
        fun stopNow(context: Context) {
            val current = instance
            if (current != null) {
                if (Looper.myLooper() == Looper.getMainLooper()) current.shutdown() else current.main.post { current.shutdown() }
            }
            try {
                context.stopService(Intent(context, ControllerForegroundService::class.java))
            } catch (_: Throwable) {
            }
            running = false
        }
    }
}
