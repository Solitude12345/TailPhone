package app.tailphone.direct.role

import android.app.Application
import android.content.Context
import android.content.Intent
import android.util.Log
import app.tailphone.direct.BuildConfig
import app.tailphone.direct.activation.Activation
import app.tailphone.direct.audio.CallAudioRouter
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.host.BridgeProvider
import app.tailphone.direct.host.TelephonyBridgeController
import app.tailphone.direct.notify.CallNotificationManager
import app.tailphone.direct.notify.NotificationHistoryStore
import app.tailphone.direct.host.HostControlPlane
import app.tailphone.direct.privilege.RootActivationChannel
import app.tailphone.direct.service.ControllerForegroundService
import app.tailphone.direct.tailnet.TailnetController
import app.tailphone.direct.service.HostService

/**
 * 普通进程 app.tailphone.direct 内的唯一角色协调者。所有公开方法同步且可重入（@Synchronized）。
 *
 * 角色隔离铁律：
 *  1. role == CLIENT：只允许 ControllerForegroundService；HostService 绝不启动，HostService 的 onStartCommand
 *     还会用 DeviceRoleGuard 再校验 role==HOST + generation，任何绕过入口的启动都会被拒绝。
 *  2. role == HOST：不启动 ControllerForegroundService；HostService 仅在显式 setHosting(true) 且
 *     activation==ACTIVE 时启动；不在启动时自动恢复托管。
 *  3. role == null：两个前台服务都不运行，通知清空，特权桥停用。
 *  4. 任何角色切换/恢复/开机都会递增 generation，旧服务 Intent、旧通知动作、旧 Binder 回调全部失效。
 */
class RoleManager private constructor(context: Context) {
    private val app: Context = context.applicationContext
    private val store = RoleStore(app)

    /** 进程启动时从落盘读到的「用户开着托管」意图（initializeLocked 的恢复流程会清掉并覆盖它，先存一份供 onBoot 用）。 */
    private var persistedHostingWanted = false

    @Volatile
    private var state: RoleState = RoleState()

    @Volatile
    private var initialized: Boolean = false

    /**
     * 初始化重入守卫。
     *
     * `ensureInitialized()` 的恢复分支会调用 `BridgeProvider.deactivateDirect(app)`，
     * 而它会回头调用 `RoleManager.currentGeneration()` → `ensureInitialized()`。
     * 由于 `initialized` 要到整个流程末尾才置位，没有这个守卫就会无限递归，
     * 最终栈溢出并把进程打崩（logcat 里能看到 `ensureInitialized → deactivateDirect →
     * deactivate → currentGeneration → ensureInitialized` 反复重复的栈）。
     */
    @Volatile
    private var initializing: Boolean = false

    @Volatile
    private var lastRecovery: String? = null

    @Volatile
    private var lastServiceError: String? = null

    @Volatile
    private var lastBootAt: Long? = null

    // ------------------------------------------------------------------ lifecycle

    @Synchronized
    fun ensureInitialized() {
        if (initialized) return
        if (initializing) return
        initializing = true
        try {
            initializeLocked()
        } finally {
            initializing = false
        }
    }

    @Synchronized
    private fun initializeLocked() {
        if (initialized) return
        val persisted = store.load()
        persistedHostingWanted = persisted.role == Role.HOST && persisted.hostingRequested
        val restored = RoleStateMachine.restore(
            persistedRole = persisted.role,
            persistedHostingRequested = persisted.hostingRequested,
            persistedSwitchState = persisted.switchState,
            persistedPendingRole = persisted.pendingRole,
            persistedGeneration = persisted.generation,
            runtimeDirty = persisted.runtimeDirty,
        )
        state = restored.state
        lastRecovery = null
        try {
            store.save(state, runtimeDirty = restored.needsRecovery || state.switchState != SwitchState.IDLE)
        } catch (error: Throwable) {
            lastServiceError = error.message
        }
        if (restored.needsRecovery) {
            // 先进入 recovering：停掉任何遗留服务/通知/特权桥，再回到 idle。托管保持关闭，等待用户显式操作。
            val cleanupError = runCatching {
                HostService.stopNow(app, "进程恢复：停止旧托管", destroyRemote = persisted.role == Role.HOST || persisted.pendingRole == Role.HOST)
                ControllerForegroundService.stopNow(app)
                if (persisted.role == Role.HOST || persisted.pendingRole == Role.HOST) {
                    BridgeProvider.deactivateDirect(app)
                }
                // 主控进程被系统杀掉/强制停止后也会走这里。若直接把所有通知连同
                // 持久化历史一起清掉，历史提醒就永远恢复不出来：只撤掉已失效的
                // 响铃通知，短信/未接来电历史留给下面恢复。被控或切换中的恢复仍清空。
                if (persisted.role == Role.CLIENT && persisted.pendingRole == null) {
                    CallNotificationManager.cancelStaleRinging(app)
                } else {
                    CallNotificationManager.clearAll(app)
                }
                CallAudioRouter.reset(app)
            }.exceptionOrNull()
            if (cleanupError != null) {
                lastRecovery = "recovered_with_cleanup_error: ${cleanupError.message ?: cleanupError.javaClass.simpleName}"
                lastServiceError = lastRecovery
            } else {
                lastRecovery = "recovered_from_process_restart"
            }
            state = RoleStateMachine.finishRecovery(state)
            runCatching { persistLocked() }
        }
        // 之前这里无条件 cancelAll()：每次进程启动都会把还没点掉的新短信/未接来电提醒
        // 全部清掉，重新同步短信历史又不会补通知，于是通知栏永远只剩「主控运行中」。
        //
        // 现在：主控角色保留持久化的通知历史并静默恢复到通知栏（只清掉已失去代次/会话
        // 校验的陈旧响铃通知）；被控/未托管/角色切换中的恢复仍清空全部提醒与历史。
        if (state.role == Role.CLIENT && state.switchState == SwitchState.IDLE) {
            Log.i("TailPhoneRole", "init role=client idle needsRecovery=${restored.needsRecovery} history restore")
            runCatching { CallNotificationManager.cancelStaleRinging(app) }
            runCatching { NotificationHistoryStore.restoreClientHistory(app) }
        } else {
            Log.i("TailPhoneRole", "init role=${state.role} switch=${state.switchState} needsRecovery=${restored.needsRecovery} clear all")
            runCatching { CallNotificationManager.clearAll(app) }
        }
        initialized = true
        if (state.role == Role.HOST) {
            refreshActivationLocked(explicit = false)
        } else {
            runCatching { persistLocked() }
        }
    }

    /** Application.onCreate 调用（仅普通进程）：加载/恢复状态并清理陈旧通知。 */
    fun onProcessStart() {
        ensureInitialized()
        // 无人值守：上次托管未手动取消 → 进程（重新）启动后自动恢复托管。
        // 覆盖：开机 root 激活导致的重启、退出 App 重进、被系统回收后重进。
        if (state.role == Role.HOST &&
            persistedHostingWanted &&
            state.switchState == SwitchState.IDLE &&
            !state.hosting
        ) {
            Log.i("TailPhoneAutostart", "onProcessStart autoResume")
            runCatching { autoResumeHostingLocked() }
            if (!state.hosting && rootAutoHostEnabled()) {
                // 应用升级/进程重建会终止 root instrumentation，仅靠 autoResume 会因特权桥
                // 尚未就绪而失败。后台等待桥接完成后补齐托管；确实缺失时用 root 重新拉起。
                Thread({ ensureUnattendedHosting() }, "tailphone-root-autoresume").apply {
                    isDaemon = true
                    start()
                }
            }
        }
    }

    private fun rootAutoHostEnabled(): Boolean =
        app.getSharedPreferences("tailphone_host_autostart", Context.MODE_PRIVATE)
            .getBoolean("rootAutoHost", false)

    private fun ensureUnattendedHosting() {
        repeat(10) {
            if (state.hosting) return
            if (runCatching { autoResumeHostingLocked() }.isSuccess && state.hosting) return
            try {
                Thread.sleep(500)
            } catch (_: InterruptedException) {
                return
            }
        }
        if (state.hosting) return
        val prefs = app.getSharedPreferences("tailphone_host_autostart", Context.MODE_PRIVATE)
        val now = System.currentTimeMillis()
        val last = prefs.getLong("lastRootAutoAttemptAt", 0L)
        if (now - last < 30_000L) return
        prefs.edit().putLong("lastRootAutoAttemptAt", now).apply()
        val ok = runCatching { RootActivationChannel.activate(app.packageName) }.getOrDefault(false)
        if (ok) prefs.edit().putString("activationChannel", "root").apply()
        Log.i("TailPhoneAutostart", "onProcessStart root auto reactivate=$ok")
    }

    /** MainActivity 进入前台时调用：恢复主控前台通知，或刷新被控激活状态；绝不自动开启托管。 */
    @Synchronized
    fun onUiForeground() {
        ensureInitialized()
        if (state.switchState == SwitchState.RECOVERING) {
            try {
                finishRecoveryLocked()
            } catch (error: Throwable) {
                lastServiceError = error.message
                return
            }
        }
        if (state.switchState != SwitchState.IDLE) return
        when (state.role) {
            Role.CLIENT -> {
                // 用户点击了自动取消的短信通知后回到前台：把已不在通知栏里的历史记录删掉，
                // 避免下次进程重启又“复活”用户已经看过的提醒。
                runCatching { NotificationHistoryStore.pruneMissing(app) }
                if (!ControllerForegroundService.running) {
                    try {
                        startControllerLocked()
                    } catch (error: Throwable) {
                        lastServiceError = error.message
                    }
                } else {
                    ControllerForegroundService.refreshNotification()
                }
            }
            Role.HOST -> refreshActivationLocked(explicit = false)
            null -> Unit
        }
    }

    /** 开机/应用升级广播：只做失效与清理，不启动任何前台服务。保留已选角色。 */
    @Synchronized
    fun onBoot(): Map<String, Any?> {
        // 从落盘状态读取「用户开过托管且没手动取消」的意图：
        // ensureInitialized() 的恢复流程可能已把内存状态清掉，必须在它之前读。
        val persistedWanted = persistedHostingWanted || runCatching {
            val p = store.load()
            p.role == Role.HOST && p.hostingRequested
        }.getOrDefault(false)
        ensureInitialized()
        if (state.switchState == SwitchState.RECOVERING) {
            runCatching { finishRecoveryLocked() }
        }
        if (state.role == Role.CLIENT) {
            // 主控端：用户还没有点掉的新短信/未接来电提醒属于通知历史，开机/应用升级
            // （以及部分 ROM 在 force-stop 后补发的 BOOT_COMPLETED）都不应该清掉。
            // 这里也不停止可能正由刚启动的界面拉起的主控前台服务，否则会触发
            // ForegroundServiceDidNotStartInTimeException；真开机时它本来就没有在运行。
            // 代次在进程初始化时已经递增过一次，不需要在广播里再递增。
            runCatching { CallNotificationManager.cancelStaleRinging(app) }
            runCatching { NotificationHistoryStore.restoreClientHistory(app) }
            Log.i("TailPhoneAutostart", "client boot/replace: keep notification history and controller service")
            return snapshotMapLocked()
        }
        // 无人值守：只有用户手动取消托管（setHosting(false)）才清除意图。
        val wanted = persistedWanted || (state.role == Role.HOST && (state.hostingRequested || state.hosting))
        Log.i("TailPhoneAutostart", "onBoot wanted=$wanted persistedWanted=$persistedWanted role=${state.role}")
        // 开机后 root 的 am instrument 会被系统清掉，先尝试重新激活。
        // 注意：激活成功时 am instrument 会 force-stop 本进程 → 自动恢复交给重启后的 onProcessStart()。
        var rootActivated = false
        if (wanted) {
            rootActivated = runCatching { RootActivationChannel.activate(app.packageName) }.getOrDefault(false)
            if (rootActivated) {
                app.getSharedPreferences("tailphone_host_autostart", Context.MODE_PRIVATE).edit()
                    .putBoolean("rootAutoHost", true)
                    .putString("activationChannel", "root")
                    .putLong("lastRootAutoAttemptAt", System.currentTimeMillis())
                    .apply()
            }
            Log.i("TailPhoneAutostart", "root activate=$rootActivated")
        }
        runCatching { HostService.stopNow(app, "设备重启或应用升级，需要重新激活", destroyRemote = true) }
        runCatching { ControllerForegroundService.stopNow(app) }
        runCatching { BridgeProvider.deactivateDirect(app) }
        runCatching { CallNotificationManager.clearAll(app) }
        CallAudioRouter.reset(app)
        lastRecovery = "boot_or_package_replaced_cleanup"
        lastServiceError = null
        lastBootAt = System.currentTimeMillis()
        state = RoleState(
            role = state.role,
            hosting = false,
            hostingRequested = wanted,
            switchState = SwitchState.IDLE,
            pendingRole = null,
            activation = if (state.role == Role.HOST) ActivationState.REQUIRES_ACTIVATION else ActivationState.UNAVAILABLE,
            generation = state.generation + 1L,
            recoveryReason = null,
        )
        runCatching { persistLocked() }
        // root 激活成功时进程会被重启，恢复交给 onProcessStart；否则（公开 API 模式）当场恢复。
        if (wanted && !rootActivated) runCatching { autoResumeHostingLocked() }
        return snapshotMapLocked()
    }

    /**
     * 无人值守：开机 / 应用升级后按持久化的托管意图自动恢复 HostService 与控制面。
     * 只有用户显式 setHosting(false) 才会清掉 hostingRequested。
     */
    private fun autoResumeHostingLocked() {
        // 激活桥刚拉起时可能要几百毫秒才就绪，最多等 4 秒。
        var attempts = 0
        while (attempts < 4) {
            refreshActivationLocked(explicit = false)
            if (state.activation.allowsHosting) break
            try { Thread.sleep(500) } catch (_: InterruptedException) {}
            attempts++
        }
        Log.i("TailPhoneAutostart", "autoResume activation=${state.activation.wire} allows=${state.activation.allowsHosting}")
        if (!state.activation.allowsHosting) {
            lastServiceError = "自动恢复托管失败：没有可用的激活通道"
            return
        }
        try {
            val intent = Intent(app, HostService::class.java)
                .setAction(HostService.ACTION_START)
                .putExtra(HostService.EXTRA_GENERATION, state.generation)
            app.startForegroundService(intent)
            state = RoleStateMachine.requestHosting(state, true)
            persistLocked()
        } catch (error: Throwable) {
            lastServiceError = "自动恢复托管失败：${error.message ?: error.javaClass.simpleName}"
            state = RoleStateMachine.hostingStopped(state)
            runCatching { persistLocked() }
            return
        }
        val cfg = app.getSharedPreferences("tailphone_host_autostart", Context.MODE_PRIVATE)
        val hostId = cfg.getString("hostId", "home")?.takeIf { it.isNotBlank() } ?: "home"
        val systemTailnet = cfg.getBoolean("systemTailnet", false)
        val bindAddress = cfg.getString("bindAddress", null)
        val nodeHandle = runCatching {
            TailnetController.get(app).ensureLocalNode("")["nodeHandle"] as? String
        }.getOrNull().orEmpty()
        // 等 tsnet 恢复到 online（用已保存的节点身份重连，可能需要几秒），再启动控制面。
        // statusMap(refresh=true) 会阻塞，必须放到后台线程，否则会卡住广播主线程。
        Thread {
            var tries = 0
            var lastErr = ""
            while (tries < 40) {
                val r = runCatching {
                    HostControlPlane.get(app).start(
                        nodeHandle = nodeHandle,
                        hostId = hostId,
                        bindAddress = bindAddress,
                        systemTailnet = systemTailnet,
                    )
                }
                if (r.isSuccess) {
                    Log.i("TailPhoneAutostart", "control start ok tries=$tries")
                    break
                }
                lastErr = r.exceptionOrNull()?.message ?: ""
                try { Thread.sleep(500) } catch (_: InterruptedException) {}
                tries++
            }
            Log.i("TailPhoneAutostart", "control loop done tries=$tries lastErr=$lastErr")
        }.start()
    }

    // ------------------------------------------------------------------ public contract

    @Synchronized
    fun snapshot(): Map<String, Any?> {
        ensureInitialized()
        if (state.switchState == SwitchState.IDLE && state.role == Role.HOST) refreshActivationLocked(explicit = false)
        return snapshotMapLocked()
    }

    @Synchronized
    fun setRole(roleWire: String?): Map<String, Any?> {
        ensureInitialized()
        val target: Role? = when (roleWire) {
            null -> null
            Role.CLIENT.wire -> Role.CLIENT
            Role.HOST.wire -> Role.HOST
            else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "role 必须是 client、host 或 null")
        }
        if (state.switchState == SwitchState.RECOVERING) finishRecoveryLocked()
        if (state.switchState == SwitchState.SWITCHING) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色切换进行中，暂不能重复切换")
        }
        if (target == state.role) {
            // 幂等：强制把对应前台服务/通知收敛到当前角色。
            when (target) {
                Role.CLIENT -> {
                    if (state.hosting || HostService.isRunningNow()) {
                        HostService.stopNow(app, "主控角色不运行托管", destroyRemote = true)
                        state = RoleStateMachine.hostingStopped(state)
                        persistLocked()
                    }
                    if (!ControllerForegroundService.running) startControllerLocked() else ControllerForegroundService.refreshNotification()
                }
                Role.HOST -> {
                    // 绝不自动开启托管；仅确保主控服务已停止并刷新激活状态。
                    ControllerForegroundService.stopNow(app)
                    refreshActivationLocked(explicit = false)
                }
                null -> {
                    stopAllServicesLocked(deactivateBridge = true)
                    state = RoleStateMachine.withActivation(RoleStateMachine.hostingStopped(state), ActivationState.UNAVAILABLE)
                    persistLocked()
                }
            }
            return snapshotMapLocked()
        }

        val previousRole = state.role
        state = RoleStateMachine.beginSwitch(state, target)
        lastServiceError = null
        persistLocked()

        // 停用旧角色并核实清理；失败则保持托管关闭并进入 recovering 提示处理。
        try {
            stopAllServicesLocked(deactivateBridge = previousRole == Role.HOST || target == Role.HOST)
        } catch (error: Throwable) {
            state = state.copy(
                hosting = false,
                hostingRequested = false,
                switchState = SwitchState.RECOVERING,
            )
            lastServiceError = "角色切换清理失败：${error.message ?: error.javaClass.simpleName}"
            runCatching { persistLocked() }
            throw TailPhoneException(
                ErrorCodes.CLEANUP_FAILED,
                lastServiceError ?: "角色切换清理失败",
                mapOf("snapshot" to snapshotMapLocked()),
            )
        }

        state = RoleStateMachine.finishSwitch(state, target)
        persistLocked()
        if (target == Role.CLIENT) {
            try {
                startControllerLocked()
            } catch (error: TailPhoneException) {
                runCatching { persistLocked() }
                throw error
            }
        } else if (target == Role.HOST) {
            // 被控：仅探测激活状态；HostService 必须等用户显式 setHosting(true)。
            refreshActivationLocked(explicit = true)
        }
        persistLocked()
        return snapshotMapLocked()
    }

    @Synchronized
    fun setHosting(enabled: Boolean): Map<String, Any?> {
        ensureInitialized()
        if (state.switchState != SwitchState.IDLE) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色切换或恢复中，禁止变更托管")
        }
        if (!enabled) {
            if (state.hosting || state.hostingRequested || HostService.isRunningNow()) {
                HostService.stopNow(app, "托管已暂停", destroyRemote = false)
                state = RoleStateMachine.hostingStopped(state)
                persistLocked()
            }
            if (state.role == Role.HOST) refreshActivationLocked(explicit = false)
            return snapshotMapLocked()
        }
        if (state.role != Role.HOST) {
            throw TailPhoneException(ErrorCodes.ROLE_FORBIDDEN, "只有被控角色可以开启托管；主控模式绝不启动 HostService")
        }
        refreshActivationLocked(explicit = false)
        if (!state.activation.allowsHosting) {
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "当前既没有特权桥，也没有可用的短信/电话权限，不能开启托管",
                mapOf("activation" to state.activation.wire, "snapshot" to snapshotMapLocked()),
            )
        }
        if (state.hosting && HostService.isRunningNow()) return snapshotMapLocked()

        // 先校验再落盘；startForegroundService 失败会回滚 hosting。
        state = RoleStateMachine.requestHosting(state, true)
        persistLocked()
        try {
            val intent = Intent(app, HostService::class.java)
                .setAction(HostService.ACTION_START)
                .putExtra(HostService.EXTRA_GENERATION, state.generation)
            app.startForegroundService(intent)
        } catch (error: Throwable) {
            state = RoleStateMachine.hostingStopped(state)
            lastServiceError = "无法启动托管前台服务：${error.message ?: error.javaClass.simpleName}"
            runCatching { persistLocked() }
            throw TailPhoneException(
                ErrorCodes.FOREGROUND_START_DENIED,
                lastServiceError ?: "无法启动托管前台服务",
                mapOf("snapshot" to snapshotMapLocked()),
            )
        }
        refreshActivationLocked(explicit = false)
        return snapshotMapLocked()
    }

    @Synchronized
    fun refreshActivation(): Map<String, Any?> {
        ensureInitialized()
        if (state.switchState == SwitchState.RECOVERING) finishRecoveryLocked()
        if (state.switchState != SwitchState.IDLE) return snapshotMapLocked()
        if (state.role != Role.HOST) {
            // 主控/未托管：始终 unavailable，绝不触碰 HostService/特权桥。
            val next = RoleStateMachine.withActivation(state, ActivationState.UNAVAILABLE)
            if (next != state) {
                state = next
                runCatching { persistLocked() }
            }
            return snapshotMapLocked()
        }
        lastServiceError = null
        refreshActivationLocked(explicit = true)
        return snapshotMapLocked()
    }

    // ------------------------------------------------------------------ callbacks from services / bridge

    @Synchronized
    fun onControllerReady(generation: Long) {
        if (!initialized) return
        if (generation != state.generation || state.role != Role.HOST || state.switchState != SwitchState.IDLE) return
        if (state.activation != ActivationState.ACTIVE) {
            state = RoleStateMachine.withActivation(state, ActivationState.ACTIVE)
            runCatching { persistLocked() }
        }
        HostService.refreshNotification()
    }

    @Synchronized
    fun onControllerFailed(generation: Long, message: String) {
        if (!initialized) return
        if (generation != state.generation || state.role != Role.HOST) return
        lastServiceError = message
        // 初始化失败的桥不再可信：停止 HostService 并终止特权进程，等待重新激活。
        HostService.stopNow(app, "特权桥初始化失败，托管已停止", destroyRemote = true)
        runCatching { BridgeProvider.deactivateDirect(app) }
        state = RoleStateMachine.withActivation(RoleStateMachine.hostingStopped(state), ActivationState.FAILED)
        runCatching { persistLocked() }
        HostService.refreshNotification()
    }

    @Synchronized
    fun onBridgeLost(reason: String) {
        if (!initialized) return
        if (state.role != Role.HOST) return
        HostService.stopNow(app, reason, destroyRemote = false)
        state = RoleStateMachine.withActivation(RoleStateMachine.hostingStopped(state), ActivationState.FAILED)
        lastServiceError = reason
        runCatching { persistLocked() }
    }

    @Synchronized
    fun onServiceStartFailed(service: String, generation: Long, message: String) {
        if (!initialized || generation != state.generation) return
        lastServiceError = "$service 前台启动失败：$message"
        if (service == "host" && state.role == Role.HOST) {
            state = RoleStateMachine.withActivation(RoleStateMachine.hostingStopped(state), ActivationState.FAILED)
            runCatching { persistLocked() }
            HostService.refreshNotification()
        }
    }

    // ------------------------------------------------------------------ guard queries

    @Synchronized
    fun accepts(role: Role, generation: Long): Boolean {
        ensureInitialized()
        return state.switchState == SwitchState.IDLE && RoleStateMachine.accepts(state, role, generation)
    }

    @Synchronized
    fun acceptsRole(role: Role): Boolean {
        ensureInitialized()
        return state.switchState == SwitchState.IDLE && state.role == role
    }

    @Synchronized
    fun currentGeneration(): Long {
        ensureInitialized()
        return state.generation
    }

    @Synchronized
    fun roleOrNull(): Role? {
        ensureInitialized()
        return state.role
    }

    @Synchronized
    fun roleName(): String? {
        ensureInitialized()
        return state.role?.wire
    }

    @Synchronized
    fun isHostRole(): Boolean {
        ensureInitialized()
        return state.role == Role.HOST
    }

    /** Provider attach 用：仅当 role==HOST 且不在切换/恢复中才接受特权桥。 */
    @Synchronized
    fun isBridgeAcceptable(): Boolean {
        ensureInitialized()
        return state.role == Role.HOST && state.switchState == SwitchState.IDLE
    }

    @Synchronized
    fun isHostingRequested(): Boolean {
        ensureInitialized()
        return state.hosting && state.hostingRequested
    }

    @Synchronized
    fun isSwitchIdle(): Boolean {
        ensureInitialized()
        return state.switchState == SwitchState.IDLE
    }

    @Synchronized
    fun activationState(): ActivationState {
        ensureInitialized()
        return state.activation
    }

    // ------------------------------------------------------------------ internal locked helpers

    private fun persistLocked() {
        val dirty = state.switchState != SwitchState.IDLE || state.hosting || state.hostingRequested
        store.save(state, runtimeDirty = dirty)
    }

    private fun activationMessageLocked(): String = when (state.activation) {
        ActivationState.UNAVAILABLE -> "未托管或主控角色：电话特权桥不可用，托管保持关闭。"
        ActivationState.REQUIRES_ACTIVATION -> "未检测到特权桥：请通过 USB 执行 ADB 激活命令并刷新激活状态。"
        ActivationState.ACTIVATING -> "特权桥已连接，正在初始化电话桥…"
        ActivationState.ACTIVE -> if (state.hosting) "特权桥在线，托管运行中。" else "特权桥在线：精确通话状态、音频路由与 Binder 可用。"
        ActivationState.PUBLIC_API ->
            if (state.hosting) {
                "公开 API 模式运行中：短信、拨号、接听挂断可用；通话语音与切卡需要特权激活。"
            } else {
                "公开 API 模式：无需 ADB 即可托管短信与通话控制，但通话语音与切卡不可用。"
            }
        ActivationState.FAILED -> lastServiceError ?: "激活检查失败，请重新执行 ADB 激活。"
    }

    private fun snapshotMapLocked(): Map<String, Any?> {
        val message = activationMessageLocked()
        return linkedMapOf(
            "role" to state.role?.wire,
            "hosting" to state.hosting,
            "switchState" to state.switchState.wire,
            "activation" to state.activation.wire,
            "processOrdinary" to true,
            "generation" to state.generation,
            "pendingRole" to state.pendingRole?.wire,
            "activationMessage" to message,
            "message" to message,
            "activationCommand" to Activation.startCommand(app.packageName),
            "controllerRunning" to ControllerForegroundService.running,
            "hostServiceRunning" to HostService.isRunningNow(),
            "lastServiceError" to lastServiceError,
            "versionName" to BuildConfig.VERSION_NAME,
            "versionCode" to BuildConfig.VERSION_CODE,
        )
    }

    private fun startControllerLocked() {
        val intent = Intent(app, ControllerForegroundService::class.java)
            .setAction(ControllerForegroundService.ACTION_START)
            .putExtra(ControllerForegroundService.EXTRA_GENERATION, state.generation)
        try {
            app.startForegroundService(intent)
            lastServiceError = null
        } catch (error: Throwable) {
            lastServiceError = "无法启动主控前台服务：${error.message ?: error.javaClass.simpleName}"
            Log.w(TAG, "Controller foreground start denied", error)
            throw TailPhoneException(
                ErrorCodes.FOREGROUND_START_DENIED,
                lastServiceError ?: "无法启动主控前台服务",
                mapOf("snapshot" to snapshotMapLocked()),
            )
        }
    }

    /** 停掉本应用两个前台服务/通知/音频期望状态；按需终止特权桥并核实。 */
    private fun stopAllServicesLocked(deactivateBridge: Boolean) {
        ControllerForegroundService.stopNow(app)
        HostService.stopNow(app, "角色切换：停止旧角色", destroyRemote = deactivateBridge)
        CallNotificationManager.clearAll(app)
        CallAudioRouter.reset(app)
        if (deactivateBridge) {
            val result = BridgeProvider.deactivateDirect(app)
            val alive = result?.getBoolean("binderAlive", false) ?: false
            if (alive) throw IllegalStateException("特权桥 Binder 仍存活，清理未完成")
        }
    }

    private fun finishRecoveryLocked() {
        try {
            stopAllServicesLocked(deactivateBridge = state.role == Role.HOST || state.pendingRole == Role.HOST)
        } catch (error: Throwable) {
            lastServiceError = "恢复清理失败：${error.message ?: error.javaClass.simpleName}"
            runCatching { persistLocked() }
            throw TailPhoneException(
                ErrorCodes.CLEANUP_FAILED,
                lastServiceError ?: "恢复清理失败",
                mapOf("snapshot" to snapshotMapLocked()),
            )
        }
        state = RoleStateMachine.finishRecovery(state)
        // finishRecovery 后若仍是 host，保持“需要重新激活”，不自动开启托管。
        state = RoleStateMachine.withActivation(
            state,
            if (state.role == Role.HOST) ActivationState.REQUIRES_ACTIVATION else ActivationState.UNAVAILABLE,
        )
        lastRecovery = "recovery_completed"
        persistLocked()
    }

    /**
     * 经 BridgeProvider 检查特权桥；绝不在此处启动 HostService。
     * @param explicit 用户显式 refreshActivation 时，未检测到桥会清除旧失败信息并回到 requiresActivation。
     */
    private fun refreshActivationLocked(explicit: Boolean) {
        if (state.switchState != SwitchState.IDLE) return
        if (state.role != Role.HOST) {
            val next = RoleStateMachine.withActivation(state, ActivationState.UNAVAILABLE)
            if (next != state) {
                state = next
                runCatching { persistLocked() }
            }
            return
        }
        val next: RoleState = try {
            val status = BridgeProvider.statusBundle(app) ?: throw IllegalStateException("BridgeProvider 未返回状态")
            val activated = status.getBoolean("activated", false)
            val bridgeGeneration = status.getLong("generation", -1L)
            if (activated && bridgeGeneration == state.generation) {
                val controllerState = HostService.currentControllerState()
                val initializing = state.hosting && HostService.isRunningNow() &&
                    controllerState != null && controllerState != TelephonyBridgeController.State.READY
                if (initializing) {
                    RoleStateMachine.withActivation(state, ActivationState.ACTIVATING)
                } else {
                    RoleStateMachine.withActivation(state, ActivationState.ACTIVE)
                }
            } else if (TelephonyBridgeController.publicApiCapabilities(app).isNotEmpty()) {
                // 没有特权桥，但公开 API 通道可用：普通用户也能托管，
                // 只是能力受限（没有通话语音与切卡）。绝不能在这里把托管停掉。
                RoleStateMachine.withActivation(state, ActivationState.PUBLIC_API)
            } else if (state.hosting || state.hostingRequested) {
                // 托管请求存在但桥不在线：立刻停止托管，绝不假报运行中。
                HostService.stopNow(app, "特权桥不在线，托管已停止", destroyRemote = false)
                lastServiceError = "既没有特权桥，也没有短信/电话权限，托管已自动关闭。"
                RoleStateMachine.withActivation(RoleStateMachine.hostingStopped(state), ActivationState.FAILED)
            } else if (!explicit && state.activation == ActivationState.FAILED) {
                // getSnapshot/diagnostics 的自动刷新保留上一次失败信息，等待用户显式刷新或重新激活。
                state
            } else {
                RoleStateMachine.withActivation(state, ActivationState.REQUIRES_ACTIVATION)
            }
        } catch (error: Throwable) {
            lastServiceError = "激活检查失败：${error.message ?: error.javaClass.simpleName}"
            RoleStateMachine.withActivation(state, ActivationState.FAILED)
        }
        if (next != state) {
            state = next
            runCatching { persistLocked() }
        } else if (explicit && state.activation == ActivationState.REQUIRES_ACTIVATION) {
            runCatching { persistLocked() }
        }
    }

    companion object {
        private const val TAG = "TailPhoneRole"

        @Volatile
        private var instance: RoleManager? = null

        @JvmStatic
        fun get(context: Context): RoleManager {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: RoleManager(context.applicationContext).also { instance = it }
            }
        }
    }
}
