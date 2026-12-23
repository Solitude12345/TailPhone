package app.tailphone.direct.tailnet

import app.tailphone.direct.TailPhoneApplication
import app.tailphone.gomobile.Gomobile
import java.io.File

/**
 * Android 侧对 `mobile/tailbridge` gomobile AAR 的适配。
 *
 * - 只在普通进程由 [TailnetDrivers.resolve] 反射创建；不会进入 :privileged。
 * - 节点状态目录使用 noBackupFilesDir/tailnet，不参与自动备份；Auth Key 不经过 Kotlin/Dart/SharedPreferences。
 * - 设备身份 seed 由 [DeviceIdentityStore] 管理：Android Keystore（AES-256-GCM）加密后存
 *   SharedPreferences，旧明文 `preview-identity.seed` 会在首次运行时迁移并删除；
 *   节点用 `Gomobile.startNodeWithSeed*` 启动，**Go 侧不再写任何 seed 文件**。
 *   保护等级（`keystore` / `software-file` / `unavailable`）通过 [identityProtection] 如实上报，
 *   失败原因通过 [identityError] 一并带出（不再把故障吞成 null 让界面显示「未知」）。
 * - 调用由 TailnetController 同步串行化；MethodChannel 在专用后台线程上执行这些可能阻塞的操作。
 */
class TailbridgeDriver : TailnetDriver {
    override val id: String = "gomobile-tsnet"

    /** 首次需要启动节点时创建；身份状态查询会**惰性**创建它，但不会因此生成身份。 */
    @Volatile
    private var identityStoreRef: DeviceIdentityStore? = null

    /**
     * 身份保护等级。**不做 `runCatching{}.getOrNull()`**：那会把「身份损坏/Keystore 失效」
     * 静默压成 null，界面显示「未知」，而真实情况是身份不可用、节点根本起不来。
     * 这里显式三态：`keystore` / `software-file` / `unavailable`。
     * 未解析时走只读探测（[DeviceIdentityStore.peekProtection]），不会创建身份。
     */
    override val identityProtection: String?
        get() = identityStore()?.let { store ->
            try {
                store.protection()
            } catch (_: Throwable) {
                DeviceIdentityStore.PROTECTION_UNAVAILABLE
            }
        }

    /** 身份子系统的失败原因（供诊断），不含 seed/密钥。 */
    override val identityError: String?
        get() = identityStore()?.let { store ->
            try {
                // protection() 在损坏/Keystore 失效时会抛异常；这里只把异常消息/类型带出。
                store.protection()
                // 未解析身份时（例如旧明文还没迁移）也要给出可读原因，而不是 null。
                store.peekError()
            } catch (error: Throwable) {
                error.message ?: error.javaClass.simpleName
            }
        }

    override val identityMigrationIncomplete: Boolean
        get() = identityStore()?.let { store ->
            try {
                store.migrationIncomplete()
            } catch (_: Throwable) {
                false
            }
        } ?: false

    /**
     * 惰性拿到（必要时创建）身份存储对象。
     *
     * 只创建对象、不解析 seed：`DeviceIdentityStore` 的构造与 `protection()` 都是只读的，
     * 因此 `getTailnetStatus` 不会因为一次诊断查询就在 Tailnet 里注册出一台新设备。
     */
    private fun identityStore(): DeviceIdentityStore? {
        identityStoreRef?.let { return it }
        val context = TailPhoneApplication.appContext() ?: return null
        val stateDir = File(context.noBackupFilesDir, "tailnet")
        val store = DeviceIdentityStore(context, stateDir)
        identityStoreRef = store
        return store
    }

    override var nodeHandle: String? = null
        private set
    /** 仅持有设备身份的轻量 handle：不启动 tsnet，供局域网 / 系统 Tailscale 握手使用。 */
    private var identityHandle: String? = null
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
        val handle = nodeHandle
        nodeHandle = null
        currentNodeName = ""
        if (handle != null) {
            try {
                Gomobile.closeNode(handle)
            } catch (_: Throwable) {
            }
        }
        val identity = identityHandle
        identityHandle = null
        if (identity != null && identity != handle) {
            try {
                Gomobile.closeNode(identity)
            } catch (_: Throwable) {
            }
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

    /**
     * 只创建“身份句柄”，不启动 tsnet。局域网 / 系统 Tailscale 主控只需要
     * 设备公钥和签名能力；启动未入网的完整 tsnet 节点会持续重试登录，耗电耗流量。
     */
    @Synchronized
    override fun ensureLocalIdentity(nodeName: String): String? {
        nodeHandle?.let { return it }
        identityHandle?.let { return it }
        return try {
            val context = TailPhoneApplication.appContext()
                ?: throw IllegalStateException("TailPhoneApplication 尚未初始化，无法读取设备身份")
            val stateDir = File(context.noBackupFilesDir, "tailnet")
            if (!stateDir.exists() && !stateDir.mkdirs()) {
                throw IllegalStateException("无法创建私有 Tailnet 状态目录")
            }
            val name = nodeName.trim().ifBlank { "tailphone-node" }
            val store = identityStore()
                ?: throw IllegalStateException("TailPhoneApplication 尚未初始化，无法读取设备身份")
            val handle = Gomobile.createLocalIdentityWithSeed(stateDir.absolutePath, name, store.seedBase64())
            identityHandle = handle
            handle
        } catch (error: Throwable) {
            android.util.Log.w("TailPhoneTsnet", "ensureLocalIdentity failed: ${error.javaClass.simpleName}: ${error.message}")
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
        // 设备身份 seed 由 Keystore 保护的存储提供；Go 侧只用它派生根密钥，不再落盘。
        // 这里（真正启动节点时）才解析 seed：损坏/Keystore 失效会抛异常并中止启动，绝不换身份。
        val store = identityStore()
            ?: throw IllegalStateException("TailPhoneApplication 尚未初始化，无法读取设备身份")
        val seed = store.seedBase64()
        val handle = if (authKey.isBlank()) {
            Gomobile.startNodeWithSeed(stateDir.absolutePath, name, seed)
        } else {
            Gomobile.startNodeWithSeedAndAuthKey(stateDir.absolutePath, name, seed, authKey)
        }
        nodeHandle = handle
        currentNodeName = name
        return handle
    }
}
