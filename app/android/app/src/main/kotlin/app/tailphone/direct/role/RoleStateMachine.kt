package app.tailphone.direct.role

import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException

/**
 * 纯 Kotlin 的角色/托管/激活状态机（无 Android 依赖，可直接 JVM 单测）。
 *
 * 不变量：
 *  - activation != UNAVAILABLE 只可能出现在 role == HOST。
 *  - hosting == true 只可能出现在 role == HOST、switchState == IDLE 且 activation == ACTIVE。
 *  - 任何角色切换 / 进程恢复都会递增 generation；旧 generation 的回调与通知动作一律拒绝。
 *  - 进程恢复后 hosting=false、hostingRequested=false，绝不自动恢复托管。
 */
data class RoleState(
    val role: Role? = null,
    val hosting: Boolean = false,
    val hostingRequested: Boolean = false,
    val switchState: SwitchState = SwitchState.IDLE,
    val pendingRole: Role? = null,
    val activation: ActivationState = ActivationState.UNAVAILABLE,
    val generation: Long = 0L,
    val recoveryReason: String? = null,
)

object RoleStateMachine {
    data class RestoreResult(val state: RoleState, val needsRecovery: Boolean)

    /**
     * 进程启动时调用：代次 +1，清除任何托管意图。
     * 若上次落盘处于切换中、恢复中、仍有托管请求或运行期脏标记，则先进入 recovering。
     */
    fun restore(
        persistedRole: Role?,
        persistedHostingRequested: Boolean,
        persistedSwitchState: SwitchState,
        persistedPendingRole: Role?,
        persistedGeneration: Long,
        runtimeDirty: Boolean,
    ): RestoreResult {
        val needsRecovery = runtimeDirty || persistedHostingRequested ||
            persistedSwitchState != SwitchState.IDLE || persistedPendingRole != null
        val generation = maxOf(persistedGeneration, 0L) + 1L
        val activation = when {
            persistedRole != Role.HOST -> ActivationState.UNAVAILABLE
            else -> ActivationState.REQUIRES_ACTIVATION
        }
        val state = RoleState(
            role = persistedRole,
            hosting = false,
            hostingRequested = false,
            switchState = if (needsRecovery) SwitchState.RECOVERING else SwitchState.IDLE,
            pendingRole = null,
            activation = activation,
            generation = generation,
            recoveryReason = if (needsRecovery) "process_restart" else null,
        )
        return RestoreResult(state, needsRecovery)
    }

    fun finishRecovery(state: RoleState): RoleState = state.copy(
        hosting = false,
        hostingRequested = false,
        switchState = SwitchState.IDLE,
        pendingRole = null,
        activation = if (state.role == Role.HOST) ActivationState.REQUIRES_ACTIVATION else ActivationState.UNAVAILABLE,
        recoveryReason = null,
    )

    fun beginSwitch(state: RoleState, target: Role?): RoleState {
        if (state.switchState != SwitchState.IDLE) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "正在切换或恢复角色，暂不能再次切换")
        }
        return state.copy(
            hosting = false,
            hostingRequested = false,
            switchState = SwitchState.SWITCHING,
            pendingRole = target,
            generation = state.generation + 1L,
            activation = if (target == Role.HOST) ActivationState.REQUIRES_ACTIVATION else ActivationState.UNAVAILABLE,
            recoveryReason = null,
        )
    }

    fun finishSwitch(state: RoleState, target: Role?): RoleState = RoleState(
        role = target,
        hosting = false,
        hostingRequested = false,
        switchState = SwitchState.IDLE,
        pendingRole = null,
        activation = if (target == Role.HOST) ActivationState.REQUIRES_ACTIVATION else ActivationState.UNAVAILABLE,
        generation = state.generation,
        recoveryReason = null,
    )

    fun withActivation(state: RoleState, activation: ActivationState): RoleState {
        if (state.role != Role.HOST) {
            return state.copy(
                activation = ActivationState.UNAVAILABLE,
                hosting = false,
                hostingRequested = false,
            )
        }
        return state.copy(activation = activation)
    }

    /** setHosting(true) 的前置校验；返回新状态或抛出稳定错误码。 */
    fun requestHosting(state: RoleState, enabled: Boolean): RoleState {
        if (!enabled) return state.copy(hosting = false, hostingRequested = false)
        if (state.switchState != SwitchState.IDLE) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色切换中，禁止开启托管")
        }
        if (state.role != Role.HOST) {
            throw TailPhoneException(ErrorCodes.ROLE_FORBIDDEN, "只有被控角色可以开启托管；主控模式永远不启动 HostService")
        }
        if (!state.activation.allowsHosting) {
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "当前既没有特权桥，也没有可用的短信/电话权限，不能开启托管",
            )
        }
        return state.copy(hosting = true, hostingRequested = true)
    }

    fun hostingStopped(state: RoleState): RoleState = state.copy(hosting = false, hostingRequested = false)

    /** 通知动作 / 服务回调 / Provider attach 的统一代次与角色判定。 */
    fun accepts(state: RoleState, role: Role, generation: Long): Boolean =
        generation > 0L && state.switchState == SwitchState.IDLE &&
            state.role == role && state.generation == generation

    fun acceptsRole(state: RoleState, role: Role): Boolean =
        state.switchState == SwitchState.IDLE && state.role == role
}
