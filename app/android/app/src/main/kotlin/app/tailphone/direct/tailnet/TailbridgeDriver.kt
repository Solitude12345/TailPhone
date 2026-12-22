package app.tailphone.direct.tailnet

import app.tailphone.direct.TailPhoneApplication
import app.tailphone.gomobile.Gomobile
import java.io.File

/**
 * Android 侧对 `mobile/tailbridge` gomobile AAR 的适配。
 *
 * - 只在普通进程由 [TailnetDrivers.resolve] 反射创建；不会进入 :privileged。
 * - 节点状态目录使用 noBackupFilesDir/tailnet，不参与自动备份；Auth Key 不经过 Kotlin/Dart/SharedPreferences。
 * - 当前使用 AAR 的持久化 Ed25519 软件设备身份（文件 0600，位于应用私有目录）。
 *   AAR 已提供 `Signer` 接口用于后续 Android Keystore 实现，但本机尚无硬件密钥适配，不能宣称已启用 StrongBox/Keystore。
 * - 调用由 TailnetController 同步串行化；MethodChannel 在专用后台线程上执行这些可能阻塞的操作。
 */
class TailbridgeDriver : TailnetDriver {
    override val id: String = "gomobile-tsnet"

    override var nodeHandle: String? = null
        private set
    private var currentNodeName: String = ""

    @Synchronized
    override fun status(nodeName: String): TailnetStatus {
        val requested = nodeName.trim()
        if (nodeHandle == null && requested.isEmpty()) {
            return TailnetStatus(
                state = TailnetState.UNJOINED,
                authUrl = null,
                nodeName = "",
                nodeIp = null,
                message = "尚未加入 Tailnet。",
                bridgeAvailable = true,
                driverId = id,
            )
        }
        val handle = ensureNode(requested)
        return TailbridgeStatusMapper.map(Gomobile.nodeStatus(handle), requested.ifBlank { currentNodeName })
    }

    @Synchronized
    override fun join(nodeName: String, authKey: String): TailnetStatus {
        val requested = nodeName.trim()
        // 用户在设置里填了 auth key：已存在的节点必须重建，否则 tsnet 会沿用
        // 旧的未授权身份（AuthKey 只在首次创建节点时生效），表现为"填了也没反应"。
        if (authKey.isNotBlank() && nodeHandle != null) {
            val current = runCatching { TailbridgeStatusMapper.map(Gomobile.nodeStatus(nodeHandle!!), requested) }
                .getOrNull()
            if (current?.state != TailnetState.ONLINE) {
                runCatching { Gomobile.closeNode(nodeHandle!!) }
                nodeHandle = null
            }
        }
        val handle = ensureNode(requested, authKey)
        val raw = Gomobile.joinNetwork(handle)
        // 诊断用：把 Go 返回的原始状态打进 logcat，排查"卡在申请中"这类问题。
        android.util.Log.i("TailPhoneTsnet", "join raw=$raw authKey=${if (authKey.isBlank()) "none" else "set"}")
        return TailbridgeStatusMapper.map(raw, requested)
    }

    @Synchronized
    override fun logout(nodeName: String): TailnetStatus {
        val handle = nodeHandle
        if (handle != null) {
            try {
                Gomobile.logoutNode(handle)
            } catch (_: Throwable) {
                // 即使上游注销失败，也关闭本地节点，避免继续使用旧会话。
            }
            try {
                Gomobile.closeNode(handle)
            } catch (_: Throwable) {
            }
            nodeHandle = null
            currentNodeName = ""
        }
        return TailnetStatus(
            state = TailnetState.UNJOINED,
            authUrl = null,
            nodeName = nodeName.trim(),
            nodeIp = null,
            message = "已退出 Tailnet，本地节点登录状态已清理。",
            bridgeAvailable = true,
            driverId = id,
        )
    }

    @Synchronized
    override fun close() {
        val handle = nodeHandle ?: return
        nodeHandle = null
        currentNodeName = ""
        try {
            Gomobile.closeNode(handle)
        } catch (_: Throwable) {
        }
    }

    /** 网络变化后让 tsnet 重新枚举网卡；未启动节点时是安全 no-op。 */
    @Synchronized
    fun refreshNetwork() {
        val handle = nodeHandle ?: return
        Gomobile.refreshNodeNetwork(handle)
    }

    /**
     * 只确保本地节点实例存在（拿设备身份），不调用 joinNetwork、不触发登录或浏览器跳转。
     * 供「系统 Tailnet 直连 / 局域网直连」使用：主控不必自己入网。
     */
    @Synchronized
    override fun ensureLocalNode(nodeName: String): String? {
        nodeHandle?.let { return it }
        return try {
            ensureNode(nodeName.trim())
        } catch (error: Throwable) {
            android.util.Log.w("TailPhoneTsnet", "ensureLocalNode failed: ${error.javaClass.simpleName}: ${error.message}")
            null
        }
    }

    private fun ensureNode(requested: String, authKey: String = ""): String {
        nodeHandle?.let { return it }
        val context = TailPhoneApplication.appContext()
            ?: throw IllegalStateException("TailPhoneApplication 尚未初始化，无法启动 tsnet 节点")
        val stateDir = File(context.noBackupFilesDir, "tailnet")
        if (!stateDir.exists() && !stateDir.mkdirs()) {
            throw IllegalStateException("无法创建私有 Tailnet 状态目录")
        }
        val name = requested.ifBlank { currentNodeName.ifBlank { "tailphone-node" } }
        // 用户自填的 auth key 只在这里交给 tsnet；留空则走浏览器交互登录。
        val handle = if (authKey.isBlank()) {
            Gomobile.startNode(stateDir.absolutePath, name)
        } else {
            Gomobile.startNodeWithAuthKey(stateDir.absolutePath, name, authKey)
        }
        nodeHandle = handle
        currentNodeName = name
        return handle
    }
}
