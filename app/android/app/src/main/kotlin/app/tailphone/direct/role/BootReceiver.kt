package app.tailphone.direct.role

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log

/**
 * 开机 / 应用升级广播入口（exported=false，只接收系统广播）。
 *
 * 行为：
 *  - 恢复已选角色（role 持久化保留），但强制执行清理：停止两个前台服务、取消所有通知、终止特权桥、递增代次；
 *  - 绝不在这里调用 startForegroundService：Android 12+ 后台启动前台服务受限，且重启后不自动托管；
 *  - 被控端回到 requiresActivation，等待用户打开应用经 USB 重新激活并显式开启托管；
 *  - 主控端不启动托管服务，其主控前台通知等用户打开应用后由 onUiForeground 恢复。
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action != Intent.ACTION_BOOT_COMPLETED && action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        // 进程刚被拉起时 Application.onCreate 已执行恢复；这里再做一次幂等的代次失效与清理。
        val roles = RoleManager.get(context.applicationContext)
        val snapshot = roles.onBoot()
        Log.i(TAG, "Boot/package-replaced cleanup done: role=${snapshot["role"]}, activation=${snapshot["activation"]}")
    }

    companion object {
        private const val TAG = "TailPhoneBoot"
    }
}
