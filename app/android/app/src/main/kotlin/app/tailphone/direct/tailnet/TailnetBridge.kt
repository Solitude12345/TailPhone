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
    /**
     * 设备身份 seed 的保护等级：
     *  - `"keystore"`：Android Keystore AES-GCM 保护；
     *  - `"software-file"`：Keystore 不可用时的显式降级（应用私有目录 0600 文件）；
     *  - `"unavailable"`：身份尚不存在或无法判定（**不是**「未知」的同义词，界面应提示不可用）；
     *  - null：驱动不可用，根本没有本地身份。
     */
    val identityProtection: String? = null,
    /**
     * 身份子系统的失败原因（身份损坏、Keystore 失效、迁移未完成等）。
     * 与 [identityProtection] 同时上报：只报 `"unavailable"` 而不给原因会让现场无法排查。
     * 只含异常类名与固定文案，**不含 seed/密钥/路径外的敏感信息**。
     */
    val identityError: String? = null,
    /** 旧明文身份文件删除失败（迁移不完整），磁盘上仍残留一份明文身份。 */
    val identityMigrationIncomplete: Boolean = false,
) {
    fun toMap(): Map<String, Any?> = linkedMapOf(
        "state" to state.wire,
        "authUrl" to authUrl,
        "nodeName" to nodeName,
        "nodeIp" to nodeIp,
        "message" to message,
        "bridgeAvailable" to bridgeAvailable,
        "driver" to driverId,
        "identityProtection" to identityProtection,
        "identityError" to identityError,
        "identityMigrationIncomplete" to identityMigrationIncomplete,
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

    /**
     * 设备身份 seed 的保护等级（`"keystore"` / `"software-file"` / `"unavailable"`）。
     *
     * 实现约束：
     *  - **不得有副作用**——状态查询不能顺手创建新身份；
     *  - 必须如实返回，不得把「身份损坏/不可用」美化成一个真实等级；
     *  - 无法判定时返回 `"unavailable"`，具体原因通过 [identityError] 上报。
     */
    val identityProtection: String?
        get() = null

    /** 身份子系统的失败原因（可为 null）。同样不得有副作用。 */
    val identityError: String?
        get() = null

    /** 旧明文身份文件是否残留（迁移不完整）。 */
    val identityMigrationIncomplete: Boolean
        get() = false

    /** 查询节点当前状态；必须真实反映驱动内部状态。 */
    fun status(nodeName: String): TailnetStatus

    /** 启动/加入节点；返回首个真实状态（通常 awaitingAuthorization + authUrl）。 */
    fun join(nodeName: String, authKey: String = ""): TailnetStatus

    /** 当前 tsnet 节点句柄；Dart 侧 getTailnetStatus / 控制面 / 媒体都用它定位节点。 */
    val nodeHandle: String?

    /** 确保完整 tsnet 节点句柄存在（被控端托管 / 内置 tsnet 主控用）；会启动网络运行时。 */
    fun ensureLocalNode(nodeName: String): String? = nodeHandle

    /**
     * 只创建身份句柄，不启动 tsnet 网络运行时。主控在「系统 Tailscale / 局域网直连」
     * 模式下握手只需要设备身份；默认实现退回 [ensureLocalNode] 以兼容旧驱动。
     */
    fun ensureLocalIdentity(nodeName: String): String? = ensureLocalNode(nodeName)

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
