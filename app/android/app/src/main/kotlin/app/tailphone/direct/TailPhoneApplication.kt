package app.tailphone.direct

import android.app.Application
import android.content.Context
import app.tailphone.direct.notify.NotificationChannels
import app.tailphone.direct.role.RoleManager

/**
 * 唯一 Application，但只在普通进程 app.tailphone.direct 中做初始化。
 * 特权进程 app.tailphone.direct:privileged 仅承载 HostInstrumentation/PrivilegedBridge/TelephonyCore：
 * 不创建通知渠道、不读写角色存储、不初始化 Flutter、Go/Tailnet 节点或业务数据库。
 */
class TailPhoneApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        appContextRef = this
        val processName = try {
            Application.getProcessName()
        } catch (_: Throwable) {
            return
        }
        if (processName != packageName) return
        NotificationChannels.ensure(this)
        RoleManager.get(this).onProcessStart()
    }

    companion object {
        @Volatile
        private var appContextRef: Context? = null

        fun appContext(): Context? = appContextRef
    }
}
