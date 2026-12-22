package app.tailphone.direct.tailnet

import org.json.JSONObject

/**
 * 把 Go `NodeStatusSnapshot` JSON 映射到 Android 的稳定 TailnetStatus。
 * 不把 authUrl 当作在线证据：只有 `state=online` 且节点有 Tailnet IPv4 才进入 ONLINE。
 */
internal object TailbridgeStatusMapper {
    fun map(json: String, requestedNodeName: String): TailnetStatus {
        val obj = JSONObject(json)
        val rawState = obj.optString("state", "")
        val authUrl = obj.optString("authUrl", "").takeIf { it.isNotBlank() }
        val ipv4 = obj.optString("ipv4", "").takeIf { it.isNotBlank() }
        val hostname = obj.optString("hostname", "").ifBlank { requestedNodeName }
        val onlineFlag = obj.optBoolean("online", false)
        val health = obj.optJSONArray("health")

        val state = when {
            rawState == "online" && (onlineFlag || ipv4 != null) -> TailnetState.ONLINE
            rawState == "online" -> TailnetState.AWAITING_APPROVAL
            rawState == "awaiting_approval" || rawState == "starting" -> TailnetState.AWAITING_APPROVAL
            rawState == "error" -> TailnetState.ERROR
            authUrl != null -> TailnetState.AWAITING_AUTHORIZATION
            rawState == "closed" -> TailnetState.UNJOINED
            else -> TailnetState.UNJOINED
        }
        val message = when (state) {
            TailnetState.ONLINE -> "Tailnet 节点在线（tsnet），节点身份已持久化。"
            TailnetState.AWAITING_AUTHORIZATION -> "请在系统浏览器完成 Tailscale 登录授权，然后返回应用确认状态。"
            TailnetState.AWAITING_APPROVAL -> "节点正在连接 Tailnet，等待管理控制台批准或网络就绪。"
            TailnetState.ERROR -> {
                val firstHealth = if (health != null && health.length() > 0) health.optString(0, "") else ""
                if (firstHealth.isBlank()) "Tailnet 节点状态异常。" else "Tailnet 节点状态异常：$firstHealth"
            }
            TailnetState.UNJOINED -> "尚未加入 Tailnet。"
        }
        return TailnetStatus(
            state = state,
            authUrl = authUrl,
            nodeName = hostname.ifBlank { requestedNodeName },
            nodeIp = if (state == TailnetState.ONLINE) ipv4 else null,
            message = message,
            bridgeAvailable = true,
            driverId = "gomobile-tsnet",
        )
    }
}
