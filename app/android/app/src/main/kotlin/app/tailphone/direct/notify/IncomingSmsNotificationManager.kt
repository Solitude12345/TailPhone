package app.tailphone.direct.notify

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import app.tailphone.direct.R
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager

/**
 * 隐私短信通知：HIGH 渠道 heads-up，但永远只显示通用文案「TailPhone 新短信 / 点击查看」。
 *
 * 入参只有内部标识 hostId + smsId，没有号码、发件人、正文、验证码。
 * tag / id / data URI 全由 SHA-256 派生；不写 extras，不建 BigTextStyle/InboxStyle，不加动作按钮。
 * 点击只普通打开 MainActivity（按应用锁状态决定是否验证）；不深链到具体会话。
 *
 * 历史与补发：
 *  - 正常收到 `sms_received` 后把 (hostId, smsId) 写入 [NotificationHistoryStore] 并推进短信水位线；
 *  - 进程重启时由 [restoreSms] 静默恢复仍在通知栏里的历史短信通知；
 *  - 离线/进程被杀期间到达的短信在重新同步 `sms_history` 时由 [notifySmsHistory] 按水位线补发。
 */
object IncomingSmsNotificationManager {
    private const val TAG = "TailPhoneSmsNotify"
    private const val TITLE = "TailPhone 新短信"
    private const val TEXT = "点击查看"
    private const val HISTORY_SUBTEXT = "历史提醒"
    /** 一次补发最多弹多少条历史短信通知，避免离线很久后一次刷屏。 */
    private const val MAX_HISTORY_NOTIFICATIONS = 20

    @Synchronized
    fun notifySms(context: Context, hostId: String, smsId: String): Map<String, Any?> {
        val app = context.applicationContext
        val result = post(app, hostId, smsId, System.currentTimeMillis(), restore = false)
        if (result["ok"] == true) noteNotifiedSmsId(app, hostId, smsId)
        return result
    }

    /** 进程重启后的历史恢复：静默、不重复响铃，保留原提醒时间并标记为历史提醒。 */
    @Synchronized
    fun restoreSms(context: Context, hostId: String, smsId: String, postedAt: Long): Map<String, Any?> {
        val app = context.applicationContext
        val result = post(app, hostId, smsId, postedAt.coerceAtLeast(1L), restore = true)
        if (result["ok"] == true) noteNotifiedSmsId(app, hostId, smsId)
        return result
    }

    /**
     * 从 `sms_history` 同步中发现的「新」incoming 短信 → 补发通知。
     *
     * 水位线按 host 持久化：首次运行只记录基线（不把旧收件箱全部弹出来）；
     * 之后只要短信 id 大于水位线，就说明它在主控离线/进程未运行时到达，需要补一条通知。
     * 补发失败（例如通知权限被关）时不推进水位线，下次重新同步还可以重试。
     */
    @Synchronized
    fun notifySmsHistory(
        context: Context,
        hostId: String,
        items: List<Pair<String, Long>>,
    ): Map<String, Any?> {
        val app = context.applicationContext
        if (!CallNotificationIdentity.ID_PATTERN.matches(hostId)) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "hostId 只允许 1–64 位字母、数字与 _ . : -",
            )
        }
        val numeric = items.mapNotNull { (smsId, timestampMs) ->
            if (!CallNotificationIdentity.ID_PATTERN.matches(smsId)) return@mapNotNull null
            val id = NotificationHistoryStore.numericSmsId(smsId) ?: return@mapNotNull null
            Triple(id, smsId, timestampMs)
        }
        if (numeric.isEmpty()) {
            return linkedMapOf("ok" to true, "notified" to 0, "initialized" to false)
        }
        val maxId = numeric.maxOf { it.first }
        val watermark = NotificationHistoryStore.smsWatermark(app, hostId)
        if (watermark < 0L) {
            NotificationHistoryStore.setSmsWatermark(app, hostId, maxId)
            Log.i(TAG, "sms history baseline initialized")
            return linkedMapOf(
                "ok" to true,
                "notified" to 0,
                "initialized" to true,
                "watermark" to maxId,
            )
        }
        val candidates = numeric.filter { it.first > watermark }.sortedBy { it.first }
        val limited = if (candidates.size > MAX_HISTORY_NOTIFICATIONS) {
            candidates.takeLast(MAX_HISTORY_NOTIFICATIONS)
        } else {
            candidates
        }
        var notified = 0
        var allSucceeded = true
        for ((_, smsId, timestampMs) in limited) {
            val at = if (timestampMs > 0L) timestampMs else System.currentTimeMillis()
            val result = try {
                post(app, hostId, smsId, at, restore = false)
            } catch (error: Throwable) {
                allSucceeded = false
                Log.w(TAG, "sms history notify failed: ${error.javaClass.simpleName}")
                continue
            }
            if (result["ok"] == true) notified++ else allSucceeded = false
        }
        if (allSucceeded) {
            NotificationHistoryStore.setSmsWatermark(app, hostId, maxOf(maxId, watermark))
        }
        return linkedMapOf(
            "ok" to true,
            "notified" to notified,
            "initialized" to false,
            "candidates" to candidates.size,
            "skipped" to (candidates.size - limited.size),
            "watermark" to NotificationHistoryStore.smsWatermark(app, hostId),
        )
    }

    private fun post(
        app: Context,
        hostId: String,
        smsId: String,
        postedAt: Long,
        restore: Boolean,
    ): Map<String, Any?> {
        if (!CallNotificationIdentity.ID_PATTERN.matches(hostId) ||
            !CallNotificationIdentity.ID_PATTERN.matches(smsId)
        ) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "hostId/smsId 只允许 1–64 位字母、数字与 _ . : -",
            )
        }
        val roles = RoleManager.get(app)
        roles.ensureInitialized()
        if (roles.roleOrNull() != Role.CLIENT) {
            throw TailPhoneException(
                if (roles.roleOrNull() == null) ErrorCodes.ROLE_REQUIRED else ErrorCodes.ROLE_FORBIDDEN,
                "仅主控角色可展示远程短信通知；被控/未托管角色一律拒绝",
            )
        }
        if (!roles.acceptsRole(Role.CLIENT)) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色正在切换或恢复，拒绝登记短信通知")
        }
        NotificationChannels.ensure(app)

        val nm = app.getSystemService(NotificationManager::class.java)
        val postGranted = if (Build.VERSION.SDK_INT < 33) {
            true
        } else {
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        }
        val notificationsEnabled = try {
            nm?.areNotificationsEnabled() == true
        } catch (_: Throwable) {
            false
        }

        val tag = CallNotificationIdentity.smsTag(hostId, smsId)
        val id = CallNotificationIdentity.smsNotificationId(hostId, smsId)
        val contentIntent = NotificationChannels.launcherPendingIntent(
            context = app,
            data = CallNotificationIdentity.smsDataUri(hostId, smsId),
            requestCode = CallNotificationIdentity.smsRequestCode(hostId, smsId),
        )
        if (!postGranted || !notificationsEnabled) {
            Log.w(TAG, "SMS notification skipped: postGranted=$postGranted enabled=$notificationsEnabled")
            return linkedMapOf(
                "ok" to false,
                "code" to if (!postGranted) "notification_denied" else "notifications_disabled",
                "message" to if (!postGranted) {
                    "系统未授予通知权限，未显示新短信提醒。"
                } else {
                    "系统已关闭 TailPhone 的通知，未显示新短信提醒。"
                },
                "tag" to tag,
                "notificationId" to id,
                "channel" to NotificationChannels.CHANNEL_SMS_PRIVATE,
                "notificationsEnabled" to notificationsEnabled,
                "postNotificationsGranted" to postGranted,
            )
        }

        val whenMs = postedAt.coerceAtLeast(1L)
        // 进程重启后恢复的历史提醒走独立 LOW/静音渠道：不会重复响铃或横幅；
        // 新到达的短信仍走 HIGH + 默认通知音的隐私短信渠道。
        val channel = if (restore) NotificationChannels.CHANNEL_HISTORY else NotificationChannels.CHANNEL_SMS_PRIVATE
        val publicVersion = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(TITLE)
            .setContentText(TEXT)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setShowWhen(true)
            .setWhen(whenMs)
            .setContentIntent(contentIntent)
            .build()
        val deleteIntent = NotificationDismissReceiver.pendingIntent(
            context = app,
            kind = NotificationHistoryStore.KIND_SMS,
            hostId = hostId,
            eventId = smsId,
            requestCode = CallNotificationIdentity.missedRequestCode(hostId, smsId, tag = "dismiss-sms"),
            dataUri = "tailphone://dismiss/sms/" + CallNotificationIdentity.smsHash(hostId, smsId),
        )
        val builder = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(TITLE)
            .setContentText(TEXT)
            .setCategory(Notification.CATEGORY_MESSAGE)
            // 旧式 priority 仅供国产 ROM 参考；O+ 仍以渠道 importance 为准。
            // 明确请求 HIGH 可避免 OEM 把新提醒当作普通级别（静默/不横幅）。
            .setPriority(if (restore) Notification.PRIORITY_LOW else Notification.PRIORITY_HIGH)
            // PRIVATE（而不是 SECRET）：SECRET 会让安全锁屏完全不显示这条通知，用户以为没收到短信；
            // 文案本身已经不含号码/正文，所以「锁屏可见但内容为空」才是既隐私又可用的取舍。
            // 安全锁屏只渲染 publicVersion，非安全锁屏渲染本体，两者文案一致且都不含敏感信息。
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(true)
            .setWhen(whenMs)
            .setContentIntent(contentIntent)
            .setDeleteIntent(deleteIntent)
        if (restore) {
            // 历史渠道本身静音；这里再覆盖一次声音/振动并标记为历史提醒。
            builder.setSound(null, null)
            builder.setVibrate(null)
            builder.setSubText(HISTORY_SUBTEXT)
        }
        val notification = builder.build()

        try {
            nm?.notify(tag, id, notification)
        } catch (error: SecurityException) {
            throw TailPhoneException(
                "notification_denied",
                "系统拒绝发送新短信通知：${error.message ?: "SecurityException"}",
            )
        }
        // 成功进入通知栏才记入历史；record 幂等，恢复时保留最早的时间。
        NotificationHistoryStore.record(app, NotificationHistoryStore.KIND_SMS, hostId, smsId, whenMs)
        Log.i(TAG, "sms notification posted restore=$restore")
        return linkedMapOf(
            "ok" to true,
            "tag" to tag,
            "notificationId" to id,
            "channel" to channel,
            "notificationsEnabled" to notificationsEnabled,
            "postNotificationsGranted" to postGranted,
            "restored" to restore,
        )
    }

    private fun noteNotifiedSmsId(app: Context, hostId: String, smsId: String) {
        val numeric = NotificationHistoryStore.numericSmsId(smsId) ?: return
        val current = NotificationHistoryStore.smsWatermark(app, hostId)
        if (numeric > current) NotificationHistoryStore.setSmsWatermark(app, hostId, numeric)
    }
}
