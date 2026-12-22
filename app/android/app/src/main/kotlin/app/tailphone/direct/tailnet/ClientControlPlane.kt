package app.tailphone.direct.tailnet

import android.util.Log
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.gomobile.Gomobile
import org.json.JSONArray
import org.json.JSONObject

/**
 * Client 控制面：经 tsnet 连接已配对的 Host，并把命令/事件以 JSON 交给 Flutter。
 *
 * - 连接建立与身份校验都在 Go 侧（WhoIs + Ed25519 + 配对公钥 + 挑战）；
 * - 本类只负责生命周期、请求编号与事件搬运，不解析业务语义；
 * - 私有密钥、TURN 凭据不经过 Dart。
 */
class ClientControlPlane private constructor() {

    private var connectionHandle: String? = null
    private var hostId: String = ""
    private var hostNodeId: String = ""
    private var sequence = 0L
    @Volatile
    private var connected = false
    private var lastError: String? = null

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
        disconnect()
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
        val handle = connectionHandle
        connectionHandle = null
        connected = false
        if (handle != null) {
            try {
                Gomobile.closeControl(handle)
            } catch (error: Throwable) {
                Log.w(TAG, "closeControl failed", error)
            }
        }
        return status()
    }

    @Synchronized
    fun status(): Map<String, Any?> = linkedMapOf(
        "ok" to true,
        "connected" to connected,
        "connection" to connectionHandle,
        "hostId" to hostId,
        "hostNodeId" to hostNodeId,
        "lastError" to lastError,
    )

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
        val raw = Gomobile.sendControlAndWait(handle, envelope.toString())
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
        val raw = Gomobile.pollEvents(handle, limit.toLong())
        val array = if (raw.isBlank()) JSONArray() else JSONArray(raw)
        val events = ArrayList<String>(array.length())
        for (index in 0 until array.length()) {
            array.optJSONObject(index)?.let { events.add(it.toString()) }
        }
        return linkedMapOf("ok" to true, "events" to events)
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
