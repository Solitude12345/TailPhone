package app.tailphone.direct.role

import android.content.Context
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException

/** 从 SharedPreferences 读出的原始持久化状态。 */
data class PersistedRole(
    val role: Role?,
    val hostingRequested: Boolean,
    val switchState: SwitchState,
    val pendingRole: Role?,
    val activation: ActivationState,
    val generation: Long,
    val runtimeDirty: Boolean,
)

/**
 * 角色与切换进度的同步持久化。所有写入使用 commit()（不是 apply()），失败直接抛出 persist_failed。
 * 只在普通进程 app.tailphone.direct 中读写；特权进程不参与角色存储。
 */
class RoleStore(context: Context) {
    private val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun load(): PersistedRole = PersistedRole(
        role = Role.fromWire(prefs.getString(KEY_ROLE, null)),
        hostingRequested = prefs.getBoolean(KEY_HOSTING_REQUESTED, false),
        switchState = SwitchState.fromWire(prefs.getString(KEY_SWITCH_STATE, null)),
        pendingRole = Role.fromWire(prefs.getString(KEY_PENDING_ROLE, null)),
        activation = ActivationState.fromWire(prefs.getString(KEY_ACTIVATION, null)),
        generation = prefs.getLong(KEY_GENERATION, 0L),
        runtimeDirty = prefs.getBoolean(KEY_RUNTIME_DIRTY, false),
    )

    fun save(state: RoleState, runtimeDirty: Boolean) {
        val editor = prefs.edit()
        if (state.role == null) editor.remove(KEY_ROLE) else editor.putString(KEY_ROLE, state.role.wire)
        editor.putBoolean(KEY_HOSTING_REQUESTED, state.hostingRequested)
        editor.putString(KEY_SWITCH_STATE, state.switchState.wire)
        if (state.pendingRole == null) editor.remove(KEY_PENDING_ROLE) else editor.putString(KEY_PENDING_ROLE, state.pendingRole.wire)
        editor.putString(KEY_ACTIVATION, state.activation.wire)
        editor.putLong(KEY_GENERATION, state.generation)
        editor.putBoolean(KEY_RUNTIME_DIRTY, runtimeDirty)
        if (!editor.commit()) {
            throw TailPhoneException(ErrorCodes.PERSIST_FAILED, "角色状态同步写入失败（SharedPreferences.commit 返回 false）")
        }
    }

    companion object {
        private const val PREFS_NAME = "tailphone_role"
        private const val KEY_ROLE = "role"
        private const val KEY_HOSTING_REQUESTED = "hosting_requested"
        private const val KEY_SWITCH_STATE = "switch_state"
        private const val KEY_PENDING_ROLE = "pending_role"
        private const val KEY_ACTIVATION = "activation"
        private const val KEY_GENERATION = "generation"
        private const val KEY_RUNTIME_DIRTY = "runtime_dirty"
    }
}
