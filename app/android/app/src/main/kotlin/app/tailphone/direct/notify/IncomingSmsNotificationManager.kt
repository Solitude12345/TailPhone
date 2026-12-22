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
 */
object IncomingSmsNotificationManager {
    private const val TAG = "TailPhoneSmsNotify"
    private const val TITLE = "TailPhone 新短信"
    private const val TEXT = "点击查看"

    @Synchronized
    fun notifySms(context: Context, hostId: String, smsId: String): Map<String, Any?> {
        val app = context.applicationContext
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
        val publicVersion = Notification.Builder(app, NotificationChannels.CHANNEL_SMS_PRIVATE)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(TITLE)
            .setContentText(TEXT)
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setShowWhen(false)
            .setContentIntent(contentIntent)
            .build()
        val notification = Notification.Builder(app, NotificationChannels.CHANNEL_SMS_PRIVATE)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(TITLE)
            .setContentText(TEXT)
            .setCategory(Notification.CATEGORY_MESSAGE)
            // PRIVATE（而不是 SECRET）：SECRET 会让安全锁屏完全不显示这条通知，用户以为没收到短信；
            // 文案本身已经不含号码/正文，所以「锁屏可见但内容为空」才是既隐私又可用的取舍。
            // 安全锁屏只渲染 publicVersion，非安全锁屏渲染本体，两者文案一致且都不含敏感信息。
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setContentIntent(contentIntent)
            .build()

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

        try {
            nm?.notify(tag, id, notification)
        } catch (error: SecurityException) {
            throw TailPhoneException(
                "notification_denied",
                "系统拒绝发送新短信通知：${error.message ?: "SecurityException"}",
            )
        }
        return linkedMapOf(
            "ok" to true,
            "tag" to tag,
            "notificationId" to id,
            "channel" to NotificationChannels.CHANNEL_SMS_PRIVATE,
            "notificationsEnabled" to notificationsEnabled,
            "postNotificationsGranted" to postGranted,
        )
    }
}
