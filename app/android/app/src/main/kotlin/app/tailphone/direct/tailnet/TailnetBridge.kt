package app.tailphone.direct.tailnet

/** 与 Dart TailnetPhase 对齐的稳定状态枚举。 */
enum class TailnetState(val wire: String) {
    UNJOINED("unjoined"),
    AWAITING_AUTHORIZATION("awaitingAuthorization"),
    AWAITING_APPROVAL("awaitingApproval"),
    ONLINE("online"),
    ERROR("error");

    companion object {
        fun fromWire(value: String?): TailnetState = entries.firstOrNull { it.wire == value } ?: UNJOINED
    }
}

/** getTailnetStatus / joinNetwork / logoutTailnet 的统一返回结构（可 JSON 序列化）。 */
data class TailnetStatus(
    val state: TailnetState,
    val authUrl: String?,
    val nodeName: String,
    val nodeIp: String?,
    val message: String,
    val bridgeAvailable: Boolean,
    val driverId: String? = null,
) {
    fun toMap(): Map<String, Any?> = linkedMapOf(
        "state" to state.wire,
        "authUrl" to authUrl,
        "nodeName" to nodeName,
        "nodeIp" to nodeIp,
        "message" to message,
        "bridgeAvailable" to bridgeAvailable,
        "driver" to driverId,
    )
}

/**
 * 可插拔的 Tailnet 驱动接口。Go tsnet（mobile/tailbridge AAR）由 gomobile 适配类实现本接口：
 * 在 `app.tailphone.direct.tailnet.TailbridgeDriver` 提供 public 无参构造即可被自动发现。
 *
 * 约束：
 *  - 驱动运行在普通进程 app.tailphone.direct，绝不运行在 :privileged。
 *  - 私钥/Auth Key 不进入 Dart，也不由本层写入 SharedPreferences；持久化节点目录由驱动自己管理（应用私有、不备份）。
 *  - 未接入驱动时本层只报告 UNJOINED + bridge_unavailable，绝不伪造 awaitingAuthorization/online。
 */
interface TailnetDriver {
    val id: String

    /** 查询节点当前状态；必须真实反映驱动内部状态。 */
    fun status(nodeName: String): TailnetStatus

    /** 启动/加入节点；返回首个真实状态（通常 awaitingAuthorization + authUrl）。 */
    fun join(nodeName: String, authKey: String = ""): TailnetStatus

    /** 当前 tsnet 节点句柄；Dart 侧 getTailnetStatus / 控制面 / 媒体都用它定位节点。 */
    val nodeHandle: String?

    /**
     * 只确保本地存在一个节点句柄（= 设备身份），**不触发入网/登录**。
     *
     * 「系统 Tailnet 直连」与「局域网直连」都不要求主控 App 自己入网，但握手要用
     * 设备公钥派生 LANNodeID 并签名，所以仍然需要一个节点实例。
     */
    fun ensureLocalNode(nodeName: String): String? = nodeHandle

    /** 注销节点并清理节点登录状态。 */
    fun logout(nodeName: String): TailnetStatus

    fun close() {}
}

object TailnetDrivers {
    /** AAR 胶水层的约定类名。未找到时返回 null（明确 unavailable）。 */
    const val DEFAULT_DRIVER_CLASS = "app.tailphone.direct.tailnet.TailbridgeDriver"

    fun resolve(): TailnetDriver? {
        return try {
            val type = Class.forName(DEFAULT_DRIVER_CLASS)
            val instance = type.getDeclaredConstructor().newInstance()
            instance as? TailnetDriver
        } catch (_: ClassNotFoundException) {
            null
        } catch (_: NoClassDefFoundError) {
            null
        } catch (_: Throwable) {
            null
        }
    }
}
