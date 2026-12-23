package app.tailphone.direct.notify

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import app.tailphone.direct.MainActivity
import app.tailphone.direct.R
import app.tailphone.direct.role.ActivationState
import app.tailphone.direct.tailnet.TailnetState

/** 通知渠道、前台服务通知 ID/tag 与通知文案。所有渠道创建都是幂等的。 */
object NotificationChannels {
    const val CHANNEL_CONTROLLER = "tailphone_controller"
    const val CHANNEL_HOST = "tailphone_host"
    const val CHANNEL_INCOMING_CALL = "tailphone_incoming_call_v2"
    const val CHANNEL_INCOMING_CALL_QUIET = "tailphone_incoming_call_quiet_v2"
    const val CHANNEL_SMS_PRIVATE = "tailphone_messages_private_v1"

    const val FGS_ID_CONTROLLER = 1001
    const val FGS_ID_HOST = 1002

    /** 「停止远程控制」通知动作的 PendingIntent requestCode。 */
    private const val REQUEST_REMOTE_STOP = 1002

    private const val CHANNEL_CONTROLLER_NAME = "主控后台连接"
    private const val CHANNEL_HOST_NAME = "本机托管服务"
    private const val CHANNEL_INCOMING_CALL_NAME = "远程来电提醒"
    private const val CHANNEL_INCOMING_CALL_QUIET_NAME = "远程来电（并发静音提示）"
    private const val CHANNEL_SMS_PRIVATE_NAME = "私密短信提醒"

    fun ensure(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return

        val controller = NotificationChannel(
            CHANNEL_CONTROLLER, CHANNEL_CONTROLLER_NAME, NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "主控角色保活通知，显示 Tailnet 连接状态；不申请电话权限。"
            setShowBadge(false)
            // PRIVATE（而不是 SECRET）：SECRET 会让安全锁屏**完全不展示**这条通知，
            // 连「TailPhone 运行中」都看不到；这里只需要「横幅可见、内容为空」。
            // 安全锁屏上 Android 只渲染 publicVersion（同样是通用文案，无 Tailnet 细节）。
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }
        nm.createNotificationChannel(controller)

        val host = NotificationChannel(
            CHANNEL_HOST, CHANNEL_HOST_NAME, NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "被控角色开启托管时的常驻通知，仅显示特权桥与托管状态。"
            setShowBadge(false)
            // 同上：托管通知不含主控别名，但必须在锁屏可见（用户要能一键停止远程控制）。
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
        }
        nm.createNotificationChannel(host)

        val callAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        val incoming = NotificationChannel(
            CHANNEL_INCOMING_CALL, CHANNEL_INCOMING_CALL_NAME, NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "有远程来电时提醒；通知不包含号码，只显示通用文案，锁屏只展示通用版本。"
            // PRIVATE 而不是 SECRET：SECRET 会让安全锁屏连通知本体与「接听/挂断」动作都不渲染，
            // 通知接听直接失效。PRIVATE 的语义正是我们要的——横幅/动作可见、内容为空：
            // 安全锁屏只渲染 publicVersion（通用文案），非安全锁屏渲染本体（同样无号码）。
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 800, 600, 800)
            setSound(RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE), callAttributes)
        }
        nm.createNotificationChannel(incoming)

        // 并发来电：第二通及之后的来电走静音高优先级渠道，保证同一时间只播放一份铃声。
        val quiet = NotificationChannel(
            CHANNEL_INCOMING_CALL_QUIET, CHANNEL_INCOMING_CALL_QUIET_NAME, NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "已有来电提醒在响铃时，后续并发来电只用横幅与短振动提示。"
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 120, 180, 120)
            setSound(null, null)
        }
        nm.createNotificationChannel(quiet)

        // 新短信专用：HIGH 才能 heads-up；文案永远是通用的“点击查看”。
        // 该 channel 一旦创建后其 importance 只能由用户修改，所以文案与渠道 ID 都不再变更。
        val smsPrivate = NotificationChannel(
            CHANNEL_SMS_PRIVATE, CHANNEL_SMS_PRIVATE_NAME, NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "新短信只显示“点击查看”，不显示号码、正文或验证码；点击进入应用后按需验证身份。"
            // PRIVATE：锁屏仍能看到「TailPhone 新短信 / 点击查看」（提醒有效），
            // 但内容里没有号码/正文；SECRET 会把提醒本身也藏掉，用户会以为没收到短信。
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            enableVibration(true)
            setShowBadge(true)
            setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
        }
        nm.createNotificationChannel(smsPrivate)
    }

    fun tailnetSummary(state: TailnetState): String = when (state) {
        TailnetState.UNJOINED -> "Tailnet 未加入 · 点击进入应用"
        TailnetState.AWAITING_AUTHORIZATION -> "Tailnet 等待浏览器授权 · 点击进入应用"
        TailnetState.AWAITING_APPROVAL -> "Tailnet 等待设备批准 · 点击进入应用"
        TailnetState.ONLINE -> "Tailnet 在线 · 正在管理已配对设备"
        TailnetState.ERROR -> "Tailnet 连接异常 · 点击查看诊断"
    }

    private fun openAppIntent(context: Context, data: String): PendingIntent {
        return launcherPendingIntent(context, data, 0)
    }

    /**
     * 隐私通知的普通入口：只带 ACTION_MAIN/LAUNCHER 与唯一 data URI 做 PendingIntent 身份，
     * 不带任何业务 extras；是否验证由 MainActivity/AppLock 按当前状态决定。
     */
    fun launcherPendingIntent(context: Context, data: String, requestCode: Int): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK
            this.data = Uri.parse(data)
        }
        return PendingIntent.getActivity(
            context, requestCode, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    fun buildControllerNotification(
        context: Context,
        state: TailnetState,
        systemTailnet: Boolean = false,
        connected: Boolean = false,
    ): Notification {
        val summary = when {
            connected -> "已连接被控手机 · 正在管理已配对设备"
            systemTailnet -> "系统 Tailnet 模式 · 正在管理已配对设备"
            else -> tailnetSummary(state)
        }
        val builder = Notification.Builder(context, CHANNEL_CONTROLLER)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle("TailPhone 主控运行中")
            .setContentText(summary)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            // 与渠道一致：PRIVATE —— 锁屏仍可见「TailPhone 主控运行中」，但不含 Tailnet 细节。
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(openAppIntent(context, "tailphone://fgs/controller"))
        return builder.build()
    }

    /**
     * 被控端常驻通知。
     *
     * @param remoteControl 非空表示当前有主控在远程控制本机；文案只说明「远程控制中」，
     *                      **不显示主控别名**（别名属于对端身份信息，不应出现在任何通知字段/锁屏），
     *                      并附一个「停止远程控制」动作（服务 PendingIntent，不需要新组件/权限）。
     */
    fun buildHostNotification(
        context: Context,
        bridgeState: String,
        activation: ActivationState,
        remoteControl: String? = null,
    ): Notification {
        val title = when (activation) {
            ActivationState.ACTIVE -> "TailPhone 托管运行中"
            ActivationState.ACTIVATING -> "TailPhone 托管正在准备"
            ActivationState.PUBLIC_API -> "TailPhone 托管运行中（公开 API 模式）"
            else -> "TailPhone 托管等待特权桥"
        }
        val builder = Notification.Builder(context, CHANNEL_HOST)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(title)
            .setContentText(if (remoteControl.isNullOrBlank()) bridgeState else "远程控制中 · 点击进入应用")
            .setCategory(Notification.CATEGORY_SERVICE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            // 与渠道一致：PRIVATE —— 锁屏可见「托管运行中」，但不显示主控别名。
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(openAppIntent(context, "tailphone://fgs/host"))
        if (!remoteControl.isNullOrBlank()) {
            builder.setSubText(bridgeState)
            val stop = Intent(context, app.tailphone.direct.service.HostService::class.java).apply {
                action = app.tailphone.direct.service.HostService.ACTION_REMOTE_STOP
            }
            val pending = PendingIntent.getService(
                context,
                REQUEST_REMOTE_STOP,
                stop,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(
                Notification.Action.Builder(
                    android.graphics.drawable.Icon.createWithResource(context, R.drawable.ic_phone),
                    "停止远程控制",
                    pending,
                ).build(),
            )
        }
        return builder.build()
    }
}
