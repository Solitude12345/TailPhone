package app.tailphone.direct.role

import android.content.Context
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException

/**
 * 所有原生入口（BootReceiver、BroadcastReceiver、Service onStartCommand、BridgeProvider、通知动作）
 * 的统一角色/代次守卫。真正的判定在 RoleManager；这里只提供语义清晰的入口函数，禁止调用方绕过。
 */
object DeviceRoleGuard {
    fun accepts(role: Role, generation: Long, context: Context): Boolean {
        if (generation <= 0L) return false
        return RoleManager.get(context).accepts(role, generation)
    }

    fun acceptsCurrentRole(role: Role, context: Context): Boolean =
        RoleManager.get(context).acceptsRole(role)

    fun requireRole(role: Role, generation: Long, context: Context, entry: String) {
        if (!accepts(role, generation, context)) {
            throw TailPhoneException(
                ErrorCodes.STALE_GENERATION,
                "$entry 拒绝：请求角色/代次与当前状态不匹配（期望 role=${role.wire}, generation=$generation）",
            )
        }
    }

    fun requireCurrentRole(role: Role, context: Context, entry: String) {
        if (!acceptsCurrentRole(role, context)) {
            throw TailPhoneException(ErrorCodes.ROLE_FORBIDDEN, "$entry 拒绝：当前角色不是 ${role.wire}")
        }
    }
}
