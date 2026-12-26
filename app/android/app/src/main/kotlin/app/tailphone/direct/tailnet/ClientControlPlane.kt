package app.tailphone.direct.tailnet

import android.util.Log
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.service.ControllerForegroundService
import app.tailphone.gomobile.Gomobile
import org.json.JSONArray
import org.json.JSONObject
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.ArrayDeque
import kotlin.math.roundToInt

/**
 * Client 控制面：经 tsnet 连接已配对的 Host，并把命令/事件以 JSON 交给 Flutter。
 *
 * - 连接建立与身份校验都在 Go 侧（WhoIs + Ed25519 + 配对公钥 + 挑战）；
 * - 本类只负责生命周期、请求编号与事件搬运，不解析业务语义；
 * - 私有密钥、TURN 凭据不经过 Dart。
 */
class ClientControlPlane private constructor() {

    private data class SavedConnectConfig(
        val nodeHandle: String,
        val hostId: String,
        val hostNodeId: String,
        val hostPublicKey: String?,
        val address: String,
        val lanOnly: Boolean,
    )

    private var connectionHandle: String? = null
    private var hostId: String = ""
    private var hostNodeId: String = ""
    private var sequence = 0L
    @Volatile
    private var connected = false
    private var lastError: String? = null
    private var localAddress: String = ""
    private var remoteAddress: String = ""
    private var pingSequence: Long = 0L
    /** ping 等待 pong 时从 Go 事件队列里顺带取出的其他事件，交给下一次 drainEvents。 */
    private val bufferedEvents = ArrayDeque<String>()
    /** 后台原生泵已经消费、待主控回前台后补交给 Dart 的事件（不含 closed）。 */
    private val backgroundReplay = ArrayDeque<String>()
    private var savedConnectConfig: SavedConnectConfig? = null

    @Synchronized
    fun connect(
        nodeHandle: String?,
        hostId: String,
        hostNodeId: String,
        hostPublicKey: String?,
        address: String,
        pairingToken: String?,
        permissions: List<String>?,
        lanOnly: Boolean,
    ): Map<String, Any?> {
        disconnectInternal(clearSaved = false, clearReplay = false)
        // 字段名必须与 Go 侧 connectConfig 完全一致：decodeBridgeConfig 用
        // unmarshalStrict，多一个或少一个字段都会直接失败。
        val config = JSONObject().apply {
            put("hostId", hostId)
            put("address", address)
            if (hostNodeId.isNotBlank()) put("expectedHostNodeId", hostNodeId)
            if (!hostPublicKey.isNullOrBlank()) put("expectedHostPublicKey", hostPublicKey)
            if (!pairingToken.isNullOrBlank()) put("pairingToken", pairingToken)
            // 注意：Go 的 connectControlConfig 用 unmarshalStrict 解析，多一个字段就报
            // INVALID_FIELD (permissions): unknown field "permissions"。
            // 权限不在连接参数里：主控申请的是默认权限集，被控端在批准配对时授予。
            if (lanOnly) put("lanOnly", true)
        }.toString()
        return try {
            // LAN 直连不依赖 tailnet 节点，nodeHandle 可以为空。
            val handle = Gomobile.connectControl(nodeHandle.orEmpty(), config)
            connectionHandle = handle
            this.hostId = hostId
            this.hostNodeId = hostNodeId
            connected = true
            lastError = null
            remoteAddress = address.substringBeforeLast(':')
            localAddress = localIpv4For(remoteAddress)
            bufferedEvents.clear()
            savedConnectConfig = SavedConnectConfig(
                nodeHandle = nodeHandle.orEmpty(),
                hostId = hostId,
                hostNodeId = hostNodeId,
                hostPublicKey = hostPublicKey,
                address = address,
                lanOnly = lanOnly,
            )
            ControllerForegroundService.refreshNotification()
            status()
        } catch (error: Throwable) {
            connected = false
            lastError = error.message ?: error.javaClass.simpleName
            Log.e(TAG, "connectControl failed", error)
            throw TailPhoneException("control_connect_failed", "无法连接到该被控手机：$lastError")
        }
    }

    @Synchronized
    fun disconnect(): Map<String, Any?> {
        savedConnectConfig = null
        return disconnectInternal(clearSaved = true, clearReplay = true)
    }

    private fun disconnectInternal(clearSaved: Boolean, clearReplay: Boolean): Map<String, Any?> {
        val handle = connectionHandle
        connectionHandle = null
        connected = false
        localAddress = ""
        remoteAddress = ""
        bufferedEvents.clear()
        if (clearSaved) savedConnectConfig = null
        if (clearReplay) backgroundReplay.clear()
        if (handle != null) {
            try {
                Gomobile.closeControl(handle)
            } catch (error: Throwable) {
                Log.w(TAG, "closeControl failed", error)
            }
        }
        ControllerForegroundService.refreshNotification()
        return status()
    }

    @Synchronized
    fun isConnected(): Boolean = connected && connectionHandle != null

    /** 后台断线时用最近一次连接参数重连；不涉及配对令牌，主控仍会重新认证。 */
    @Synchronized
    @JvmOverloads
    fun reconnectSaved(force: Boolean = false): Map<String, Any?> {
        // 后台心跳（ping）超时说明当前连接可能已经是半开/僵死状态：即使 connected
        // 标志还在，也必须丢掉旧 handle 重新握手，不能一直 poll 一个死连接。
        if (isConnected() && !force) return status()
        val cfg = savedConnectConfig
            ?: return linkedMapOf("ok" to false, "code" to "no_saved_connection")
        return try {
            connect(
                nodeHandle = cfg.nodeHandle,
                hostId = cfg.hostId,
                hostNodeId = cfg.hostNodeId,
                hostPublicKey = cfg.hostPublicKey,
                address = cfg.address,
                pairingToken = null,
                permissions = null,
                lanOnly = cfg.lanOnly,
            )
        } catch (error: Throwable) {
            linkedMapOf(
                "ok" to false,
                "code" to "reconnect_failed",
                "message" to (error.message ?: error.javaClass.simpleName),
            )
        }
    }

    @Synchronized
    fun status(): Map<String, Any?> = linkedMapOf(
        "ok" to true,
        "connected" to connected,
        "connection" to connectionHandle,
        "hostId" to hostId,
        "hostNodeId" to hostNodeId,
        "lastError" to lastError,
        "localAddress" to localAddress,
        "remoteAddress" to remoteAddress,
    )

    /**
     * 通过 Direct v3 的 ping/pong 测量应用层往返延迟（毫秒）。
     *
     * Go 会把 pong 当作普通控制事件放进队列；这里同步轮询并消费匹配的 pong，
     * 其他事件暂存后仍按顺序交给 drainEvents，不丢事件。这样不必等 Dart 的
     * 700ms 轮询周期，测得的是控制面实际往返时间。
     */
    @Synchronized
    fun ping(timeoutMs: Long = 1500L): Map<String, Any?> {
        val handle = connectionHandle
            ?: return linkedMapOf("ok" to false, "code" to "control_offline", "message" to "尚未连接到被控手机")
        if (!connected) {
            return linkedMapOf("ok" to false, "code" to "control_offline", "message" to "尚未连接到被控手机")
        }
        val nonce = "rtt-${++pingSequence}-${System.nanoTime()}"
        val envelope = JSONObject().apply {
            put("v", 3)
            put("hostId", hostId)
            put("op", "ping")
            put("args", JSONObject().put("nonce", nonce))
        }
        val started = System.nanoTime()
        return try {
            Gomobile.sendControlAndWait(handle, envelope.toString())
            val deadline = started + timeoutMs.coerceAtLeast(1L) * 1_000_000L
            while (System.nanoTime() < deadline) {
                val raw = Gomobile.pollEvents(handle, 64L)
                val array = if (raw.isBlank()) JSONArray() else JSONArray(raw)
                var gotEvents = false
                var rttMs: Int? = null
                for (index in 0 until array.length()) {
                    val event = array.optJSONObject(index) ?: continue
                    gotEvents = true
                    val data = event.optJSONObject("data")
                        ?: event.optString("data").takeIf { it.isNotBlank() }?.let { runCatching { JSONObject(it) }.getOrNull() }
                    if (data != null && data.optString("op") == "pong") {
                        val replyNonce = data.optJSONObject("args")?.optString("nonce").orEmpty()
                        if (replyNonce == nonce) {
                            if (rttMs == null) {
                                rttMs = ((System.nanoTime() - started) / 1_000_000.0).roundToInt().coerceAtLeast(1)
                            }
                            // 只消费匹配的 pong；同一批里排在 pong 后面的事件仍要入队，
                            // 不能像以前那样直接 return，否则恰好和心跳同批的短信/来电会丢。
                            continue
                        }
                    }
                    bufferedEvents.addLast(event.toString())
                }
                if (rttMs != null) return linkedMapOf("ok" to true, "rttMs" to rttMs)
                if (!gotEvents) Thread.sleep(4)
            }
            linkedMapOf("ok" to false, "code" to "ping_timeout", "message" to "被控端未在 ${timeoutMs}ms 内回应 ping")
        } catch (error: Throwable) {
            lastError = error.message ?: error.javaClass.simpleName
            linkedMapOf("ok" to false, "code" to "ping_failed", "message" to lastError)
        }
    }

    /**
     * 发送一条业务命令。读命令（status/profiles/sms_history）入队后立即返回
     * {"status":"queued"}，真正响应由 drainEvents 以 op=status/... 事件送回；
     * 副作用命令（sms_send/dial/answer/hangup）由 Go 等待 Host 的真实
     * result/error 后在 `response` 中返回，`ok` 因此只代表真实成功。
     * requestId 由调用方（Flutter）生成并复用，保证幂等。
     */
    @Synchronized
    fun send(
        op: String,
        requestId: String,
        argsJson: String,
        sessionId: String? = null,
        callId: String? = null,
        generation: Long? = null,
    ): Map<String, Any?> {
        val handle = connectionHandle
            ?: throw TailPhoneException("control_offline", "尚未连接到被控手机")
        val envelope = JSONObject().apply {
            put("v", 3)
            put("hostId", hostId)
            put("op", op)
            if (requestId.isNotBlank()) put("requestId", requestId)
            if (!sessionId.isNullOrBlank()) put("sessionId", sessionId)
            if (!callId.isNullOrBlank()) put("callId", callId)
            if (generation != null) put("generation", generation)
            put("args", if (argsJson.isBlank()) JSONObject() else JSONObject(argsJson))
        }
        val raw = try {
            Gomobile.sendControlAndWait(handle, envelope.toString())
        } catch (error: Throwable) {
            if (isConnectionClosedMessage(error.message)) {
                connected = false
                lastError = "control connection is closed"
                runCatching { ControllerForegroundService.refreshNotification() }
            }
            throw error
        }
        sequence++
        val response = runCatching { JSONObject(raw) }.getOrNull()
        val responseOp = response?.optString("op")
        val args = response?.optJSONObject("args")
        val state = args?.optString("state").orEmpty()
        val code = args?.optString("code").orEmpty()
        val message = args?.optString("message").orEmpty()
        val ok = when (responseOp) {
            "error" -> false
            "result" -> state == "succeeded"
            else -> true // queued acknowledgement for read/event commands
        }
        Log.i(TAG, "send op=$op requestId=$requestId reply=${responseOp ?: "queued"} state=$state code=$code")
        return linkedMapOf(
            "ok" to ok,
            "seq" to sequence,
            "response" to raw,
            "op" to responseOp,
            "state" to state,
            "code" to code,
            "message" to message,
        )
    }

    /** 取出待处理的 Host 事件（快照、呼叫状态、新短信、回执等）。 */
    @Synchronized
    fun drainEvents(limit: Int = 32): Map<String, Any?> {
        val handle = connectionHandle ?: return linkedMapOf("ok" to true, "events" to emptyList<Any?>())
        val events = ArrayList<String>(limit)
        while (events.size < limit && backgroundReplay.isNotEmpty()) {
            events.add(backgroundReplay.removeFirst())
        }
        while (events.size < limit && bufferedEvents.isNotEmpty()) {
            events.add(bufferedEvents.removeFirst())
        }
        if (events.size < limit) {
            val raw = Gomobile.pollEvents(handle, (limit - events.size).toLong())
            val array = if (raw.isBlank()) JSONArray() else JSONArray(raw)
            for (index in 0 until array.length()) {
                array.optJSONObject(index)?.let { events.add(it.toString()) }
            }
        }
        events.forEach(::markClosedIfNeeded)
        return linkedMapOf("ok" to true, "events" to events)
    }

    /** 后台原生事件泵使用：消费事件、保留一份给 Dart 回前台补放；closed 由原生重连处理。 */
    @Synchronized
    fun drainEventsForBackground(limit: Int = 64): Map<String, Any?> {
        val handle = connectionHandle
            ?: return linkedMapOf("ok" to true, "events" to emptyList<Any?>())
        val events = ArrayList<String>(limit)
        while (events.size < limit && bufferedEvents.isNotEmpty()) {
            val raw = bufferedEvents.removeFirst()
            events.add(raw)
            rememberBackgroundEvent(raw)
        }
        if (events.size < limit) {
            val raw = Gomobile.pollEvents(handle, (limit - events.size).toLong())
            val array = if (raw.isBlank()) JSONArray() else JSONArray(raw)
            for (index in 0 until array.length()) {
                val event = array.optJSONObject(index) ?: continue
                val text = event.toString()
                events.add(text)
                rememberBackgroundEvent(text)
            }
        }
        events.forEach(::markClosedIfNeeded)
        return linkedMapOf("ok" to true, "events" to events)
    }

    private fun markClosedIfNeeded(raw: String) {
        val event = runCatching { JSONObject(raw) }.getOrNull() ?: return
        if (event.optString("type") != "closed") return
        val conn = event.optString("conn")
        if (conn.isEmpty() || conn == connectionHandle) {
            connected = false
            lastError = "control connection is closed"
        }
    }

    private fun isConnectionClosedMessage(message: String?): Boolean {
        val text = message.orEmpty()
        return text.contains("SESSION_CLOSED") || text.contains("control connection is closed") || text.contains("control connection closed")
    }

    private fun rememberBackgroundEvent(raw: String) {
        val type = runCatching { JSONObject(raw).optString("type") }.getOrDefault("")
        if (type == "closed") return
        backgroundReplay.addLast(raw)
        while (backgroundReplay.size > 512) backgroundReplay.removeFirst()
    }

    private fun localIpv4For(remoteHost: String): String {
        val candidates = ArrayList<Inet4Address>()
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces()
            while (interfaces.hasMoreElements()) {
                val iface = interfaces.nextElement()
                if (!iface.isUp || iface.isLoopback) continue
                val addresses = iface.inetAddresses
                while (addresses.hasMoreElements()) {
                    val address = addresses.nextElement()
                    if (address is Inet4Address && !address.isLoopbackAddress && !address.isLinkLocalAddress) {
                        candidates.add(address)
                    }
                }
            }
        } catch (_: Throwable) {
        }
        val remote = remoteHost.trim()
        if (isTailnetIpv4(remote)) {
            candidates.firstOrNull { isTailnetIpv4(it.hostAddress.orEmpty()) }?.let { return it.hostAddress.orEmpty() }
        }
        val remotePrefix = remote.substringBeforeLast('.', "")
        if (remotePrefix.isNotEmpty()) {
            candidates.firstOrNull { it.hostAddress.orEmpty().substringBeforeLast('.', "") == remotePrefix }
                ?.let { return it.hostAddress.orEmpty() }
        }
        return candidates.firstOrNull { it.isSiteLocalAddress }?.hostAddress
            ?: candidates.firstOrNull()?.hostAddress.orEmpty()
    }

    private fun isTailnetIpv4(ip: String): Boolean {
        val parts = ip.split('.')
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        return first == 100 && second in 64..127
    }

    companion object {
        private const val TAG = "ClientControlPlane"

        @Volatile
        private var instance: ClientControlPlane? = null

        @JvmStatic
        fun get(): ClientControlPlane {
            instance?.let { return it }
            return synchronized(this) {
                instance ?: ClientControlPlane().also { instance = it }
            }
        }
    }
}
