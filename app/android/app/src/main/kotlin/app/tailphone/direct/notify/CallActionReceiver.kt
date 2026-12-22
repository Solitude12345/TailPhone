package app.tailphone.direct.notify

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import app.tailphone.direct.lock.NativeCallActionBus

/**
 * 来电通知动作入口（exported=false，仅接收本应用 PendingIntent 送达的广播）。
 * 不在 Intent extras 中接受电话号码、验证码或任何业务参数：只接受 hostId、callId 内部标识，
 * 并由 CallNotificationManager 查表校验当前角色、代次与当前 callId。
 */
class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val mappedAction = when (intent?.action) {
            ACTION_ANSWER -> CallNotificationIdentity.ACTION_ANSWER
            ACTION_DECLINE -> CallNotificationIdentity.ACTION_DECLINE
            else -> return
        }
        val hostId = intent.getStringExtra(EXTRA_HOST_ID) ?: return
        val callId = intent.getStringExtra(EXTRA_CALL_ID) ?: return
        val sessionId = intent.getStringExtra(EXTRA_SESSION_ID)
        val accepted = CallNotificationManager.handleAction(
            context.applicationContext, hostId, callId, mappedAction, sessionId = sessionId,
        )
        if (!accepted) {
            // 不打印 hostId/callId 原文，仅记录被拒绝的事实。
            Log.w(TAG, "Rejected stale or unauthorized call notification action")
            return
        }
        if (mappedAction == CallNotificationIdentity.ACTION_DECLINE) {
            // 拒接不启动 MainActivity：仅后台 push 给 Dart 发 hangup。
            // process 已死 / Dart engine 不在时 push 直接丢弃（fail-closed），绝不拉起 UI。
            NativeCallActionBus.pushDecline(hostId, callId, sessionId)
        }
    }

    companion object {
        private const val TAG = "TailPhoneCallAction"
        const val ACTION_ANSWER = "app.tailphone.direct.action.CALL_ANSWER"
        const val ACTION_DECLINE = "app.tailphone.direct.action.CALL_DECLINE"
        const val EXTRA_HOST_ID = "hostId"
        const val EXTRA_CALL_ID = "callId"
        const val EXTRA_SESSION_ID = "sessionId"
    }
}
