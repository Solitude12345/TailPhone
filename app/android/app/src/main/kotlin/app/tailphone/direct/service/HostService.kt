package app.tailphone.direct.service

import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import app.tailphone.direct.host.BridgeProvider
import app.tailphone.direct.host.HostControlPlane
import app.tailphone.direct.host.TelephonyBridgeController
import app.tailphone.direct.notify.NotificationChannels
import app.tailphone.direct.role.DeviceRoleGuard
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager

/**
 * 被控角色 (role=host) 的前台托管协调服务，运行在普通进程 app.tailphone.direct。
 *
 * 职责边界：
 *  - 仅在 role==HOST && switchState==IDLE && 激活成功 && 用户显式 setHosting(true) 后被 RoleManager 启动；
 *  - 保持 specialUse 前台通知与 PARTIAL_WAKE_LOCK，协调普通进程与 :privileged 的 TelephonyBridgeController；
 *  - 不初始化 Flutter、不初始化 Go/Tailnet 节点、不运行 WSS 客户端/WebRTC；网络与媒体路径
 *    由 DirectHostController + 媒体适配层负责，本服务不引入第二套 WebRTC/AAR；
 *  - 不直接执行任何电话/短信副作用：所有副作用只能经 TelephonyBridgeController.request 白名单进入特权桥。
 *  - START_NOT_STICKY：进程被杀后不会自动恢复托管。
 */
class HostService : Service() {
    private val main = Handler(Looper.getMainLooper())
    private var controller: TelephonyBridgeController? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var startedGeneration: Long = -1L
    private var foregroundStarted: Boolean = false

    override fun onCreate() {
        super.onCreate()
        instance = this
        NotificationChannels.ensure(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val action = intent?.action
        val generation = intent?.getLongExtra(EXTRA_GENERATION, -1L) ?: -1L
        if (action == ACTION_STOP) {
            shutdown("托管已暂停", destroyRemote = false)
            return START_NOT_STICKY
        }
        if (action == ACTION_REMOTE_STOP) {
            // 通知栏「停止远程控制」：通知 Go 结束 :8444 会话并释放特权侧截屏/注入资源。
            HostControlPlane.get(applicationContext).stopRemoteControl()
            updateRemoteControl(active = false, clientName = null)
            return START_NOT_STICKY
        }
        val roles = RoleManager.get(applicationContext)
        if (!DeviceRoleGuard.accepts(Role.HOST, generation, this) || !roles.isHostingRequested()) {
            Log.w(TAG, "HostService rejected: role/generation/hosting mismatch")
            shutdown("托管请求已失效", destroyRemote = false)
            return START_NOT_STICKY
        }
        startedGeneration = generation
        return try {
            val notification = NotificationChannels.buildHostNotification(
                this, bridgeState(), roles.activationState(), remoteControlText(),
            )
            if (android.os.Build.VERSION.SDK_INT >= 34) {
                startForeground(
                    NotificationChannels.FGS_ID_HOST,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
                )
            } else {
                // Android 12–13 不认识 specialUse 位；使用 Manifest 声明的类型启动，避免旧框架拒绝未知 bit。
                startForeground(NotificationChannels.FGS_ID_HOST, notification)
            }
            foregroundStarted = true
            running = true
            acquireWakeLock()
            updateNotification()
            bindBridge()
            START_NOT_STICKY
        } catch (error: Throwable) {
            Log.e(TAG, "Host foreground start failed", error)
            RoleManager.get(applicationContext).onServiceStartFailed("host", generation, error.message ?: error.javaClass.simpleName)
            shutdown("前台托管启动失败", destroyRemote = false)
            START_NOT_STICKY
        }
    }

    override fun onDestroy() {
        if (running) {
            running = false
            startedGeneration = -1L
            controller?.stopFallback()
            controller?.detach(destroyRemote = false)
            controller = null
            releaseWakeLock()
        }
        if (instance === this) instance = null
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun bindBridge() {
        if (!running) return
        val generation = startedGeneration
        if (!DeviceRoleGuard.accepts(Role.HOST, generation, this)) {
            shutdown("角色或代次已变化", destroyRemote = false)
            return
        }
        val adapter = controller ?: TelephonyBridgeController(applicationContext, main).also { controller = it }
        // 公开 API 通道与特权通道并行准备：普通用户（无 ADB/root/Shizuku）也能托管短信与通话控制。
        adapter.startFallback()
        if (adapter.state == TelephonyBridgeController.State.READY || adapter.state == TelephonyBridgeController.State.INITIALIZING) return
        val candidate = BridgeProvider.currentBridge()
        if (candidate == null || !candidate.isBinderAlive) {
            bridgeStateValue = if (adapter.capabilities.isEmpty()) {
                "等待电话权限（请先在设置里授予短信/电话权限）"
            } else {
                "公开 API 模式运行中（通话语音与切卡需要特权激活）"
            }
            updateNotification()
            return
        }
        adapter.bind(candidate, generation)
    }

    private fun acquireWakeLock() {
        try {
            if (wakeLock == null) {
                wakeLock = getSystemService(PowerManager::class.java)?.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK, "tailphone:host",
                )
            }
            if (wakeLock?.isHeld == false) wakeLock?.acquire()
        } catch (error: Throwable) {
            Log.w(TAG, "WakeLock unavailable: ${error.message}")
        }
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) wakeLock?.release()
        } catch (_: Throwable) {
        }
        wakeLock = null
    }

    private fun updateNotification() {
        if (!running || !foregroundStarted) return
        val notification = NotificationChannels.buildHostNotification(
            this, bridgeStateValue, RoleManager.get(applicationContext).activationState(), remoteControlText(),
        )
        try {
            getSystemService(NotificationManager::class.java)?.notify(
                NotificationChannels.FGS_TAG_HOST, NotificationChannels.FGS_ID_HOST, notification,
            )
        } catch (_: Throwable) {
        }
    }

    /**
     * @param destroyRemote true 时同时经 Binder 调用 IHostBridge.destroy() 终止特权进程（角色退出/停用托管）；
     *                      false 用于暂停托管/恢复/桥已断开，仅解绑本地引用，不触碰特权进程。
     */
    private fun shutdown(reason: String, destroyRemote: Boolean) {
        val wasActive = running || instance === this || foregroundStarted
        running = false
        startedGeneration = -1L
        val adapter = controller
        controller = null
        if (adapter != null) {
            adapter.stopFallback()
            adapter.detach(destroyRemote)
        }
        releaseWakeLock()
        if (foregroundStarted) {
            try {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } catch (_: Throwable) {
            }
        }
        foregroundStarted = false
        try {
            getSystemService(NotificationManager::class.java)?.cancel(NotificationChannels.FGS_TAG_HOST, NotificationChannels.FGS_ID_HOST)
        } catch (_: Throwable) {
        }
        bridgeStateValue = reason
        mediaStateValue = "inactive"
        callStateValue = "unknown"
        remoteControlValue = null
        if (instance === this) instance = null
        if (wasActive) stopSelf()
    }

    /** 非空表示当前有主控在远程控制本机；空串表示已连接但拿不到主控名称。 */
    private fun remoteControlText(): String? {
        val value = remoteControlValue ?: return null
        return value.ifBlank { "已连接" }
    }

    companion object {
        private const val TAG = "TailPhoneHost"
        const val ACTION_START = "app.tailphone.direct.action.START_HOST"
        const val ACTION_STOP = "app.tailphone.direct.action.STOP_HOST"
        const val ACTION_REMOTE_STOP = "app.tailphone.direct.action.STOP_REMOTE_CONTROL"
        const val EXTRA_GENERATION = "generation"

        @Volatile
        var running: Boolean = false
            private set

        @Volatile
        private var instance: HostService? = null

        @Volatile
        private var bridgeStateValue: String = "特权桥未连接（需要 ADB 激活）"

        @Volatile
        private var mediaStateValue: String = "inactive"

        @Volatile
        private var callStateValue: String = "unknown"

        /** null=没有远程控制；""=有会话但主控名未知；其它=主控名称。 */
        @Volatile
        private var remoteControlValue: String? = null

        @JvmStatic
        fun bridgeState(): String = bridgeStateValue

        /** 控制面需要复用托管服务持有的电话桥实例（唯一绑定、唯一代次）。 */
        @JvmStatic
        fun telephony(): TelephonyBridgeController? = instance?.controller

        @JvmStatic
        fun connectionState(): String = "idle"

        @JvmStatic
        fun mediaState(): String = mediaStateValue

        @JvmStatic
        fun isRunningNow(): Boolean = running

        @JvmStatic
        fun currentControllerState(): TelephonyBridgeController.State? = instance?.controller?.state

        @JvmStatic
        fun updateBridgeState(message: String) {
            bridgeStateValue = message
            refreshNotification()
        }

        @JvmStatic
        fun updateMediaState(state: String) {
            mediaStateValue = state
            refreshNotification()
        }

        @JvmStatic
        fun updateCallState(state: String) {
            callStateValue = state
            refreshNotification()
        }

        /**
         * 远程控制会话状态 → 常驻通知文案。由 [app.tailphone.direct.host.HostScreenPump] 调用；
         * 只影响通知展示，不做任何权限/网络决策。
         */
        @JvmStatic
        fun updateRemoteControl(active: Boolean, clientName: String?) {
            remoteControlValue = if (active) (clientName?.trim().orEmpty()) else null
            refreshNotification()
        }

        @JvmStatic
        fun refreshNotification() {
            val current = instance ?: return
            if (Looper.myLooper() == Looper.getMainLooper()) current.updateNotification()
            else current.main.post { current.updateNotification() }
        }

        /** 由 BridgeProvider.attach（Binder 线程）或 HostService 自身调用：有新的特权桥可用时尝试绑定。 */
        @JvmStatic
        fun onBridgeAvailable() {
            val current = instance ?: return
            current.main.post { if (instance === current && running) current.bindBridge() }
        }

        /** 由 BridgeProvider.deactivate（普通进程内）调用：仅当 HostService 仍在运行时才通知 RoleManager 停用托管。 */
        @JvmStatic
        fun onBridgeLost(reason: String) {
            bridgeStateValue = reason
            val current = instance ?: return
            val task = Runnable {
                if (instance === current && running) {
                    RoleManager.get(current.applicationContext).onBridgeLost(reason)
                }
            }
            if (Looper.myLooper() == Looper.getMainLooper()) task.run() else current.main.post(task)
        }

        /** RoleManager 在主线程同步停止托管服务；destroyRemote 区分“暂停托管”和“退出/停用被控”。 */
        @JvmStatic
        fun stopNow(context: Context, reason: String, destroyRemote: Boolean) {
            val current = instance
            if (current != null) {
                val task = Runnable { current.shutdown(reason, destroyRemote) }
                if (Looper.myLooper() == Looper.getMainLooper()) task.run() else current.main.post(task)
            }
            try {
                context.stopService(Intent(context, HostService::class.java))
            } catch (_: Throwable) {
            }
            running = false
        }

    }
}
