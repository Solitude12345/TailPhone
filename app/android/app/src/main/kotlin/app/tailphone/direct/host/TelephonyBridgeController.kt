package app.tailphone.direct.host

import android.content.Context
import android.os.Handler
import android.os.IBinder
import android.os.RemoteException
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.role.DeviceRoleGuard
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager
import app.tailphone.direct.service.HostService
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * 普通进程内的电话桥适配器：通过 AIDL IHostBridge 受控调用 :privileged 中的 TelephonyCore。
 *
 * 安全边界：
 *  - 每次 bind / initialize / request 前都重新校验 role==HOST、switchState==IDLE 与当前 generation；
 *  - 只接受固定操作白名单（status/history/send/dial/answer/hangup/switch_profile/media_prepare/media_start/media_stop），
 *    由本适配器生成 v1 请求信封，绝不把上层网络 JSON 原样透传给特权进程；
 *  - 只记录 AttemptJournal 去重标记与最小事件摘要，不落盘 PCM，不记录完整号码/短信正文；
 *  - pcm 回调只交给控制面语音桥；没有订阅者时直接丢弃，不落盘。
 */
class TelephonyBridgeController(private val context: Context, private val main: Handler) {
    enum class State { DETACHED, INITIALIZING, READY, FAILED }

    /**
     * 公开 API 后端：特权桥不可用时接管短信、拨号、接听/挂断等普通能力。
     *
     * 这样普通用户（没有 ADB、没有 root、没有 Shizuku）装上点几次「允许」就能用主要功能，
     * 而且重启后依然有效；代价是拿不到通话语音与切卡（那两项仍是特权专属）。
     */
    private val publicApi: TelephonyBackend = PublicApiTelephonyBackend(context)

    /** 公开 API 后端的事件出口：复用特权桥同一套事件路由与幂等标记。 */
    private val fallbackListener = object : TelephonyBackendListener {
        override fun onEvent(value: String) = handleEvent(value)

        override fun markAttempt(id: String): Boolean {
            if (!ATTEMPT_ID_PATTERN.matches(id)) throw IllegalArgumentException("Invalid operation id")
            return HostStore.get(context).markAttemptOnce(id)
        }

        override fun onPcm(frame: ByteArray) {
            // 公开 API 后端不会产生 PCM；若产生也只交给控制面语音桥，不落盘。
            runCatching { pcmListener?.invoke(frame) }
        }
    }

    @Volatile
    var state: State = State.DETACHED
        private set

    /** 当前生效的后端标识：`privileged-shell` / `public-api` / `none`。 */
    val mode: String
        get() = if (state == State.READY && bridge != null) "privileged-shell" else publicApi.id

    /** 当前实际可用的能力集合。 */
    val capabilities: Set<String>
        get() = if (state == State.READY && bridge != null) {
            TelephonyOps.ALL
        } else {
            publicApi.capabilities
        }

    @Volatile
    var lastError: String? = null
        private set

    @Volatile
    private var hostEventListener: ((String) -> Unit)? = null

    @Volatile
    private var pcmListener: ((ByteArray) -> Unit)? = null

    @Volatile
    private var generation: Long = -1L
    private var binder: IBinder? = null
    private var bridge: IHostBridge? = null
    private val worker = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "tailphone-telephony-bridge").apply { isDaemon = true }
    }
    private val sequence = AtomicLong(0L)

    private val deathRecipient = IBinder.DeathRecipient { main.post { handleBinderDeath(generation) } }

    private val events: IHostEvents = object : IHostEvents.Stub() {
        override fun event(value: String?) {
            handleEvent(value)
        }

        override fun pcm(frame: ByteArray?) {
            if (frame != null) runCatching { pcmListener?.invoke(frame) }
        }

        override fun markAttempt(id: String?): Boolean {
            if (id == null || !ATTEMPT_ID_PATTERN.matches(id)) throw IllegalArgumentException("Invalid operation id")
            return HostStore.get(context).markAttemptOnce(id)
        }
    }

    /** 绑定由 BridgeProvider.attach 交接的 Binder；仅在宿主角色且代次匹配时接受。 */
    fun bind(candidate: IBinder?, roleGeneration: Long): Boolean {
        if (!DeviceRoleGuard.accepts(Role.HOST, roleGeneration, context)) {
            lastError = "角色或代次已变化，拒绝绑定特权桥"
            return false
        }
        if (candidate == null || !candidate.isBinderAlive) {
            lastError = "特权桥 Binder 不存在或已失效"
            return false
        }
        if ((state == State.INITIALIZING || state == State.READY) && binder === candidate && generation == roleGeneration) {
            return true
        }
        if (state != State.DETACHED) detach(destroyRemote = false)
        generation = roleGeneration
        binder = candidate
        lastError = null
        state = State.INITIALIZING
        try {
            candidate.linkToDeath(deathRecipient, 0)
        } catch (error: RemoteException) {
            fail("特权桥已退出：${error.message}")
            return false
        }
        val proxy = IHostBridge.Stub.asInterface(candidate)
        bridge = proxy
        HostService.updateBridgeState("特权桥初始化中")
        worker.execute {
            try {
                if (generation != roleGeneration || !DeviceRoleGuard.accepts(Role.HOST, roleGeneration, context)) {
                    main.post { if (generation == roleGeneration) detach(destroyRemote = false) }
                    return@execute
                }
                proxy.initialize(events)
                main.post {
                    if (generation == roleGeneration && binder === candidate &&
                        DeviceRoleGuard.accepts(Role.HOST, roleGeneration, context)
                    ) {
                        state = State.READY
                        lastError = null
                        HostService.updateBridgeState("运行中（shell 权限）")
                        RoleManager.get(context).onControllerReady(roleGeneration)
                    }
                }
            } catch (error: Throwable) {
                main.post {
                    if (generation == roleGeneration) {
                        fail("特权桥初始化失败：${error.message ?: error.javaClass.simpleName}")
                    }
                }
            }
        }
        return true
    }

    /**
     * 受控请求。仅供普通进程原生模块调用；args 必须是原生层构造的 Map，不接受原始网络 JSON 字符串。
     *
     * 路由规则：
     *  1. 特权桥已就绪且角色/代次仍匹配 → 走特权通道（能力最全）；
     *  2. 否则退回公开 API 通道（普通用户路径，只需要角色是 HOST，不依赖特权进程）；
     *  3. 两者都不支持该 op → 抛出带中文能力说明的 [ErrorCodes.ACTIVATION_REQUIRED]。
     */
    fun request(op: String, args: Map<String, Any?> = emptyMap(), requestId: String? = null): JSONObject {
        if (op !in ALLOWED_OPS) throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "不允许的电话桥操作：$op")
        val proxy = bridge
        val roleGeneration = generation
        if (state == State.READY && proxy != null && DeviceRoleGuard.accepts(Role.HOST, roleGeneration, context)) {
            return requestPrivileged(proxy, roleGeneration, op, args, requestId)
        }
        // 公开 API 通道不绑定特权桥代次，只要求当前角色仍是被控端。
        DeviceRoleGuard.requireCurrentRole(Role.HOST, context, "电话请求")
        if (op in publicApi.capabilities) {
            // 公开 API 后端要求 send/dial 自带幂等 id（它不会兜底生成）。
            // 优先用控制面透传的 requestId；没有时（例如本地 UI 直接触发）才生成一个。
            val fallbackArgs = if (op == "send" || op == "dial") {
                args + ("requestId" to (requestId ?: "tp-pub-${sequence.incrementAndGet()}"))
            } else {
                args
            }
            return publicApi.request(op, fallbackArgs)
        }
        throw TailPhoneException(
            ErrorCodes.ACTIVATION_REQUIRED,
            "当前模式不支持「${TelephonyOps.describe(op)}」：${lastError ?: "特权桥尚未就绪"}",
        )
    }

    /** 特权通道：把受控请求封成 v1 信封交给 :privileged 的 TelephonyCore。 */
    private fun requestPrivileged(
        proxy: IHostBridge,
        roleGeneration: Long,
        op: String,
        args: Map<String, Any?>,
        requestId: String?,
    ): JSONObject {
        val request = JSONObject().apply {
            put("v", 1)
            put("t", "request")
            // 幂等键必须是端到端稳定的：同一次控制面请求重试时必须得到同一个 id，
            // 否则 TelephonyCore.markAttempt 永远放行，重试会重复发短信/拨号。
            put("id", requestId ?: "tp-$roleGeneration-${sequence.incrementAndGet()}")
            put("op", op)
            put("args", JSONObject(args))
        }
        val raw = proxy.request(request.toString())
        val result = JSONObject(raw)
        if (!result.optBoolean("ok", false)) {
            throw TailPhoneException("telephony_${result.optString("error").substringBefore(':')}", result.optString("error", "电话桥请求失败"))
        }
        return result.optJSONObject("data") ?: JSONObject()
    }

    /** 开始投递公开 API 通道的事件（托管开启时调用）；幂等。 */
    fun startFallback() {
        runCatching { publicApi.start(fallbackListener) }
    }

    /**
     * 控制面订阅电话层事件（call / sms_status 等原始 v1 事件 JSON）。
     * 事件监听不随 stop 清空，必须在停止托管时显式传 null。
     */
    fun setEventListener(listener: ((String) -> Unit)?) {
        hostEventListener = listener
    }

    /** 控制面订阅通话 PCM（16k/mono/20ms）。帧不缓存、不落盘；无订阅者时直接丢弃。 */
    fun setPcmListener(listener: ((ByteArray) -> Unit)?) {
        pcmListener = listener
    }

    /** 把主控 WebRTC 上行解码得到的 640B PCM 注入特权的蜂窝通话上行。 */
    fun acceptPcm(frame: ByteArray) {
        if (state != State.READY || !DeviceRoleGuard.accepts(Role.HOST, generation, context)) return
        try {
            bridge?.pcm(frame)
        } catch (_: Throwable) {
            // 通话结束/特权桥退出时丢弃当前帧；下一帧会重新校验。
        }
    }

    /** 停止公开 API 通道的事件投递（暂停托管时调用）；幂等。 */
    fun stopFallback() {
        runCatching { publicApi.stop() }
    }

    /** 解绑本地引用；destroyRemote=true 时同时经 Binder 终止特权进程（角色退出/停用托管）。 */
    fun detach(destroyRemote: Boolean) {
        val currentBridge = bridge
        val currentBinder = binder
        generation = -1L
        bridge = null
        binder = null
        state = State.DETACHED
        if (currentBinder != null) {
            try {
                currentBinder.unlinkToDeath(deathRecipient, 0)
            } catch (_: Throwable) {
            }
        }
        if (destroyRemote && currentBridge != null) {
            try {
                currentBridge.destroy()
            } catch (_: Throwable) {
                // 对端可能已在 destroy() 内自杀，DeadObjectException 属于预期。
            }
        } else if (currentBridge != null) {
            // 暂停托管或服务被销毁：让 TelephonyCore 停止事件投递与音频采集，但保留特权进程以便同一次激活内恢复。
            try {
                currentBridge.disconnect()
            } catch (_: Throwable) {
                // Binder 已死亡时忽略。
            }
        }
        if (destroyRemote) worker.shutdownNow()
    }

    fun diagnostics(): Map<String, Any?> = linkedMapOf(
        "state" to state.name.lowercase(),
        // 公开 API 通道也算「电话能力可用」，否则普通用户模式下控制面会误判为未就绪。
        "initialized" to (state == State.READY || publicApi.capabilities.isNotEmpty()),
        "attached" to (binder != null && binder?.isBinderAlive == true),
        "lastError" to lastError,
        "generation" to generation,
        "mode" to mode,
        "privileged" to (state == State.READY && bridge != null),
        "capabilities" to capabilities.toList().sorted(),
        "publicApi" to publicApi.diagnostics(),
    )

    private fun fail(message: String) {
        lastError = message
        state = State.FAILED
        HostService.updateBridgeState("特权桥异常：$message")
        RoleManager.get(context).onControllerFailed(generation, message)
    }

    private fun handleBinderDeath(deadGeneration: Long) {
        if (deadGeneration <= 0L || deadGeneration != generation) return
        val message = "特权桥已断开（特权进程退出），请重新执行 ADB 激活"
        detach(destroyRemote = false)
        lastError = message
        state = State.FAILED
        HostService.updateBridgeState(message)
        RoleManager.get(context).onBridgeLost(message)
    }

    private fun handleEvent(value: String?) {
        if (value.isNullOrBlank()) return
        try {
            val event = JSONObject(value)
            when (event.optString("event")) {
                "call" -> {
                    val data = event.optJSONObject("data")
                    HostService.updateCallState(data?.optString("state") ?: "unknown")
                }
                "media" -> {
                    val data = event.optJSONObject("data")
                    HostService.updateMediaState(if (data?.optBoolean("active", false) == true) "active" else "inactive")
                }
                "error" -> HostService.updateBridgeState("特权桥事件错误（详情见诊断）")
                // "sms" 事件：本地短信库迁移尚未实现，不落盘、不进入日志。
            }
        } catch (_: Throwable) {
            // 非法事件不进入日志正文，避免把可能含号码的原始串写入 logcat。
            HostService.updateBridgeState("收到无法解析的特权桥事件")
        }
        runCatching { hostEventListener?.invoke(value) }
    }

    companion object {
        val ALLOWED_OPS = setOf(
            "status", "history", "call_log", "send", "dial", "answer", "hangup", "switch_profile",
            "media_prepare", "media_start", "media_stop",
            // 远程控制：只经特权桥透传到 :privileged 的 RemoteControlCore；公开 API 后端不实现。
            "remote_begin", "remote_frame", "remote_input", "remote_end",
            // H.264 通路：关键帧请求 / 诊断 / 旋转后重建。
            "remote_keyframe", "remote_video_status", "remote_video_restart",
        )
        private val ATTEMPT_ID_PATTERN = Regex("^[A-Za-z0-9-]{1,100}$")

        /**
         * 公开 API 通道当前可用的能力。**不依赖 HostService 是否在运行**，
         * 因此在开启托管之前的激活状态判定里也能用（见 RoleManager.refreshActivationLocked）。
         *
         * 只做权限检查，没有副作用。
         */
        fun publicApiCapabilities(context: Context): Set<String> =
            runCatching { PublicApiTelephonyBackend(context).capabilities }.getOrDefault(emptySet())
    }
}
