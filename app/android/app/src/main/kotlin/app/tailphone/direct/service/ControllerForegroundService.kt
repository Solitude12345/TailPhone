package app.tailphone.direct.service

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import app.tailphone.direct.notify.CallNotificationManager
import app.tailphone.direct.notify.IncomingSmsNotificationManager
import app.tailphone.direct.notify.NotificationChannels
import app.tailphone.direct.role.DeviceRoleGuard
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager
import app.tailphone.direct.tailnet.ClientControlPlane
import app.tailphone.direct.tailnet.TailnetController
import org.json.JSONObject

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
                systemTailnet = isSystemTailnetMode(this),
                connected = ClientControlPlane.get().status()["connected"] == true,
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
            if (backgroundMode) startBackgroundPump(applicationContext)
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
        stopBackgroundPump()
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
        val notification = NotificationChannels.buildControllerNotification(
            this,
            TailnetController.get(this).currentState(),
            systemTailnet = isSystemTailnetMode(this),
            connected = ClientControlPlane.get().status()["connected"] == true,
        )
        val nm = getSystemService(android.app.NotificationManager::class.java) ?: return
        // startForeground() 使用无 tag 的记录；后续更新必须沿用同一条通知，否则通知栏会出现两条。
        nm.notify(NotificationChannels.FGS_ID_CONTROLLER, notification)
    }

    /** 同步清理：移除前台通知并停止服务。RoleManager 在主线程调用，可直接执行。 */
    private fun shutdown() {
        running = false
        stopBackgroundPump()
        instance = null
        startedGeneration = -1L
        try {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } catch (_: Throwable) {
        }
        try {
            val nm = getSystemService(android.app.NotificationManager::class.java)
            nm?.cancel(NotificationChannels.FGS_ID_CONTROLLER)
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

        @Volatile
        private var backgroundMode: Boolean = false
        @Volatile
        private var pumpRunning: Boolean = false
        private var pumpThread: Thread? = null

        private const val PREFS = "tailphone_client_mode"
        private const val KEY_SYSTEM_TAILNET_CLIENT = "systemTailnetClient"
        /** 后台心跳间隔：与 dsh-Go 的 WebSocket 心跳一致，既刷新 NAT/tsnet 连接，也不频繁唤醒基带。 */
        private const val BG_PING_INTERVAL_MS = 15_000L
        private const val BG_PING_TIMEOUT_MS = 4_000L
        private const val BG_PING_RETRY_MS = 3_000L
        /** 单次 ping 超时可能只是 Host 正忙于处理短信历史；连续两次才判定连接僵死。 */
        private const val BG_PING_MAX_MISSES = 2
        /** 后台事件泵轮询仅访问本进程的 Go 事件队列，不走网络；1.5 秒足够及时且减少 CPU 唤醒。 */
        private const val BG_POLL_INTERVAL_MS = 1_500L
        private const val BG_RECONNECT_MIN_MS = 3_000L
        private const val BG_RECONNECT_MAX_MS = 30_000L

        fun isSystemTailnetMode(context: Context): Boolean =
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getBoolean(KEY_SYSTEM_TAILNET_CLIENT, false)

        /** 由 Flutter 在切换/初始化“系统 Tailnet 直连”时同步，随后刷新主控常驻通知。 */
        fun setSystemTailnetMode(context: Context, enabled: Boolean) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putBoolean(KEY_SYSTEM_TAILNET_CLIENT, enabled).apply()
            refreshNotification()
        }

        /** Flutter 进入后台时启动原生事件泵；回前台时停止并交还 Dart 消费。 */
        fun setBackgroundMode(context: Context, background: Boolean) {
            backgroundMode = background
            if (background) startBackgroundPump(context.applicationContext) else stopBackgroundPump()
        }

        @Synchronized
        private fun startBackgroundPump(context: Context) {
            if (pumpRunning) return
            pumpRunning = true
            val app = context.applicationContext
            // 后台并不是“没有界面的前台”：没有界面轮询时，只有这里维持连接/接收事件。
            // 屏灭后 CPU 休眠会冻结这个线程，连接也会变成半开死连接；只持最小范围的
            // PARTIAL_WAKE_LOCK 保证心跳和事件泵能继续运行。不持 Wi-Fi 高性能锁、不跑
            // 静音音频/定位，网络流量只有 15 秒一次的轻量 ping。
            acquirePumpWakeLock(app)
            pumpThread = Thread({
                var nextReconnectAt = 0L
                var nextPingAt = 0L
                var reconnectDelayMs = BG_RECONNECT_MIN_MS
                var pingFailures = 0
                while (pumpRunning) {
                    try {
                        val cp = ClientControlPlane.get()
                        val result = cp.drainEventsForBackground(64)
                        val events = result["events"] as? List<*>
                        events?.forEach { raw ->
                            if (raw is String) handleBackgroundEvent(app, raw)
                        }
                        val now = SystemClock.elapsedRealtime()
                        if (!cp.isConnected()) {
                            if (now >= nextReconnectAt) {
                                val reconnected = cp.reconnectSaved()["ok"] == true
                                if (reconnected) {
                                    reconnectDelayMs = BG_RECONNECT_MIN_MS
                                    nextReconnectAt = 0L
                                    nextPingAt = SystemClock.elapsedRealtime() + BG_PING_INTERVAL_MS
                                    pingFailures = 0
                                } else {
                                    // Host 离线时指数退避，避免每 3 秒醒一次基带重连。
                                    nextReconnectAt = SystemClock.elapsedRealtime() + reconnectDelayMs
                                    reconnectDelayMs = (reconnectDelayMs * 2).coerceAtMost(BG_RECONNECT_MAX_MS)
                                }
                            }
                        } else {
                            nextReconnectAt = 0L
                            reconnectDelayMs = BG_RECONNECT_MIN_MS
                            // 前台由 Dart 的延迟计时器每 15 秒 ping 一次；进入后台后它被暂停，
                            // 连接会在一段时间后变成“connected=true 但实际已死”的半开状态，
                            // 不报 closed 事件，pump 永远 poll 不到新通知。这里补上后台心跳：
                            // 超时就强制丢弃旧 handle 重新握手，而不是只检查 connected 标志。
                            if (now >= nextPingAt) {
                                val ping = cp.ping(BG_PING_TIMEOUT_MS)
                                val afterPing = SystemClock.elapsedRealtime()
                                if (ping["ok"] == true) {
                                    pingFailures = 0
                                    nextPingAt = afterPing + BG_PING_INTERVAL_MS
                                } else {
                                    pingFailures++
                                    if (pingFailures < BG_PING_MAX_MISSES) {
                                        // 单次超时可能只是被控端忙（例如正在翻短信历史）或网络瞬时抖动。
                                        // 再给一次机会，不立刻拆掉可能仍然健康的连接。
                                        nextPingAt = afterPing + BG_PING_RETRY_MS
                                        Log.w(TAG, "background heartbeat missed (${pingFailures}/${BG_PING_MAX_MISSES}) code=${ping["code"]}")
                                    } else {
                                        Log.w(TAG, "background heartbeat failed code=${ping["code"]}; forcing reconnect")
                                        val reconnected = cp.reconnectSaved(force = true)["ok"] == true
                                        pingFailures = 0
                                        if (reconnected) {
                                            reconnectDelayMs = BG_RECONNECT_MIN_MS
                                            nextReconnectAt = 0L
                                            nextPingAt = SystemClock.elapsedRealtime() + BG_PING_INTERVAL_MS
                                        } else {
                                            nextReconnectAt = SystemClock.elapsedRealtime() + reconnectDelayMs
                                            reconnectDelayMs = (reconnectDelayMs * 2).coerceAtMost(BG_RECONNECT_MAX_MS)
                                        }
                                    }
                                }
                            }
                        }
                    } catch (error: Throwable) {
                        Log.w(TAG, "background event pump error: ${error.javaClass.simpleName}: ${error.message}")
                        nextReconnectAt = 0L
                    }
                    try {
                        Thread.sleep(BG_POLL_INTERVAL_MS)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }, "tailphone-bg-events").also {
                it.isDaemon = true
                it.start()
            }
        }

        @Synchronized
        private fun stopBackgroundPump() {
            pumpRunning = false
            pumpThread?.interrupt()
            pumpThread = null
            releasePumpWakeLock()
        }

        @Volatile
        private var pumpWakeLock: PowerManager.WakeLock? = null

        private fun acquirePumpWakeLock(context: Context) {
            try {
                if (pumpWakeLock == null) {
                    pumpWakeLock = context.getSystemService(PowerManager::class.java)
                        ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "TailPhone:controller-bg")
                    pumpWakeLock?.setReferenceCounted(false)
                }
                if (pumpWakeLock?.isHeld == false) pumpWakeLock?.acquire()
            } catch (error: Throwable) {
                Log.w(TAG, "background wake lock unavailable: ${error.message}")
            }
        }

        private fun releasePumpWakeLock() {
            try {
                if (pumpWakeLock?.isHeld == true) pumpWakeLock?.release()
            } catch (_: Throwable) {
            }
            pumpWakeLock = null
        }

        private fun handleBackgroundEvent(context: Context, raw: String) {
            val event = runCatching { JSONObject(raw) }.getOrNull() ?: return
            if (event.optString("type") != "control") return
            val data = event.optJSONObject("data") ?: return
            val op = data.optString("op")
            val args = data.optJSONObject("args") ?: JSONObject()
            val hostId = data.optString("hostId").ifEmpty { args.optString("hostId") }
            if (hostId.isBlank()) return
            when (op) {
                "sms_received" -> {
                    val message = args.optJSONObject("message") ?: args
                    val smsId = message.optString("smsId").ifEmpty { args.optString("smsId") }
                    if (smsId.isNotBlank()) {
                        runCatching { IncomingSmsNotificationManager.notifySms(context, hostId, smsId) }
                            .onFailure { Log.w(TAG, "background sms notify failed: ${it.javaClass.simpleName}") }
                    }
                }
                "call_state" -> {
                    val callId = data.optString("callId").ifEmpty { args.optString("callId") }
                    val state = args.optString("state")
                    if (callId.isNotBlank()) {
                        when (state) {
                            "ringing" -> {
                                val number = args.optString("peer").ifEmpty { args.optString("number") }
                                runCatching {
                                    CallNotificationManager.notifyCall(
                                        context,
                                        hostId,
                                        callId,
                                        "ring",
                                        sessionId = null,
                                        number = number,
                                        test = callId.startsWith("test-"),
                                    )
                                }.onFailure { Log.w(TAG, "background call ring failed: ${it.javaClass.simpleName}") }
                            }
                            "ended" -> {
                                runCatching {
                                    CallNotificationManager.notifyCall(
                                        context,
                                        hostId,
                                        callId,
                                        "stop",
                                        missed = !callId.startsWith("test-call-"),
                                        test = callId.startsWith("test-"),
                                    )
                                }.onFailure { Log.w(TAG, "background call stop failed: ${it.javaClass.simpleName}") }
                            }
                        }
                    }
                }
            }
        }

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
