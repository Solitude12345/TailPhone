package app.tailphone.direct.host

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Base64
import android.util.Log
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.service.HostService
import app.tailphone.gomobile.Gomobile
import org.json.JSONArray
import org.json.JSONObject

/**
 * Host 控制面：把 Go `tailbridge` 的 Direct v3 监听器接到本机特权电话桥。
 *
 * 职责边界：
 *  - Go 侧负责 tsnet 传输、WebSocket 升级、WhoIs 身份、配对与鉴权、幂等/代次守卫；
 *  - 本类只把已通过鉴权的命令翻译成 [TelephonyBridgeController.request] 的受控调用，
 *    并把结果按 `CommandOutcome` 结构返回；
 *  - 事件（call_state / sms_received / sms_status / profile_update）由 [drainEvents]
 *    交给 Flutter，Dart 侧不需要理解 Go 结构体。
 *
 * 只在普通进程使用；不会启动特权进程，也不直接持有音频或密钥。
 */
class HostControlPlane private constructor(private val context: Context) {

    private val telephony: TelephonyBridgeController
        get() = HostService.telephony()
            ?: throw TailPhoneException("hosting_off", "托管服务未运行，无法执行电话或短信命令")
    private var listenerHandle: String? = null
    private var nodeHandle: String? = null
    @Volatile
    private var running = false
    private var startedAt = 0L
    private var lastError: String? = null

    @Volatile private var drainRunning = false
    private var drainThread: Thread? = null
    private var drainGeneration = 0L
    private var lastDrainWarningAt = 0L

    // 短信/来电事件桥：Go 的 PublishHostEvent 需要把电话层事件按协议发给主控。
    // 仅由 drain 线程访问的短信游标；来电字段由 callLock 保护。
    private var lastSmsId = -1L
    private var lastSmsPollAt = 0L
    private val callLock = Any()
    private var callSeq = 0L
    private var activeCallId: String? = null
    private var activeCallDirection: String? = null
    private var pendingDialCallId: String? = null
    // 设置页「测试通知」触发的合成来电：只走实时信令，不写被控端的真实通话状态。
    private val mainHandler = Handler(Looper.getMainLooper())
    private val testCallLock = Any()
    private val testCallIds = LinkedHashSet<String>()
    @Volatile private var defaultProfileId = "sim1"
    private val telephonyEventSink: (String) -> Unit = { value -> handleTelephonyEvent(value) }
    // WebRTC 语音桥：通话 PCM 下行交给 Go，Go 的远端 PCM 上行由独立 20ms 线程拉回注入。
    private val telephonyPcmSink: (ByteArray) -> Unit = { frame -> pushVoiceDownlink(frame) }
    @Volatile private var voicePumpRunning = false
    private var voicePumpThread: Thread? = null
    private var voicePumpGeneration = 0L

    /**
     * 远程控制屏幕泵：~15ms 轮询上行输入 + ~5fps JPEG 帧。
     * 复用 [listenerHandle]，因此必须在 listenerHandle 仍有效时启动/停止。
     */
    private val screenPump = HostScreenPump(
        context = context,
        listenerHandle = { listenerHandle },
        telephony = { HostService.telephony() },
    )

    /**
     * 后台排空控制面事件队列：Go 把主控命令以 "command" 事件入队，由 drainEvents 执行并
     * RespondCommand。开机自动托管时 Flutter 未运行（没有 Dart 计时器），必须由这里兜底，
     * 否则短信历史 / 发短信 / 拨号等命令永远不会执行。
     */
    private fun startDrainLoop() {
        if (drainRunning) return
        drainRunning = true
        val generation = ++drainGeneration
        drainThread = Thread {
            while (drainRunning && generation == drainGeneration) {
                try {
                    if (running) {
                        ensureTelephonyEventSink()
                        try {
                            drainEvents(32)
                        } catch (error: Throwable) {
                            warnThrottled("drainEvents failed", error)
                        }
                        try {
                            pollNewSmsIfDue()
                        } catch (error: Throwable) {
                            warnThrottled("sms poll failed", error)
                        }
                    }
                    Thread.sleep(300)
                } catch (_: InterruptedException) {
                    break
                } catch (error: Throwable) {
                    warnThrottled("drain loop iteration failed", error)
                }
            }
        }.also { it.isDaemon = true; it.start() }
    }

    private fun warnThrottled(message: String, error: Throwable) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastDrainWarningAt < 10_000) return
        lastDrainWarningAt = now
        Log.w(TAG, "$message: ${error.javaClass.simpleName}: ${error.message}")
    }

    private fun ensureTelephonyEventSink() {
        HostService.telephony()?.let {
            it.setEventListener(telephonyEventSink)
            it.setPcmListener(telephonyPcmSink)
        }
    }

    /** 通话下行 PCM（640B/20ms）→ Go WebRTC 语音桥；无语音会话时 Go 侧直接丢弃。 */
    private fun pushVoiceDownlink(frame: ByteArray) {
        if (!running || frame.isEmpty()) return
        val handle = listenerHandle ?: return
        try {
            Gomobile.hostVoicePushPCM(handle, Base64.encodeToString(frame, Base64.NO_WRAP))
        } catch (error: Throwable) {
            warnThrottled("hostVoicePushPCM failed", error)
        }
    }

    /**
     * 20ms 语音上行泵：从 Go 拉取远端 PCM 帧并注入特权电话桥的蜂窝上行。
     * 独立于 300ms 的事件 drain 线程，避免把语音延迟到几百毫秒。
     */
    private fun startVoicePump() {
        if (voicePumpRunning) return
        voicePumpRunning = true
        val generation = ++voicePumpGeneration
        voicePumpThread = Thread {
            while (voicePumpRunning && generation == voicePumpGeneration) {
                try {
                    val handle = listenerHandle
                    if (handle != null) {
                        val raw = Gomobile.hostVoicePullPCM(handle, 4)
                        if (raw.isNotBlank()) {
                            val tele = HostService.telephony()
                            for (line in raw.lineSequence()) {
                                val text = line.trim()
                                if (text.isEmpty()) continue
                                val pcm = runCatching { Base64.decode(text, Base64.NO_WRAP) }.getOrNull() ?: continue
                                tele?.acceptPcm(pcm)
                            }
                        }
                    }
                    Thread.sleep(15)
                } catch (_: InterruptedException) {
                    break
                } catch (error: Throwable) {
                    warnThrottled("voice uplink pump failed", error)
                    try {
                        Thread.sleep(50)
                    } catch (_: InterruptedException) {
                        break
                    }
                }
            }
        }.also { it.isDaemon = true; it.start() }
    }

    private fun stopVoicePump() {
        voicePumpRunning = false
        voicePumpGeneration++
        voicePumpThread?.interrupt()
        voicePumpThread = null
    }

    @Synchronized
    fun start(
        nodeHandle: String,
        hostId: String,
        port: Int = 8443,
        bindAddress: String? = null,
        systemTailnet: Boolean = false,
    ): Map<String, Any?> {
        stop()
        val lanMode = !bindAddress.isNullOrBlank()
        val config = JSONObject().apply {
            put("hostId", hostId)
            put("port", port)
            put("hostName", "TailPhone Host")
            if (lanMode) put("bindAddress", bindAddress)
        }.toString()
        return try {
            // 队列模式：不注册原生回调，命令由 Go 放进事件队列，drainEvents 就地执行并回写。
            // LAN 模式不经过 tsnet：从没加入 Tailnet 的节点也能托管。
            val handle = if (lanMode) {
                Gomobile.startLanListener(nodeHandle, config)
            } else if (systemTailnet) {
                // 系统 Tailnet 直连：监听挂在 tsnet 节点上，但用 LAN 式鉴权（不做 WhoIs），
                // 让经系统级 tailnet 到达、自身没有 tsnet 节点的主控也能配对与连接。
                Gomobile.startSystemTailnetListener(nodeHandle, config)
            } else {
                Gomobile.startControlListener(nodeHandle, config)
            }
            listenerHandle = handle
            this.nodeHandle = nodeHandle
            running = true
            startedAt = System.currentTimeMillis()
            lastError = null
            lastSmsId = -1L
            lastSmsPollAt = 0L
            defaultProfileId = "sim1"
            synchronized(callLock) {
                activeCallId = null
                activeCallDirection = null
                pendingDialCallId = null
            }
            ensureTelephonyEventSink()
            startDrainLoop()
            startVoicePump()
            screenPump.start()
            status()
        } catch (error: Throwable) {
            running = false
            lastError = error.message ?: error.javaClass.simpleName
            Log.e(TAG, "startControlListener failed", error)
            throw TailPhoneException(
                "control_plane_failed",
                "无法在 Tailnet 上启动控制面：$lastError",
            )
        }
    }

    @Synchronized
    fun stop(): Map<String, Any?> {
        // 先停屏幕泵：它要用仍然有效的 listenerHandle 通知 Go 结束远程会话并释放特权侧资源。
        screenPump.stop()
        val handle = listenerHandle
        listenerHandle = null
        running = false
        drainRunning = false
        drainGeneration++
        stopVoicePump()
        mainHandler.removeCallbacksAndMessages(null)
        synchronized(testCallLock) { testCallIds.clear() }
        runCatching { HostService.telephony()?.let { it.setEventListener(null); it.setPcmListener(null) } }
        lastSmsId = -1L
        synchronized(callLock) {
            activeCallId = null
            activeCallDirection = null
            pendingDialCallId = null
        }
        if (handle != null) {
            runCatching { Gomobile.hostVoiceReleaseAll(handle) }
            try {
                Gomobile.closeControlListener(handle)
            } catch (error: Throwable) {
                Log.w(TAG, "closeControlListener failed", error)
            }
        }
        return status()
    }

    @Synchronized
    fun status(): Map<String, Any?> = linkedMapOf(
        "ok" to true,
        "running" to running,
        "listener" to listenerHandle,
        "node" to nodeHandle,
        "port" to 8443,
        "startedAt" to startedAt,
        "lastError" to lastError,
        "telephonyReady" to (HostService.telephony()?.diagnostics()?.get("initialized") == true),
        // 远程控制诊断：Go 侧 :8444 会话状态（active/locked/帧计数等）。用 JSON 字符串回传，
        // 因为 MethodChannel 标准编解码器不认 org.json 对象。
        "screenJson" to screenStatusJson(),
    )

    private fun screenStatusJson(): String? {
        val handle = listenerHandle ?: return null
        return runCatching { Gomobile.hostScreenStatus(handle) }.getOrNull()
    }

    /** 一次性配对码（Go 侧生成，2 分钟有效，不含 Tailnet 私钥）。 */
    @Synchronized
    fun pairingCode(): Map<String, Any?> {
        val handle = requireListener()
        val raw = Gomobile.createPairingCode(handle)
        val code = JSONObject(raw)
        // 统一成应用内的 v3 负载：v/hostId/nodeId/pub/addr/secret/exp/transport
        // pub 是主机节点公钥，LAN 直连时主控端用它固定主机身份（没有 WhoIs 可用）。
        val payload = JSONObject().apply {
            put("v", code.optInt("v", 3))
            put("hostId", code.optString("hostId"))
            put("nodeId", code.optString("hostNodeId"))
            put("pub", code.optString("hostPublicKey"))
            put("addr", code.optString("address"))
            put("secret", code.optString("pairingToken"))
            put("exp", code.optLong("expiresAt"))
            put("transport", code.optString("transport", "tailnet"))
        }
        return linkedMapOf(
            "ok" to true,
            "payload" to payload.toString(),
            "hostId" to payload.optString("hostId"),
            "nodeId" to payload.optString("nodeId"),
            "publicKey" to payload.optString("pub"),
            "address" to payload.optString("addr"),
            "transport" to payload.optString("transport"),
            "expiresAt" to payload.optLong("exp"),
        )
    }

    @Synchronized
    fun pendingPairings(): Map<String, Any?> {
        val handle = requireListener()
        val list = JSONArray(Gomobile.listPendingPairings(handle))
        val items = ArrayList<Map<String, Any?>>(list.length())
        for (index in 0 until list.length()) {
            val item = list.optJSONObject(index) ?: continue
            items.add(
                linkedMapOf(
                    "token" to item.optString("token"),
                    "clientId" to item.optString("clientId"),
                    "clientName" to item.optString("deviceName"),
                    "clientNodeId" to item.optString("clientNodeId"),
                    "publicKey" to item.optString("publicKey"),
                    "requestedAt" to item.optLong("requestedAt"),
                    "permissions" to item.optJSONArray("permissions")?.toString(),
                ),
            )
        }
        return linkedMapOf("ok" to true, "pending" to items)
    }

    @Synchronized
    fun approvePairing(token: String, permissionsJson: String): Map<String, Any?> {
        val handle = requireListener()
        Gomobile.approvePairing(handle, token, permissionsJson)
        return linkedMapOf("ok" to true)
    }

    @Synchronized
    fun rejectPairing(token: String): Map<String, Any?> {
        val handle = requireListener()
        Gomobile.rejectPairing(handle, token)
        return linkedMapOf("ok" to true)
    }

    @Synchronized
    fun pairedClients(): Map<String, Any?> {
        val handle = requireListener()
        val list = JSONArray(Gomobile.listPairedClients(handle))
        val items = ArrayList<Map<String, Any?>>(list.length())
        for (index in 0 until list.length()) {
            val item = list.optJSONObject(index) ?: continue
            items.add(
                linkedMapOf(
                    "clientId" to item.optString("clientId"),
                    "name" to item.optString("deviceName"),
                    "nodeId" to item.optString("clientNodeId"),
                    "publicKey" to item.optString("publicKey"),
                    "pairedAt" to item.optLong("pairedAt"),
                    "lastSeenAt" to item.optLong("lastSeenAt"),
                    "permissions" to item.optJSONArray("permissions")?.toString(),
                    "online" to item.optBoolean("online", false),
                ),
            )
        }
        return linkedMapOf("ok" to true, "clients" to items)
    }

    @Synchronized
    fun revokeClient(clientId: String): Map<String, Any?> {
        val handle = requireListener()
        Gomobile.revokePairedClient(handle, clientId)
        return linkedMapOf("ok" to true)
    }

    /**
     * 更新某个已配对主控的权限集合（**逗号分隔**字符串，例如 `"sms.read,sms.send,screen.control"`）。
     *
     * 由 TailPhoneChannel.hostSetClientPermissions 调用；权限名先做字符集/数量校验再交给 Go，
     * 具体授权语义与拒绝逻辑由 Go 侧负责。返回值带规范化后的权限列表，便于 Dart 侧回显。
     */
    @Synchronized
    fun setClientPermissions(clientId: String, permissionsCsv: String): Map<String, Any?> {
        val handle = requireListener()
        val trimmedId = clientId.trim()
        if (trimmedId.isEmpty() || trimmedId.length > 128) {
            throw TailPhoneException("invalid_arguments", "clientId 无效")
        }
        val permissions = permissionsCsv.split(',')
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .distinct()
        if (permissions.size > MAX_CLIENT_PERMISSIONS) {
            throw TailPhoneException("invalid_arguments", "权限项过多")
        }
        for (permission in permissions) {
            if (!PERMISSION_RE.matches(permission)) {
                throw TailPhoneException("invalid_arguments", "权限名无效：$permission")
            }
        }
        Gomobile.setPairedClientPermissions(handle, trimmedId, permissions.joinToString(","))
        return linkedMapOf("ok" to true, "permissions" to permissions)
    }

    /** 通知栏「停止远程控制」入口；幂等。 */
    fun stopRemoteControl() {
        screenPump.stop()
    }

    /** 取出自上次调用以来的事件（Flutter 侧定时拉取）。 */
    @Synchronized
    fun drainEvents(limit: Int = 32): Map<String, Any?> {
        val handle = listenerHandle ?: return linkedMapOf("ok" to true, "events" to emptyList<Any?>())
        val raw = Gomobile.pollEvents(handle, limit.toLong())
        val array = if (raw.isBlank()) JSONArray() else JSONArray(raw)
        val events = ArrayList<String>(array.length())
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            // 命令事件在这里同步执行电话桥并回写结果，Dart 侧只看到业务事件。
            if (item.optString("type") == "command") {
                val dataObj = item.optJSONObject("data")
                val envelopeObj = dataObj?.optJSONObject("envelope")
                val op = envelopeObj?.optString("op").orEmpty()
                // 读命令没有线上 requestId，Go 用私有的 commandId 关联等待者；
                // 旧 side-effect 路径回退到 envelope.requestId。
                val commandId = dataObj?.optString("commandId").orEmpty()
                    .ifEmpty { envelopeObj?.optString("requestId").orEmpty() }
                val payload = dataObj?.toString() ?: "{}"
                val outcome = handleCommand(payload)
                val state = runCatching { JSONObject(outcome).optString("state") }.getOrDefault("?")
                val code = runCatching { JSONObject(outcome).optString("code") }.getOrDefault("")
                if (commandId.isNotBlank()) {
                    try {
                        Gomobile.respondCommand(handle, commandId, outcome)
                        Log.i(TAG, "command op=$op state=$state code=$code")
                    } catch (error: Throwable) {
                        Log.w(TAG, "respondCommand failed op=$op state=$state: ${error.message}")
                    }
                } else {
                    Log.w(TAG, "command without correlation id op=$op state=$state; response dropped")
                }
                continue
            }
            events.add(item.toString())
        }
        return linkedMapOf("ok" to true, "events" to events)
    }

    // ------------------------------------------------------------------ commands

    private fun handleCommand(requestJson: String): String {
        val request = runCatching { JSONObject(requestJson) }.getOrNull()
            ?: return failed("invalid_request", "命令格式无法解析")
        val envelope = request.optJSONObject("envelope") ?: return failed("invalid_request", "缺少信封")
        val op = envelope.optString("op")
        val args = envelope.optJSONObject("args") ?: JSONObject()
        val callId = envelope.optString("callId").takeIf { it.isNotBlank() }
        // 控制面的 requestId 是端到端幂等键：必须一路透传到电话层，
        // 否则「结果未知时不要自动重试」形同虚设（重试会被当成新请求重复发短信/拨号）。
        val requestId = envelope.optString("requestId").takeIf { it.isNotBlank() }
        val sessionId = envelope.optString("sessionId").takeIf { it.isNotBlank() }
        val generation = envelope.optInt("generation", 0)
        return try {
            val data = dispatch(op, args, callId, requestId, sessionId, generation)
            JSONObject().apply {
                put("state", "succeeded")
                put("data", data)
            }.toString()
        } catch (error: TailPhoneException) {
            Log.w(TAG, "command $op failed: ${error.code}", error)
            failed(protocolErrorCode(error.code, error.message), error.message ?: error.code)
        } catch (error: Throwable) {
            Log.e(TAG, "command $op crashed", error)
            failed("INTERNAL", error.message ?: error.javaClass.simpleName)
        }
    }

    /**
     * 控制面 op → 电话层 op 的映射。
     *
     * **参数名必须与电话层的白名单逐字一致**（`Wire.fields` 对未知字段直接抛
     * "Unknown field"，`PublicApiTelephonyBackend` 同样严格）。因此这里统一把控制面参数
     * 映射成电话层要求的 `number` / `body` / `subscriptionId` / `mode`：参数名对不上时
     * 电话层会直接拒绝除 status/history 以外的每条命令。
     *
     * `answer` / `hangup` / `media_stop` 在电话层不接受任何参数，因此不能再带 `callId`。
     * 控制面的 `profileId` 语义上是订阅，能解析成正整数时作为 `subscriptionId` 传下去。
     */
    @Suppress("UNUSED_PARAMETER")
    private fun dispatch(
        op: String,
        args: JSONObject,
        callId: String?,
        requestId: String?,
        sessionId: String?,
        generation: Int,
    ): JSONObject {
        if (op in MEDIA_CONTROL_OPS) return dispatchMedia(op, args, sessionId, generation)
        val subscriptionId = parseSubscriptionId(args.optString("profileId"))
        val dialCallId = if (op == "dial") {
            newCallId().also { id -> synchronized(callLock) { pendingDialCallId = id } }
        } else {
            null
        }
        val smsCursor = args.optString("cursor").trim()
        val smsBeforeId = if (smsCursor.isEmpty()) {
            null
        } else {
            smsCursor.toLongOrNull()?.takeIf { it > 0 }
                ?: throw TailPhoneException("invalid_arguments", "短信分页游标无效")
        }
        // 通话记录游标与短信游标语义相同（上一页最后一条 `_id`），但错误文案分开，
        // 便于主控区分是哪一类历史的分页参数不合法。
        val callLogCursor = args.optString("cursor").trim()
        val callLogBeforeId = if (callLogCursor.isEmpty()) {
            null
        } else {
            callLogCursor.toLongOrNull()?.takeIf { it > 0 }
                ?: throw TailPhoneException("invalid_arguments", "通话记录游标无效")
        }
        val mapped = when (op) {
            "status" -> "status" to emptyMap<String, Any?>()
            "profiles" -> "status" to emptyMap<String, Any?>()
            // 电话层默认只回 50 条；协议允许最多 200 条，取 100 条让收件箱覆盖更完整。
            "sms_history" -> "history" to buildMap<String, Any?> {
                put("limit", 100)
                // 协议 cursor = 上一页 nextCursor（短信库 _id）；映射到电话层的 beforeId。
                if (smsBeforeId != null) put("beforeId", smsBeforeId)
            }
            // 通话记录尊重主控请求的 limit（协议校验为 0..100；0 表示「用默认」），
            // 上限仍按协议封顶 100。电话层会按 limit+1 查询以判断 hasMore；
            // 电话层字段白名单只允许 limit/beforeId，参数名不能改。
            "call_log" -> "call_log" to buildMap<String, Any?> {
                put("limit", args.optInt("limit", 0).takeIf { it in 1..100 } ?: 100)
                if (callLogBeforeId != null) put("beforeId", callLogBeforeId)
            }
            "sms_send" -> "send" to mapOf<String, Any?>(
                "number" to args.optString("number"),
                "body" to args.optString("body"),
                "subscriptionId" to subscriptionId,
            )
            "dial" -> "dial" to mapOf<String, Any?>(
                "number" to args.optString("number"),
                "subscriptionId" to subscriptionId,
            )
            "answer_call" -> "answer" to emptyMap<String, Any?>()
            "hangup" -> "hangup" to emptyMap<String, Any?>()
            // 切卡需要 expectedIccid 作为可靠目标，控制面若没带就交给电话层报出明确错误。
            "switch_profile" -> "switch_profile" to mapOf<String, Any?>(
                "targetLabel" to args.optString("profileId"),
                "expectedIccid" to args.optString("expectedIccid").takeIf { it.isNotBlank() },
            )
            "media_prepare", "media_start" -> op to mapOf<String, Any?>("mode" to "human")
            "media_stop" -> "media_stop" to emptyMap<String, Any?>()
            else -> throw TailPhoneException("unsupported_operation", "不支持的操作：$op")
        }
        val result = try {
            // 拨号/接听会进入通话，远程控制必须先让位（与 publishCallState 同一语义，
            // 但这里能保证命令下发前就结束会话，避免竞态）。
            if (op == "dial" || op == "answer_call") stopRemoteSession("call_active")
            telephony.request(mapped.first, mapped.second.filterValues { it != null }, requestId)
        } catch (error: Throwable) {
            if (dialCallId != null) {
                synchronized(callLock) { if (pendingDialCallId == dialCallId) pendingDialCallId = null }
            }
            throw error
        }
        // 电话层 history 返回的是 ContentProvider 行（id/number/body/date/type/subscriptionId），
        // 而 Direct v3 的 sms_history 响应必须严格校验为 SMSHistoryData
        // （smsId/profileId/peer/body/timestampMs/direction/status）。直接把电话层行透传回去，
        // 会被 Go 侧 ValidateInbound 拒掉（query response failed validation）。
        val out = when (op) {
            "sms_history" -> smsHistoryToProtocol(result)
            "call_log" -> CallLogProtocolMapper.toProtocol(result, defaultProfileId)
            "status" -> statusToProtocol(result)
            "profiles" -> profilesToProtocol(result)
            else -> result
        }
        if (dialCallId != null) out.put("callId", dialCallId)
        return out
    }

    /**
     * Direct v3 WebRTC 媒体控制（reserve/offer/candidate/media_ready/media_stats/release）。
     * 真正的 Pion PeerConnection 与 TURN 在 Go 语音桥里；这里只做参数校验与转发。
     * 读/写命令的 requestId 规则不适用于 media ops（协议要求不带 requestId）。
     */
    private fun dispatchMedia(
        op: String,
        args: JSONObject,
        sessionId: String?,
        generation: Int,
    ): JSONObject {
        val handle = requireListener()
        val sid = sessionId?.trim().orEmpty()
        if (sid.isEmpty()) throw TailPhoneException("invalid_arguments", "缺少媒体会话 sessionId")
        when (op) {
            "reserve" -> {
                // Go ControlHost.handleMedia 已在该命令前完成 MediaGuard 预占。
                return JSONObject()
            }
            "offer" -> {
                if (generation <= 0) throw TailPhoneException("invalid_arguments", "offer 缺少 generation")
                val sdp = args.optString("sdp")
                if (sdp.isBlank()) throw TailPhoneException("invalid_arguments", "offer 缺少 SDP")
                try {
                    Gomobile.hostVoiceOffer(handle, sid, generation.toLong(), sdp)
                } catch (error: Throwable) {
                    Log.w(TAG, "hostVoiceOffer failed sid=$sid gen=$generation", error)
                    throw TailPhoneException("voice_media_failed", error.message ?: "无法建立语音媒体")
                }
                val offerStatus = runCatching { Gomobile.hostVoiceStatus(handle) }.getOrNull()
                Log.i(TAG, "voice offer accepted sid=$sid gen=$generation status=$offerStatus")
                return JSONObject()
            }
            "candidate" -> {
                if (generation <= 0) throw TailPhoneException("invalid_arguments", "candidate 缺少 generation")
                try {
                    Gomobile.hostVoiceCandidate(handle, sid, generation.toLong(), args.toString())
                } catch (error: Throwable) {
                    throw TailPhoneException("voice_media_failed", error.message ?: "无法添加语音候选")
                }
                return JSONObject()
            }
            "media_ready", "media_stats" -> {
                val voiceStatus = runCatching { Gomobile.hostVoiceStatus(handle) }.getOrNull()
                Log.i(TAG, "voice $op sid=$sid status=$voiceStatus")
                return JSONObject()
            }
            "release" -> {
                runCatching { Gomobile.hostVoiceRelease(handle, sid) }
                Log.i(TAG, "voice release sid=$sid")
                return JSONObject()
            }
            else -> throw TailPhoneException("unsupported_operation", "不支持的媒体操作：$op")
        }
    }

    /** 电话层 status → 协议 StatusData。 */
    private fun statusToProtocol(raw: JSONObject): JSONObject {
        val battery = raw.optJSONObject("battery")
        val subs = raw.optJSONArray("subscriptions") ?: JSONArray()
        var network = ""
        var bestScore = -1
        for (i in 0 until subs.length()) {
            val s = subs.optJSONObject(i) ?: continue
            val active = s.optBoolean("active", false)
            val inService = s.optString("cellularState") == "in_service"
            val type = s.optString("cellularNetworkType").trim()
            if (type.isEmpty() || type.equals("UNKNOWN", ignoreCase = true)) continue
            // 优先在网且已注册的网络类型；其次是 slot 激活的卡。特权模式会把未激活
            // 的占位订阅也列出来，不能拿第一条 active/no-service 就当作网络。
            val score = when {
                active && inService -> 3
                active -> 2
                inService -> 1
                else -> 0
            }
            if (score > bestScore) {
                bestScore = score
                network = type
            }
        }
        val batteryLevel = battery?.optInt("level", -1) ?: -1
        val model = clipUtf8(android.os.Build.MODEL ?: "", 64)
        val os = clipUtf8("Android " + (android.os.Build.VERSION.RELEASE ?: ""), 32)
        val out = JSONObject().apply {
            put("telephonyReady", subs.length() > 0)
            put("batteryPercent", batteryLevel.coerceIn(-1, 100))
            put("charging", battery?.optBoolean("charging", false) ?: false)
            put("network", clipUtf8(network, 32))
            put("state", if (subs.length() > 0) "ready" else "no_service")
            put("updatedAt", System.currentTimeMillis())
            put("deviceModel", model)
            put("deviceOs", os)
        }
        // 主机存储状态：data 分区总量/可用量。协议里两个字段都是 omitempty，
        // 且要求「total 为 0 时 free 必须也为 0」「free 不得大于 total」。
        // 存储只是可选信息，任何异常都不能让整条 status 失败，所以整体 runCatching。
        runCatching {
            val stat = android.os.StatFs(android.os.Environment.getDataDirectory().absolutePath)
            val total = stat.totalBytes
            val free = stat.availableBytes
            if (total > 0L && free in 0L..total) {
                out.put("storageTotalBytes", total)
                out.put("storageFreeBytes", free)
            }
        }
        // 主控 WebRTC 的 relay-only TURN 配置（host 本机 tsnet 上的 TURN）。
        // 仅通过已认证的 Direct v3 状态响应下发；不落盘、不写日志。
        val handle = listenerHandle
        if (handle != null) {
            val iceRaw = runCatching { Gomobile.getVoiceIceConfig(handle) }.getOrNull()
            val ice = if (iceRaw.isNullOrBlank()) null else runCatching { JSONObject(iceRaw) }.getOrNull()
            val url = ice?.optString("url").orEmpty()
            val user = ice?.optString("username").orEmpty()
            val pass = ice?.optString("password").orEmpty()
            if (url.isNotEmpty() && user.isNotEmpty() && pass.isNotEmpty()) {
                out.put("turnUrl", clipUtf8(url, 256))
                out.put("turnUsername", clipUtf8(user, 128))
                out.put("turnPassword", clipUtf8(pass, 128))
            }
        }
        return out
    }

    /**
     * 电话层 status → 协议 ProfilesData（profileId 统一 sim<subscriptionId>）。
     *
     * 特权模式（TelephonyCore）会返回全部订阅（本机 6 条，其中仅 4/6 在槽位激活），
     * 这里只保留 active 的实体卡；同时把真实号码/信号/网络类型一并带给主控。
     */
    private fun profilesToProtocol(raw: JSONObject): JSONObject {
        val subs = raw.optJSONArray("subscriptions") ?: JSONArray()
        val out = JSONArray()
        var preferred: String? = null
        for (i in 0 until subs.length()) {
            if (out.length() >= 8) break
            val s = subs.optJSONObject(i) ?: continue
            if (!s.optBoolean("active", false)) continue
            val id = s.optInt("id", 0)
            if (id <= 0) continue
            val profileId = "sim$id"
            val inService = s.optString("cellularState") == "in_service"
            if (preferred == null && inService) preferred = profileId
            val suffix = s.optString("iccid").takeLast(4).filter { it.isDigit() }
            val carrier = clipUtf8(
                s.optString("carrierName").ifBlank { s.optString("displayName") },
                64,
            )
            val networkType = s.optString("cellularNetworkType").trim().take(16)
            val phone = normalizePhoneNumber(s.optString("phoneNumber"))
            out.put(JSONObject().apply {
                put("profileId", profileId)
                put("slot", s.optInt("slot", 0).coerceIn(0, 15))
                if (carrier.isNotEmpty()) put("carrier", carrier)
                if (suffix.isNotEmpty()) put("iccidSuffix", suffix)
                put("active", true)
                put("ready", inService)
                if (phone.isNotEmpty()) put("phoneNumber", phone)
                if (networkType.matches(Regex("^[A-Za-z0-9+_-]{1,16}$"))) put("networkType", networkType)
                if (s.has("signalLevel") && !s.isNull("signalLevel")) {
                    val level = s.optInt("signalLevel", -1)
                    if (level in -1..4) put("signalLevel", level)
                }
                if (s.has("signalDbm") && !s.isNull("signalDbm")) {
                    val dbm = s.optInt("signalDbm", 0)
                    if (dbm in -200..0) put("signalDbm", dbm)
                }
            })
        }
        if (preferred != null) defaultProfileId = preferred
        else if (out.length() > 0) defaultProfileId = out.optJSONObject(0)?.optString("profileId") ?: defaultProfileId
        return JSONObject().apply { put("profiles", out) }
    }

    /**
     * 把电话层 history 的行转成协议 SMSHistoryData：
     *  - type 1=收件箱 → incoming；2=已发送 / 4=发件箱 → outgoing；5=失败 → failed
     *  - 号码 / 正文不符合协议约束的行直接跳过（否则整页响应校验失败）
     *  - profileId 用真实订阅 id（sim<subscriptionId>），与 profiles 返回对齐
     */
    private fun smsHistoryToProtocol(raw: JSONObject): JSONObject {
        val rows = raw.optJSONArray("messages") ?: JSONArray()
        val out = JSONArray()
        for (i in 0 until rows.length()) {
            val r = rows.optJSONObject(i) ?: continue
            out.put(smsRowToRecord(r, incomingOnly = false) ?: continue)
        }
        val nextId = raw.optLong("nextId", 0L)
        return JSONObject().apply {
            put("messages", out)
            put("hasMore", nextId > 0L)
            put("nextCursor", if (nextId > 0L) nextId.toString() else "")
        }
    }

    /**
     * 把一条 ContentProvider/TelephonyCore 短信行转成协议 SmsRecord。
     * 任何字段不满足 Go 侧严格校验时返回 null（整页不能因一条脏数据而失败）。
     */
    private fun smsRowToRecord(row: JSONObject, incomingOnly: Boolean): JSONObject? {
        val id = row.optLong("id", 0L)
        if (id <= 0L) return null
        val peer = row.optString("number").trim()
        if (!PEER_RE.matches(peer)) return null
        val body = row.optString("body")
        if (!isProtocolSmsBody(body)) return null
        val type = row.optInt("type", 0)
        val incoming = type == 1
        if (incomingOnly && !incoming) return null
        val status = when (type) {
            1 -> "delivered"
            2, 4 -> "sent"
            5 -> "failed"
            else -> "unknown"
        }
        return JSONObject().apply {
            put("smsId", "sms-$id")
            put("profileId", profileIdForSubscription(row.optInt("subscriptionId", -1)))
            put("peer", peer)
            put("body", body)
            put("timestampMs", row.optLong("date", 0L).coerceAtLeast(0L))
            put("direction", if (incoming) "incoming" else "outgoing")
            put("status", status)
        }
    }

    private fun profileIdForSubscription(subscriptionId: Int): String =
        if (subscriptionId > 0) "sim$subscriptionId" else defaultProfileId

    private fun isProtocolSmsBody(body: String): Boolean {
        if (body.isEmpty()) return false
        if (body.toByteArray(Charsets.UTF_8).size > 4096) return false
        for (ch in body) {
            // 与 Go isValidSMSBody 一致：换行/制表符允许，其余 C0 控制字符与 DEL 拒绝。
            if (ch == '\n' || ch == '\r' || ch == '\t') continue
            if (ch.code < 0x20 || ch.code == 0x7f) return false
        }
        return true
    }

    private fun parseSubscriptionId(raw: String): Int? {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        val digits = if (trimmed.startsWith("sim", ignoreCase = true)) trimmed.substring(3) else trimmed
        return digits.toIntOrNull()?.takeIf { it > 0 }
    }

    private fun normalizePhoneNumber(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        val plus = trimmed.startsWith("+")
        val digits = trimmed.filter { it.isDigit() }
        if (digits.length < 3 || digits.length > 20) return ""
        return (if (plus) "+" else "") + digits
    }

    private fun clipUtf8(value: String, maxBytes: Int): String {
        if (value.toByteArray(Charsets.UTF_8).size <= maxBytes) return value
        var end = value.length
        while (end > 0 && value.substring(0, end).toByteArray(Charsets.UTF_8).size > maxBytes) end--
        return value.substring(0, end)
    }

    private fun newCallId(): String = synchronized(callLock) {
        callSeq++
        "call-${System.currentTimeMillis()}-$callSeq"
    }

    /** App 内部错误码 → Direct v3 ErrorCode；协议只接受固定大写枚举。 */
    private fun protocolErrorCode(raw: String, message: String? = null): String {
        val code = raw.trim().lowercase()
        val detail = message?.trim()?.lowercase().orEmpty()
        return when {
            code == "unsupported_operation" -> "OP_NOT_ALLOWED"
            // 特权电话层对未知 op 的报错是 "IllegalArgumentException: Unknown operation"
            // （TelephonyCore.validate 的兜底分支），经 TelephonyBridgeController 包成
            // `telephony_IllegalArgumentException`。它语义上就是「该后端不支持这个 op」，
            // 必须映射成 OP_NOT_ALLOWED 让主控走降级路径，而不是当成 COMMAND_FAILED 弹错。
            code.contains("unknown operation") -> "OP_NOT_ALLOWED"
            // 电话层如实报出的权限不足：公开 API 后端抛 `permission_required`，
            // 特权后端抛 `SecurityException: permission_required: READ_CALL_LOG`，
            // 后者经包装后 code 只剩 `telephony_SecurityException`，因此还要看 message。
            // 语义都是「暂时读不到」→ UNAUTHORIZED，让主控回退到本地记录而不是弹错。
            code == "permission_required" || code.endsWith("_permission_required") ||
                detail.contains("permission_required") -> "UNAUTHORIZED"
            code == "invalid_request" || code == "invalid_arguments" || code.contains("invalid") -> "INVALID_FIELD"
            code == "hosting_off" || code == "activation_required" || code.startsWith("telephony_activation") -> "HANDLER_UNAVAILABLE"
            code == "rate_limited" -> "RATE_LIMITED"
            code == "call_not_found" || code.contains("call_not_found") -> "CALL_NOT_FOUND"
            code == "call_ended" -> "CALL_ENDED"
            code == "internal_error" || code.contains("internal") -> "INTERNAL"
            else -> "COMMAND_FAILED"
        }
    }

    // ------------------------------------------------------------ host events

    /**
     * 电话层 v1 事件 → Direct v3 事件。目前实时转发 call_state；新短信由
     * pollNewSmsIfDue 通过 history(afterId) 增量检测后发布 sms_received。
     */
    private fun handleTelephonyEvent(raw: String) {
        if (!running) return
        val event = runCatching { JSONObject(raw) }.getOrNull() ?: return
        when (event.optString("event")) {
            "call" -> {
                val data = event.optJSONObject("data") ?: return
                Log.i(TAG, "telephony call state=${data.optString("state")} phase=${data.optString("phase")} sub=${data.optString("subscriptionId")}")
                publishCallState(data)
            }
            "sms_status" -> publishSmsStatus(event.optJSONObject("data") ?: return)
            "media" -> {
                val data = event.optJSONObject("data") ?: return
                Log.i(TAG, "telephony media active=${data.optBoolean("active", false)} error=${clipUtf8(data.optString("error"), 120)}")
            }
            else -> {}
        }
    }

    /**
     * 短信回执 → 协议 sms_status。TelephonyCore 与公开 API 后端的回执都带
     * `{id: 发送requestId, part, parts, resultCode, deliveryStatus, phase}`；
     * 这里用发送 requestId 作为 smsId 关联键，主控按 requestId 找回本地待发记录。
     */
    private fun publishSmsStatus(data: JSONObject) {
        val requestId = data.optString("id").trim()
        if (!REQUEST_ID_RE.matches(requestId)) return
        val phase = data.optString("phase")
        val resultCode = data.optInt("resultCode", Int.MIN_VALUE)
        val deliveryStatus = data.optInt("deliveryStatus", -1)
        // Android: Activity.RESULT_OK = -1（部分实现回 0）；delivery report 0 = 成功。
        val status = when (phase) {
            "sent" -> if (resultCode == -1 || resultCode == 0) "sent" else "failed"
            "delivered" -> if (deliveryStatus == 0) "delivered" else "failed"
            else -> "unknown"
        }
        val args = JSONObject().apply {
            put("requestId", requestId)
            put("smsId", requestId)
            put("profileId", defaultProfileId)
            put("partIndex", data.optInt("part", 0).coerceIn(0, 255))
            put("status", status)
        }
        publishHostEvent("sms_status", null, args)
    }

    private fun publishCallState(data: JSONObject) {
        val hostState = data.optString("state")
        // 远程控制与通话互斥：通话一进入 ringing/offhook 就结束 :8444 远程会话。
        // HostScreenPump 会在下一次 poll 看到 active=false 后 remote_end 释放特权侧资源。
        if (hostState == "ringing" || hostState == "offhook") stopRemoteSession("call_active")
        val subId = if (data.has("subscriptionId") && !data.isNull("subscriptionId")) {
            data.optInt("subscriptionId", -1)
        } else {
            -1
        }
        val profileId = profileIdForSubscription(subId)
        val rawPeer = data.optString("number").trim()
        val peer = if (PEER_RE.matches(rawPeer)) rawPeer else ""
        val target = synchronized(callLock) {
            when (hostState) {
                "ringing" -> {
                    if (activeCallId == null) {
                        activeCallId = newCallId()
                        activeCallDirection = "incoming"
                        pendingDialCallId = null
                        activeCallId!! to "incoming"
                    } else if (activeCallDirection == "incoming") {
                        activeCallId!! to "incoming"
                    } else {
                        null
                    }
                }
                "offhook" -> {
                    var id = activeCallId
                    if (id == null && pendingDialCallId != null) {
                        id = pendingDialCallId
                        activeCallId = id
                        activeCallDirection = "outgoing"
                        pendingDialCallId = null
                    }
                    if (id != null) id to (activeCallDirection ?: "outgoing") else null
                }
                "idle" -> {
                    // 只结束已经进入 offhook 的通话。注册精确通话监听时系统可能先回
                    // 一条 idle；若此时把 pendingDialCallId 当成已结束，会把刚下发的
                    // 去电立刻误报为 ended，随后真正的 offhook 因无 activeCallId 被丢弃。
                    val id = activeCallId
                    if (id != null) {
                        val direction = activeCallDirection ?: "incoming"
                        activeCallId = null
                        activeCallDirection = null
                        pendingDialCallId = null
                        id to direction
                    } else {
                        null
                    }
                }
                else -> null
            }
        } ?: return
        val protoState = when (hostState) {
            "ringing" -> "ringing"
            "offhook" -> "active"
            "idle" -> "ended"
            else -> return
        }
        val args = JSONObject().apply {
            put("state", protoState)
            put("direction", target.second)
            put("profileId", profileId)
            if (peer.isNotEmpty()) put("peer", peer)
            if (protoState == "ended") put("reason", "ended")
        }
        publishHostEvent("call_state", target.first, args)
        if (protoState == "ended") {
            // 通话结束：关闭 Pion PeerConnection 与语音队列；TURN 服务保留给下一次通话。
            listenerHandle?.let { h ->
                val voiceStatus = runCatching { Gomobile.hostVoiceStatus(h) }.getOrNull()
                Log.i(TAG, "voice final status=$voiceStatus")
                runCatching { Gomobile.hostVoiceReleaseAll(h) }
            }
        }
    }

    /**
     * 增量轮询短信库：基线之后的每一条新 incoming 短信发布一次 sms_received。
     * 主控未连接时事件由 Go 的事件日志保留，但连接时的 snapshot 游标会跳过旧事件；
     * 重连后仍可通过 sms_history 拉回完整历史。公开 API / 特权两种后端均可用。
     */
    private fun pollNewSmsIfDue() {
        val now = SystemClock.elapsedRealtime()
        if (now - lastSmsPollAt < SMS_POLL_INTERVAL_MS) return
        lastSmsPollAt = now
        val tele = HostService.telephony() ?: return
        if (lastSmsId < 0L) {
            val latest = tele.request("history", mapOf("limit" to 1))
            val rows = latest.optJSONArray("messages")
            lastSmsId = if (rows != null && rows.length() > 0) {
                rows.optJSONObject(0)?.optLong("id", 0L) ?: 0L
            } else {
                0L
            }
            return
        }
        val page = tele.request("history", mapOf("limit" to 20, "afterId" to lastSmsId))
        val rows = page.optJSONArray("messages") ?: return
        var maxSeen = lastSmsId
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            val id = row.optLong("id", 0L)
            if (id <= lastSmsId) continue
            if (id > maxSeen) maxSeen = id
            val record = smsRowToRecord(row, incomingOnly = true) ?: continue
            val args = JSONObject().apply { put("message", record) }
            publishHostEvent("sms_received", null, args)
        }
        lastSmsId = maxSeen
    }

    // ------------------------------------------------------------ 测试通知

    /**
     * 被控端设置页「测试通知」：通过真实的 Direct v3 事件总线广播一条合成事件。
     *
     * 这不是在主控本地直接弹通知——事件会经 Go 的 host.Publish 广播给每一台
     * 已鉴权的主控，由主控侧走和真实短信/来电完全相同的处理与系统通知渠道。
     * 合成短信/来电使用 `test-` 前缀，主控端不会把它们写进真实收件箱或通话记录；
     * 测试来电不带接听/挂断动作，并会在响铃一段时间后自动结束。
     */
    @Synchronized
    fun publishTestNotification(kind: String): Map<String, Any?> {
        if (!running) {
            throw TailPhoneException("hosting_off", "请先开启远程托管，再发送测试通知。")
        }
        val now = System.currentTimeMillis()
        val profile = defaultProfileId.ifBlank { "sim1" }
        return when (kind) {
            "sms" -> {
                val smsId = "test-sms-$now"
                val record = JSONObject().apply {
                    put("smsId", smsId)
                    put("profileId", profile)
                    put("peer", "10086")
                    put("body", "TailPhone 测试短信通知：如果你在主控端看到这条横幅，说明新短信通知链路工作正常。")
                    put("timestampMs", now)
                    put("direction", "incoming")
                    put("status", "delivered")
                }
                val args = JSONObject().put("message", record)
                publishHostEventStrict("sms_received", null, args)
                linkedMapOf(
                    "ok" to true,
                    "kind" to kind,
                    "op" to "sms_received",
                    "eventId" to smsId,
                )
            }
            "call_ring" -> {
                val callId = "test-call-$now"
                publishTestRing(callId, profile)
                scheduleTestCallEnd(callId, TEST_RING_MS, missed = false)
                linkedMapOf(
                    "ok" to true,
                    "kind" to kind,
                    "op" to "call_state",
                    "eventId" to callId,
                    "autoEndMs" to TEST_RING_MS,
                )
            }
            "call_concurrent" -> {
                val first = "test-call-$now-a"
                val second = "test-call-$now-b"
                publishTestRing(first, profile)
                publishTestRing(second, profile)
                scheduleTestCallEnd(first, TEST_RING_MS, missed = false)
                scheduleTestCallEnd(second, TEST_RING_MS, missed = false)
                linkedMapOf(
                    "ok" to true,
                    "kind" to kind,
                    "op" to "call_state",
                    "eventIds" to listOf(first, second),
                    "autoEndMs" to TEST_RING_MS,
                )
            }
            "call_missed" -> {
                val callId = "test-missed-$now"
                publishTestRing(callId, profile)
                scheduleTestCallEnd(callId, TEST_MISSED_RING_MS, missed = true)
                linkedMapOf(
                    "ok" to true,
                    "kind" to kind,
                    "op" to "call_state",
                    "eventId" to callId,
                    "autoEndMs" to TEST_MISSED_RING_MS,
                )
            }
            "call_end" -> {
                val ended = endAllTestCalls()
                linkedMapOf("ok" to true, "kind" to kind, "ended" to ended)
            }
            else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "未知的测试通知类型：$kind")
        }
    }

    private fun publishTestRing(callId: String, profileId: String) {
        val args = JSONObject().apply {
            put("state", "ringing")
            put("direction", "incoming")
            put("profileId", profileId)
            put("peer", "10086")
        }
        publishHostEventStrict("call_state", callId, args)
        synchronized(testCallLock) { testCallIds.add(callId) }
    }

    private fun scheduleTestCallEnd(callId: String, delayMs: Long, missed: Boolean) {
        mainHandler.postDelayed({
            if (!running) return@postDelayed
            val stillActive = synchronized(testCallLock) { testCallIds.remove(callId) }
            if (!stillActive) return@postDelayed
            val args = JSONObject().apply {
                put("state", "ended")
                put("direction", "incoming")
                put("profileId", defaultProfileId.ifBlank { "sim1" })
                put("reason", if (missed) "missed" else "ended")
            }
            runCatching { publishHostEventStrict("call_state", callId, args) }
                .onFailure { Log.w(TAG, "test call end publish failed: ${it.javaClass.simpleName}") }
        }, delayMs)
    }

    private fun endAllTestCalls(): Int {
        val ids = synchronized(testCallLock) {
            val copy = testCallIds.toList()
            testCallIds.clear()
            copy
        }
        var ended = 0
        for (callId in ids) {
            val args = JSONObject().apply {
                put("state", "ended")
                put("direction", "incoming")
                put("profileId", defaultProfileId.ifBlank { "sim1" })
                put("reason", "ended")
            }
            runCatching { publishHostEventStrict("call_state", callId, args) }
                .onSuccess { ended++ }
                .onFailure { Log.w(TAG, "test call end publish failed: ${it.javaClass.simpleName}") }
        }
        return ended
    }

    private fun publishHostEventStrict(op: String, callId: String?, args: JSONObject): String {
        val handle = listenerHandle ?: throw TailPhoneException("hosting_off", "托管未运行，无法广播测试通知。")
        val payload = JSONObject().apply {
            put("op", op)
            if (!callId.isNullOrBlank()) put("callId", callId)
            put("args", args)
        }
        return Gomobile.publishHostEvent(handle, payload.toString())
    }

    private fun publishHostEvent(op: String, callId: String?, args: JSONObject) {
        try {
            publishHostEventStrict(op, callId, args)
        } catch (error: Throwable) {
            Log.w(TAG, "publishHostEvent $op failed: ${error.message}")
        }
    }

    private fun failed(code: String, message: String): String = JSONObject().apply {
        put("state", "failed")
        put("code", code)
        put("message", clipUtf8(message, 256))
    }.toString()

    private fun requireListener(): String = listenerHandle
        ?: throw TailPhoneException("control_plane_off", "控制面尚未启动，请先开启托管")

    /** 结束 Go 侧 :8444 远程会话；幂等，没有会话时无副作用。 */
    private fun stopRemoteSession(reason: String) {
        val handle = listenerHandle ?: return
        runCatching { Gomobile.hostScreenStop(handle, reason) }
    }

    companion object {
        private const val TAG = "HostControlPlane"
        private const val SMS_POLL_INTERVAL_MS = 2000L
        private const val TEST_RING_MS = 10_000L
        private const val TEST_MISSED_RING_MS = 3_000L
        private const val MAX_CLIENT_PERMISSIONS = 32
        private val MEDIA_CONTROL_OPS = setOf(
            "reserve", "offer", "candidate", "media_ready", "media_stats", "release",
        )
        private val PEER_RE = Regex("^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$")
        private val REQUEST_ID_RE = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{7,63}$")
        /** 权限名：小写字母开头，允许小写字母/数字/._-，最长 32。 */
        private val PERMISSION_RE = Regex("^[a-z][a-z0-9._-]{0,31}$")

        @Volatile
        private var instance: HostControlPlane? = null

        @JvmStatic
        fun get(context: Context): HostControlPlane {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: HostControlPlane(context.applicationContext).also { instance = it }
            }
        }
    }
}
