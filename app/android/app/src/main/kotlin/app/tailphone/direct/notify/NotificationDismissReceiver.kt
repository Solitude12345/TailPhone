package app.tailphone.direct.notify

import android.app.PendingIntent
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri

/**
 * 用户主动清除历史通知时的回调（exported=false，只收本应用 PendingIntent）。
 *
 * 通知被划掉 / 清除后，把对应记录从 [NotificationHistoryStore] 移除；
 * 否则下一次进程重启会把用户已经清除的提醒又放回通知栏。
 */
class NotificationDismissReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent?.action != ACTION_DISMISS) return
        val kind = intent.getStringExtra(EXTRA_KIND) ?: return
        val hostId = intent.getStringExtra(EXTRA_HOST_ID) ?: return
        val eventId = intent.getStringExtra(EXTRA_EVENT_ID) ?: return
        val app = context.applicationContext
        val nm = app.getSystemService(NotificationManager::class.java)
        when (kind) {
            NotificationHistoryStore.KIND_SMS -> {
                NotificationHistoryStore.remove(
                    app,
                    NotificationHistoryStore.KIND_SMS,
                    hostId,
                    eventId,
                )
                // 进程若是被这条删除广播冷启动的，Application.onCreate 可能刚把历史
                // 提醒恢复出来；这里再取消一次，确保用户划掉的通知不会被“复活”。
                runCatching { nm?.cancel(CallNotificationIdentity.smsTag(hostId, eventId), CallNotificationIdentity.smsNotificationId(hostId, eventId)) }
            }
            NotificationHistoryStore.KIND_MISSED_CALL -> {
                NotificationHistoryStore.remove(
                    app,
                    NotificationHistoryStore.KIND_MISSED_CALL,
                    hostId,
                    eventId,
                )
                runCatching { nm?.cancel(CallNotificationIdentity.missedTag(hostId, eventId), CallNotificationIdentity.missedNotificationId(hostId, eventId)) }
            }
        }
    }

    companion object {
        const val ACTION_DISMISS = "app.tailphone.direct.action.DISMISS_HISTORY"
        const val EXTRA_KIND = "kind"
        const val EXTRA_HOST_ID = "hostId"
        const val EXTRA_EVENT_ID = "eventId"

        /** 删除历史通知时使用的 PendingIntent；data URI 保证每个通知各自独立。 */
        fun pendingIntent(
            context: Context,
            kind: String,
            hostId: String,
            eventId: String,
            requestCode: Int,
            dataUri: String,
        ): PendingIntent {
            val intent = Intent(context.applicationContext, NotificationDismissReceiver::class.java).apply {
                action = ACTION_DISMISS
                data = Uri.parse(dataUri)
                putExtra(EXTRA_KIND, kind)
                putExtra(EXTRA_HOST_ID, hostId)
                putExtra(EXTRA_EVENT_ID, eventId)
            }
            return PendingIntent.getBroadcast(
                context.applicationContext,
                requestCode,
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
        }
    }
}
