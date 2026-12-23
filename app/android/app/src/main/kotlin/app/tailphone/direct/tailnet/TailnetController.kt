package app.tailphone.direct.tailnet

import android.content.Context
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.service.ControllerForegroundService

/**
 * Tailnet 节点状态门面（普通进程）。
 *
 * 构造时经 [TailnetDrivers.resolve] 反射解析 [TailnetDriver]；驱动不可用时 driver=null：
 *  - getTailnetStatus 返回 state=unjoined、authUrl=null、nodeIp=null、bridgeAvailable=false，并明确说明 bridge_unavailable；
 *  - joinNetwork 持久化 nodeName 后抛出 bridge_unavailable（details 附带同一 status map）；
 *  - logoutTailnet 清除本地配置并返回 unjoined。
 * 绝不伪造 awaitAuthorization / awaitingApproval / online，也不预置任何 Auth Key。
 */
class TailnetController private constructor(context: Context) {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val driver: TailnetDriver? = TailnetDrivers.resolve()

    @Synchronized
    fun statusMap(refresh: Boolean = true): Map<String, Any?> {
        val nodeName = prefs.getString(KEY_NODE_NAME, "") ?: ""
        val activeDriver = driver
        if (activeDriver == null) {
            val status = TailnetStatus(
                state = TailnetState.UNJOINED,
                authUrl = null,
                nodeName = nodeName,
                nodeIp = null,
                message = BRIDGE_UNAVAILABLE_MESSAGE,
                bridgeAvailable = false,
            )
            save(status)
            return status.toMap()
        }
        return try {
            val status = if (refresh) activeDriver.status(nodeName) else loadPersisted(nodeName, activeDriver.id)
            // 身份保护等级/失败原因由驱动如实提供；这里显式透传，不做 runCatching 吞异常式的「美化」。
            val sanitized = status.copy(
                bridgeAvailable = true,
                driverId = activeDriver.id,
                identityProtection = activeDriver.identityProtection
                    ?: DeviceIdentityStore.PROTECTION_UNAVAILABLE,
                identityError = activeDriver.identityError,
                identityMigrationIncomplete = activeDriver.identityMigrationIncomplete,
            )
            save(sanitized)
            // nodeHandle 必须一并回传：进程重启后 Dart 侧只有拿到它才能重建控制面/媒体适配器，
            // 而且这条路径只 ensureNode + 读状态，不会像 join 那样触发交互式登录（那会强制
            // 生成新的 node key，导致已入网的节点每次启动都被要求重新授权）。
            sanitized.toMap() + ("nodeHandle" to activeDriver.nodeHandle)
        } catch (error: Throwable) {
            val failed = TailnetStatus(
                state = TailnetState.ERROR,
                authUrl = null,
                nodeName = nodeName,
                nodeIp = null,
                message = "Tailnet 状态查询失败：${error.message ?: error.javaClass.simpleName}",
                bridgeAvailable = true,
                driverId = activeDriver.id,
            )
            save(failed)
            failed.toMap()
        }
    }

    @Synchronized
    fun join(nodeNameRaw: String, authKey: String = ""): Map<String, Any?> {
        val nodeName = nodeNameRaw.trim()
        if (!NODE_NAME_PATTERN.matches(nodeName)) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "nodeName 需为 1–64 位字母、数字或 . _ -，且以字母或数字开头",
            )
        }
        val activeDriver = driver
        if (activeDriver == null) {
            // 保留用户期望的节点名，但绝不把状态伪造成等待授权或在线。
            val status = TailnetStatus(
                state = TailnetState.UNJOINED,
                authUrl = null,
                nodeName = nodeName,
                nodeIp = null,
                message = BRIDGE_UNAVAILABLE_MESSAGE,
                bridgeAvailable = false,
            )
            save(status)
            throw TailPhoneException(
                ErrorCodes.BRIDGE_UNAVAILABLE,
                BRIDGE_UNAVAILABLE_MESSAGE,
                status.toMap(),
            )
        }
        return try {
            val status = activeDriver.join(nodeName, authKey).copy(
                bridgeAvailable = true,
                driverId = activeDriver.id,
                // 入网后驱动必然已解析过设备身份，这里能拿到真实保护等级。
                identityProtection = activeDriver.identityProtection
                    ?: DeviceIdentityStore.PROTECTION_UNAVAILABLE,
                identityError = activeDriver.identityError,
                identityMigrationIncomplete = activeDriver.identityMigrationIncomplete,
            )
            save(status)
            notifyController()
            // nodeHandle 必须回传给 Dart：控制面、媒体适配器和状态轮询都靠它定位节点。
            status.toMap() + ("nodeHandle" to activeDriver.nodeHandle)
        } catch (error: TailPhoneException) {
            throw error
        } catch (error: Throwable) {
            val failed = TailnetStatus(
                state = TailnetState.ERROR,
                authUrl = null,
                nodeName = nodeName,
                nodeIp = null,
                message = "Tailnet 节点启动失败：${error.message ?: error.javaClass.simpleName}",
                bridgeAvailable = true,
                driverId = activeDriver.id,
            )
            save(failed)
            notifyController()
            failed.toMap()
        }
    }

    /** 确保完整 tsnet 节点存在（被控端托管 / 内置 tsnet 主控用）；会启动网络运行时。 */
    @Synchronized
    fun ensureLocalNode(nodeNameRaw: String): Map<String, Any?> {
        // 优先用已保存的节点名（加入 Tailnet 时写入），否则 tsnet 会用新 hostname
        // 重新注册 / 变 logged_out。空串不能直接落到 "tailphone-node"。
        val saved = prefs.getString(KEY_NODE_NAME, "") ?: ""
        val name = nodeNameRaw.trim().ifEmpty { saved.trim().ifEmpty { "tailphone-node" } }
        val activeDriver = driver
            ?: throw TailPhoneException(ErrorCodes.BRIDGE_UNAVAILABLE, BRIDGE_UNAVAILABLE_MESSAGE)
        val handle = activeDriver.ensureLocalNode(name)
            ?: throw TailPhoneException(ErrorCodes.BRIDGE_UNAVAILABLE, "未能创建本地节点身份")
        return linkedMapOf("ok" to true, "nodeHandle" to handle, "nodeName" to name)
    }

    /**
     * 只确保设备身份句柄存在，不启动 tsnet（系统 Tailscale / 局域网直连主控用）。
     * 避免未入网的完整节点在后台每 5 秒重试登录，造成持续耗电和流量。
     */
    @Synchronized
    fun ensureLocalIdentity(nodeNameRaw: String): Map<String, Any?> {
        val saved = prefs.getString(KEY_NODE_NAME, "") ?: ""
        val name = nodeNameRaw.trim().ifEmpty { saved.trim().ifEmpty { "tailphone-node" } }
        val activeDriver = driver
            ?: throw TailPhoneException(ErrorCodes.BRIDGE_UNAVAILABLE, BRIDGE_UNAVAILABLE_MESSAGE)
        val handle = activeDriver.ensureLocalIdentity(name)
            ?: throw TailPhoneException(ErrorCodes.BRIDGE_UNAVAILABLE, "未能创建设备身份")
        return linkedMapOf("ok" to true, "nodeHandle" to handle, "nodeName" to name)
    }

    @Synchronized
    fun logout(): Map<String, Any?> {
        val nodeName = prefs.getString(KEY_NODE_NAME, "") ?: ""
        val activeDriver = driver
        if (activeDriver != null) {
            return try {
                activeDriver.logout(nodeName)
                prefs.edit().clear().commit()
                val status = TailnetStatus(
                    state = TailnetState.UNJOINED,
                    authUrl = null,
                    nodeName = "",
                    nodeIp = null,
                    message = "已退出 Tailnet，本地节点登录状态已清理。",
                    bridgeAvailable = true,
                    driverId = activeDriver.id,
                )
                save(status)
                notifyController()
                status.toMap()
            } catch (error: Throwable) {
                val failed = TailnetStatus(
                    state = TailnetState.ERROR,
                    authUrl = null,
                    nodeName = nodeName,
                    nodeIp = null,
                    message = "退出 Tailnet 失败：${error.message ?: error.javaClass.simpleName}",
                    bridgeAvailable = true,
                    driverId = activeDriver.id,
                )
                save(failed)
                notifyController()
                failed.toMap()
            }
        }
        val cleared = prefs.edit().clear().commit()
        if (!cleared) throw TailPhoneException(ErrorCodes.PERSIST_FAILED, "Tailnet 本地配置清理失败")
        val status = TailnetStatus(
            state = TailnetState.UNJOINED,
            authUrl = null,
            nodeName = "",
            nodeIp = null,
            message = "已清除本地 Tailnet 配置；Tailnet 节点未启动，未连接任何节点。",
            bridgeAvailable = false,
        )
        notifyController()
        return status.toMap()
    }

    /** 给前台服务通知/诊断用的当前状态（不主动调用驱动）。 */
    @Synchronized
    fun currentState(): TailnetState {
        if (driver == null) return TailnetState.UNJOINED
        return TailnetState.fromWire(prefs.getString(KEY_STATE, null))
    }

    private fun save(status: TailnetStatus) {
        val editor = prefs.edit()
            .putString(KEY_STATE, status.state.wire)
            .putString(KEY_NODE_NAME, status.nodeName)
            .putLong(KEY_UPDATED_AT, System.currentTimeMillis())
        if (status.authUrl == null) editor.remove(KEY_AUTH_URL) else editor.putString(KEY_AUTH_URL, status.authUrl)
        if (status.nodeIp == null) editor.remove(KEY_NODE_IP) else editor.putString(KEY_NODE_IP, status.nodeIp)
        editor.putString(KEY_MESSAGE, status.message)
        editor.commit()
    }

    private fun loadPersisted(nodeName: String, driverId: String): TailnetStatus = TailnetStatus(
        state = TailnetState.fromWire(prefs.getString(KEY_STATE, null)),
        authUrl = prefs.getString(KEY_AUTH_URL, null),
        nodeName = nodeName,
        nodeIp = prefs.getString(KEY_NODE_IP, null),
        message = prefs.getString(KEY_MESSAGE, null) ?: "",
        bridgeAvailable = true,
        driverId = driverId,
        // 缓存路径不主动问驱动，避免在这里触发一次可能阻塞的节点启动；
        // statusMap 会用驱动当前值覆盖它。
        identityProtection = null,
        identityError = null,
        identityMigrationIncomplete = false,
    )

    private fun notifyController() {
        ControllerForegroundService.refreshNotification()
    }

    companion object {
        const val BRIDGE_UNAVAILABLE_MESSAGE =
            "bridge_unavailable：Tailnet 驱动不可用，节点未启动；当前仅保留本地配置，未连接任何节点。"
        private const val PREFS_NAME = "tailphone_tailnet"
        private const val KEY_STATE = "state"
        private const val KEY_NODE_NAME = "node_name"
        private const val KEY_AUTH_URL = "auth_url"
        private const val KEY_NODE_IP = "node_ip"
        private const val KEY_MESSAGE = "message"
        private const val KEY_UPDATED_AT = "updated_at"
        private val NODE_NAME_PATTERN = Regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

        @Volatile
        private var instance: TailnetController? = null

        @JvmStatic
        fun get(context: Context): TailnetController {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: TailnetController(context.applicationContext).also { instance = it }
            }
        }
    }
}
