package app.tailphone.direct.notify

import android.Manifest
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.util.Log
import app.tailphone.direct.MainActivity
import app.tailphone.direct.R
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.lock.NativeCallActionBus
import app.tailphone.direct.role.DeviceRoleGuard
import app.tailphone.direct.role.Role
import app.tailphone.direct.role.RoleManager

/**
 * 一通已登记的远程来电（仅内部标识与用于应用内展示的清洗后号码）。
 * hostId/callId/sessionId 只出现在 PendingIntent data URI 与内部表；
 * displayNumber 只在应用内 UI 使用，**绝不**进入任何通知字段（标题/正文/extras/ticker/日志）。
 */
data class IncomingCallRecord(
    val hostId: String,
    val callId: String,
    val generation: Long,
    val updatedAt: Long,
    val ringingChannel: Boolean,
    /** 可选：上层媒体/信令会话标识；提供后同一 callId 的不同 sessionId 会被视为新会话并重置接听标记。 */
    val sessionId: String? = null,
    var answerDispatched: Boolean = false,
    val displayNumber: String = "未知号码",
    /** 被控端设置页「测试通知」触发的合成来电：通知不带接听/挂断动作，避免误触真实电话命令。 */
    val isTest: Boolean = false,
)

/**
 * 多来电通知与动作分发（普通进程，仅主控角色可用）。
 *
 * 唯一性：
 *  - 每个 (hostId, callId) 使用独立的 Notification tag + id（由 SHA-256 派生，不复用固定 2001）；
 *  - 每个动作的 PendingIntent 使用唯一 data URI（tailphone://call/{hostId}/{callId}/{action}）+ 派生 requestCode；
 *  - 通知 action 的 extras / data URI 只携带 hostId、callId、sessionId 等内部标识；
 *    来电号码**不进入任何通知字段**：标题固定「TailPhone 来电」、正文为通用提示，
 *    通知整体 VISIBILITY_PRIVATE（锁屏只渲染 publicVersion，内容同样为空），
 *    号码只在应用内 UI 展示。
 *
 * 并发：
 *  - 第一通来电使用带铃声的高优先级渠道；后续并发来电使用静音高优先级渠道（横幅+短振动），不覆盖旧通知；
 *  - 同一 (hostId, callId) 的 ring/update 复用既有 tag/id 更新（setOnlyAlertOnce），不重复响铃。
 *
 * 动作授权：
 *  - CallActionReceiver 收到动作后查表；校验 role==CLIENT、switchState==IDLE、记录 generation==当前 generation、
 *    callId 仍在当前来电表与 sessionId 匹配；任何一项不满足都拒绝并撤销陈旧通知；
 *  - ANSWER：置 answerDispatched，生成一次性 in-memory grant（绑定 host/call/session，10s TTL），
 *    再打开 MainActivity；MainActivity 只对 grant 有效的 answer intent 免验证；
 *    紧接着由 AppLockManager 显示 opaque「正在接听…」overlay，Dart accept 成功并 confirmCallUiShown 才显示通话页；
 *  - DECLINE：只移除原生表项并 cancel 通知，不启动 MainActivity；CallActionReceiver 在后台 push 给 Dart；
 *  - 通知内容点击是 MainActivity 普通 launcher-style 入口（由 AppLock 状态机决定是否验证），不再走全屏页。
 */
object CallNotificationManager {
    const val ACTION_CALLS_CHANGED = "app.tailphone.direct.action.CALLS_CHANGED"
    const val EXTRA_ANSWER_GRANT = "answerGrant"
    const val UNKNOWN_CALLER = "未知号码"
    private const val EXTRA_HOST_ID = "hostId"
    private const val EXTRA_CALL_ID = "callId"
    private const val EXTRA_SESSION_ID = "sessionId"
    private val WHITESPACE = Regex("\\s+")

    private val calls = LinkedHashMap<String, IncomingCallRecord>()
    private const val TAG = "TailPhoneCallNotify"

    /** 一次性 answer grant（防绕过核心）：签发/消费/失效语义见 [AnswerGrantStore]。 */
    private val answerGrants = AnswerGrantStore()

    @Synchronized
    @JvmOverloads
    fun notifyCall(
        context: Context,
        hostId: String,
        callId: String,
        action: String,
        sessionId: String? = null,
        number: String? = null,
        missed: Boolean = false,
        test: Boolean = false,
    ): Map<String, Any?> {
        val app = context.applicationContext
        if (!CallNotificationIdentity.ID_PATTERN.matches(hostId) || !CallNotificationIdentity.ID_PATTERN.matches(callId)) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "hostId/callId 只允许 1–64 位字母、数字与 _ . : -")
        }
        if (sessionId != null && !CallNotificationIdentity.ID_PATTERN.matches(sessionId)) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "sessionId 只允许 1–64 位字母、数字与 _ . : -")
        }
        if (action != CallNotificationIdentity.ACTION_RING &&
            action != CallNotificationIdentity.ACTION_STOP &&
            action != CallNotificationIdentity.ACTION_UPDATE
        ) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "action 必须是 ring、stop 或 update")
        }
        val roles = RoleManager.get(app)
        roles.ensureInitialized()
        if (roles.roleOrNull() != Role.CLIENT) {
            throw TailPhoneException(
                if (roles.roleOrNull() == null) ErrorCodes.ROLE_REQUIRED else ErrorCodes.ROLE_FORBIDDEN,
                "仅主控角色可登记与展示远程来电通知；被控/未托管角色一律拒绝",
            )
        }
        if (!roles.acceptsRole(Role.CLIENT)) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色正在切换或恢复，拒绝登记/更新来电通知")
        }
        val generation = roles.currentGeneration()
        val tag = CallNotificationIdentity.tag(hostId, callId)
        val id = CallNotificationIdentity.notificationId(hostId, callId)
        val nm = app.getSystemService(NotificationManager::class.java)
        val enabled = notificationsEnabled(app)

        if (action == CallNotificationIdentity.ACTION_STOP) {
            val removed = calls.remove(CallNotificationIdentity.key(hostId, callId))
            revokeAnswerGrants(hostId, callId)
            NativeCallActionBus.discardPendingAnswers(hostId, callId)
            nm?.cancel(tag, id)
            // 未被接听/拒接的来电结束后保留一条「未接来电」历史提醒。
            // 是否未接由 Dart 侧判断（它能看到完整的 activeCall 状态）；已从通知接听
            // （answerDispatched=true）或显式拒接时传 missed=false，不会误报。
            val createMissed = missed && removed != null && removed.answerDispatched != true
            if (createMissed) {
                try {
                    postMissedCall(app, hostId, callId, System.currentTimeMillis(), restore = false)
                } catch (error: Throwable) {
                    Log.w(TAG, "missed call notify failed: ${error.javaClass.simpleName}")
                }
            }
            if (removed != null) broadcastChanged(app)
            return linkedMapOf(
                "ok" to true,
                "action" to action,
                "hostId" to hostId,
                "callId" to callId,
                "tag" to tag,
                "notificationId" to id,
                "active" to false,
                "removed" to (removed != null),
                "activeCallCount" to calls.size,
                "notificationsEnabled" to enabled,
                "missedNotified" to createMissed,
            )
        }

        val key = CallNotificationIdentity.key(hostId, callId)
        val existing = calls[key]
        // 同一 callId 但 sessionId 不同：旧会话的 update 一律拒绝；新的 ring 视为新会话（重置 answerDispatched）。
        val sameSession = existing != null && existing.sessionId == sessionId
        if (action == CallNotificationIdentity.ACTION_UPDATE && !sameSession) {
            throw TailPhoneException(ErrorCodes.CALL_NOT_FOUND, "未找到匹配的 (callId, sessionId)，无法 update；请先 ring")
        }
        val base = if (sameSession) existing else null
        if (base == null) {
            // 被同一 callId 的新会话顶掉，或重复 ring：旧的一次性 answer grant/pending 全部作废。
            revokeAnswerGrants(hostId, callId)
            NativeCallActionBus.discardPendingAnswers(hostId, callId)
        }
        // 只有第一通来电占用带铃声渠道；并发来电走静音渠道，但各自拥有独立通知。
        val useRingingChannel = if (base != null) base.ringingChannel else calls.isEmpty()
        val displayNumber = when {
            number != null -> sanitizeCallerNumber(number)
            base != null -> base.displayNumber
            else -> UNKNOWN_CALLER
        }
        val now = System.currentTimeMillis()
        val record = IncomingCallRecord(
            hostId = hostId,
            callId = callId,
            generation = generation,
            updatedAt = now,
            ringingChannel = useRingingChannel,
            sessionId = sessionId,
            answerDispatched = base?.answerDispatched ?: false,
            displayNumber = displayNumber,
            isTest = base?.isTest ?: test,
        )
        calls[key] = record
        val notification = buildCallNotification(app, record)
        try {
            nm?.notify(tag, id, notification)
        } catch (error: SecurityException) {
            calls.remove(key)
            throw TailPhoneException("notification_denied", "系统拒绝发送来电通知：${error.message ?: "SecurityException"}")
        }
        broadcastChanged(app)
        return linkedMapOf(
            "ok" to true,
            "action" to action,
            "hostId" to hostId,
            "callId" to callId,
            "tag" to tag,
            "notificationId" to id,
            "active" to true,
            "created" to (base == null),
            "sessionId" to sessionId,
            "channel" to if (record.ringingChannel) NotificationChannels.CHANNEL_INCOMING_CALL else NotificationChannels.CHANNEL_INCOMING_CALL_QUIET,
            "ringing" to record.ringingChannel,
            "activeCallCount" to calls.size,
            "notificationsEnabled" to enabled,
        )
    }

    /**
     * 校验并执行通知动作。返回 true 表示动作已通过校验并受理。
     * 未知 callId、旧代次、非主控角色、session 不匹配一律拒绝并撤销对应陈旧通知。
     *
     * ANSWER 的 grant 只在这里、校验通过后生成；DECLINE 不在这里启动 UI（由 CallActionReceiver 推送 Dart）。
     */
    @Synchronized
    @JvmOverloads
    fun handleAction(
        context: Context,
        hostId: String?,
        callId: String?,
        action: String,
        forwardToUi: Boolean = true,
        sessionId: String? = null,
    ): Boolean {
        val app = context.applicationContext
        if (hostId == null || callId == null ||
            !CallNotificationIdentity.ID_PATTERN.matches(hostId) ||
            !CallNotificationIdentity.ID_PATTERN.matches(callId)
        ) return false
        val key = CallNotificationIdentity.key(hostId, callId)
        val tag = CallNotificationIdentity.tag(hostId, callId)
        val id = CallNotificationIdentity.notificationId(hostId, callId)
        val nm = app.getSystemService(NotificationManager::class.java)
        val roles = RoleManager.get(app)
        roles.ensureInitialized()
        val record = calls[key]
        if (record == null) {
            // 旧通知/未知 callId（包括 process 已死、内存表已丢）：撤销残留通知，不执行任何操作。
            nm?.cancel(tag, id)
            return false
        }
        // 会话绑定校验：旧 session 的 PendingIntent 不得接听/拒接同一 callId 上的新会话；不取消当前新会话的通知。
        if (record.sessionId != sessionId) return false
        if (!DeviceRoleGuard.accepts(Role.CLIENT, record.generation, app)) {
            calls.remove(key)
            revokeAnswerGrants(hostId, callId)
            NativeCallActionBus.discardPendingAnswers(hostId, callId)
            nm?.cancel(tag, id)
            broadcastChanged(app)
            return false
        }
        return when (action) {
            CallNotificationIdentity.ACTION_ANSWER -> {
                if (record.answerDispatched) {
                    // 重复点击/并发点击：只转发一次，保持来电仍待接听，等待 Flutter 明确结果。
                    true
                } else {
                    record.answerDispatched = true
                    broadcastChanged(app)
                    if (forwardToUi) {
                        val grant = issueAnswerGrant(hostId, callId, record.sessionId)
                        openCallInApp(
                            app,
                            hostId,
                            callId,
                            CallNotificationIdentity.ACTION_ANSWER,
                            record.sessionId,
                            grant,
                        )
                    }
                    true
                }
            }
            CallNotificationIdentity.ACTION_DECLINE -> {
                calls.remove(key)
                revokeAnswerGrants(hostId, callId)
                NativeCallActionBus.discardPendingAnswers(hostId, callId)
                nm?.cancel(tag, id)
                broadcastChanged(app)
                // 不启动 MainActivity：CallActionReceiver 会在后台把 decline 推给 Dart。
                true
            }
            else -> false
        }
    }

    /**
     * 未接来电历史提醒：通用文案、不含号码、不带任何接听/挂断动作。
     * 与正在响铃的来电通知使用不同的 tag/id，因此响铃通知撤下后它仍会留在通知栏；
     * 进程重启时由 [NotificationHistoryStore.restoreClientHistory] 静默恢复。
     */
    @Synchronized
    @JvmOverloads
    fun postMissedCall(
        context: Context,
        hostId: String,
        callId: String,
        postedAt: Long = System.currentTimeMillis(),
        restore: Boolean = false,
    ): Map<String, Any?> {
        val app = context.applicationContext
        if (!CallNotificationIdentity.ID_PATTERN.matches(hostId) ||
            !CallNotificationIdentity.ID_PATTERN.matches(callId)
        ) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "hostId/callId 只允许 1–64 位字母、数字与 _ . : -",
            )
        }
        val roles = RoleManager.get(app)
        roles.ensureInitialized()
        if (roles.roleOrNull() != Role.CLIENT) {
            throw TailPhoneException(
                if (roles.roleOrNull() == null) ErrorCodes.ROLE_REQUIRED else ErrorCodes.ROLE_FORBIDDEN,
                "仅主控角色可展示未接来电提醒；被控/未托管角色一律拒绝",
            )
        }
        if (!roles.acceptsRole(Role.CLIENT)) {
            throw TailPhoneException(ErrorCodes.ROLE_SWITCHING, "角色正在切换或恢复，拒绝登记未接来电提醒")
        }
        NotificationChannels.ensure(app)
        val nm = app.getSystemService(NotificationManager::class.java)
        val postGranted = if (Build.VERSION.SDK_INT < 33) {
            true
        } else {
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        }
        val enabled = notificationsEnabled(app) && postGranted
        val tag = CallNotificationIdentity.missedTag(hostId, callId)
        val id = CallNotificationIdentity.missedNotificationId(hostId, callId)
        if (!enabled) {
            Log.w(TAG, "missed-call notification skipped: postGranted=$postGranted")
            return linkedMapOf(
                "ok" to false,
                "code" to if (!postGranted) "notification_denied" else "notifications_disabled",
                "tag" to tag,
                "notificationId" to id,
                "channel" to NotificationChannels.CHANNEL_MISSED_CALL,
                "notificationsEnabled" to enabled,
                "restored" to restore,
            )
        }
        val whenMs = postedAt.coerceAtLeast(1L)
        val title = "TailPhone 未接来电"
        val text = "点击查看"
        val contentIntent = NotificationChannels.launcherPendingIntent(
            context = app,
            data = CallNotificationIdentity.missedDataUri(hostId, callId),
            requestCode = CallNotificationIdentity.missedRequestCode(hostId, callId, "missed-open"),
        )
        val deleteIntent = NotificationDismissReceiver.pendingIntent(
            context = app,
            kind = NotificationHistoryStore.KIND_MISSED_CALL,
            hostId = hostId,
            eventId = callId,
            requestCode = CallNotificationIdentity.missedRequestCode(hostId, callId, "missed-dismiss"),
            dataUri = "tailphone://dismiss/" + CallNotificationIdentity.missedHash(hostId, callId),
        )
        // 新未接来电走 HIGH + 默认通知音；进程重启恢复的历史提醒走 LOW 静音历史渠道，
        // 避免每次启动都把旧未接来电重新响一遍。
        val channel = if (restore) NotificationChannels.CHANNEL_HISTORY else NotificationChannels.CHANNEL_MISSED_CALL
        val publicVersion = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setShowWhen(true)
            .setWhen(whenMs)
            .build()
        val builder = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            // 与短信一致：给国产 ROM 一个明确的 HIGH priority 提示（渠道 importance 仍是权威）。
            .setPriority(if (restore) Notification.PRIORITY_LOW else Notification.PRIORITY_HIGH)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setOngoing(false)
            .setAutoCancel(false)
            .setOnlyAlertOnce(true)
            .setShowWhen(true)
            .setWhen(whenMs)
            .setContentIntent(contentIntent)
            .setDeleteIntent(deleteIntent)
        if (restore) {
            // 平台 Notification.Builder 没有 setSilent：显式覆盖为无声音/无振动。
            builder.setSound(null, null)
            builder.setVibrate(null)
            builder.setSubText("历史提醒")
        }
        try {
            nm?.notify(tag, id, builder.build())
        } catch (error: SecurityException) {
            throw TailPhoneException(
                "notification_denied",
                "系统拒绝发送未接来电提醒：${error.message ?: "SecurityException"}",
            )
        }
        NotificationHistoryStore.record(
            app,
            NotificationHistoryStore.KIND_MISSED_CALL,
            hostId,
            callId,
            whenMs,
        )
        Log.i(TAG, "missed-call notification posted restore=$restore")
        return linkedMapOf(
            "ok" to true,
            "tag" to tag,
            "notificationId" to id,
            "channel" to channel,
            "notificationsEnabled" to enabled,
            "restored" to restore,
        )
    }

    @JvmOverloads
    fun restoreMissedCall(context: Context, hostId: String, callId: String, postedAt: Long) {
        postMissedCall(context, hostId, callId, postedAt, restore = true)
    }

    /**
     * 进程刚启动时内存里的来电表必为空，旧的响铃通知上残留的「接听/挂断」动作
     * 已经无法通过代次/会话校验（会 fail-closed 拒绝）。这里只撤掉残留的响铃通知，
     * 不动短信与未接来电历史提醒。新的来电信令到来后会重新登记。
     */
    @Synchronized
    fun cancelStaleRinging(context: Context) {
        val app = context.applicationContext
        calls.clear()
        answerGrants.clear()
        NativeCallActionBus.clearPendingAnswers()
        val nm = app.getSystemService(NotificationManager::class.java) ?: return
        try {
            for (active in nm.activeNotifications) {
                val channel = active.notification.channelId
                if (channel == NotificationChannels.CHANNEL_INCOMING_CALL ||
                    channel == NotificationChannels.CHANNEL_INCOMING_CALL_QUIET
                ) {
                    nm.cancel(active.tag, active.id)
                }
            }
        } catch (_: Throwable) {
        }
        broadcastChanged(app)
    }

    /**
     * 一次性 answer grant（进程内，10s TTL，绑定 hostId/callId/sessionId）。
     * 必须由 [handleAction] 在校验 ANSWER 通过后生成；MainActivity 只认 grant，不信任外部 Intent 自报的 action。
     */
    @Synchronized
    fun issueAnswerGrant(hostId: String, callId: String, sessionId: String?): String {
        return answerGrants.issue(hostId, callId, sessionId)
    }

    /** 校验并消费 grant；无论成功与否 token 都一次性失效。 */
    @Synchronized
    fun consumeAnswerGrant(token: String?, hostId: String, callId: String, sessionId: String?): Boolean {
        return answerGrants.consume(token, hostId, callId, sessionId)
    }

    private fun revokeAnswerGrants(hostId: String, callId: String) {
        answerGrants.revoke(hostId, callId)
    }

    /**
     * 把通过校验的 answer 交给 MainActivity：Intent 只多带一次性 grant token。
     * 原生层不声称已完成接听；Dart 收到后才会执行 acceptCall / 通话 UI。
     */
    fun openCallInApp(
        context: Context,
        hostId: String,
        callId: String,
        action: String,
        sessionId: String? = null,
        answerGrant: String? = null,
    ) {
        val app = context.applicationContext
        val intent = Intent(app, MainActivity::class.java).apply {
            this.action = MainActivity.ACTION_OPEN_CALL
            data = Uri.parse(CallNotificationIdentity.dataUri(hostId, callId, action, sessionId))
            putExtra(EXTRA_HOST_ID, hostId)
            putExtra(EXTRA_CALL_ID, callId)
            putExtra(EXTRA_SESSION_ID, sessionId)
            putExtra(MainActivity.EXTRA_CALL_ACTION, action)
            if (answerGrant != null) putExtra(EXTRA_ANSWER_GRANT, answerGrant)
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        try {
            app.startActivity(intent)
        } catch (_: Throwable) {
            // 个别 ROM 在后台限制启动 Activity：grant 会自然过期，无 UI 且无免验证入口（fail-closed）。
        }
    }

    /** 取消所有非前台服务通知并清空来电表（保留正在运行的前台服务常驻通知）。 */
    @Synchronized
    fun cancelAllNonForeground(context: Context): Int {
        val app = context.applicationContext
        calls.clear()
        answerGrants.clear()
        NativeCallActionBus.clearPendingAnswers()
        NotificationHistoryStore.clear(app)
        val cancelled = cancelNonForegroundInternal(app)
        broadcastChanged(app)
        return cancelled
    }

    /** 角色切换/恢复/停用：清空来电表并 cancelAll（调用前已停止前台服务）。 */
    @Synchronized
    fun clearAll(context: Context) {
        val app = context.applicationContext
        calls.clear()
        answerGrants.clear()
        NativeCallActionBus.clearPendingAnswers()
        NotificationHistoryStore.clear(app)
        try {
            app.getSystemService(NotificationManager::class.java)?.cancelAll()
        } catch (_: Throwable) {
        }
        broadcastChanged(app)
    }

    private fun cancelNonForegroundInternal(app: Context): Int {
        val nm = app.getSystemService(NotificationManager::class.java) ?: return 0
        var cancelled = 0
        try {
            for (active in nm.activeNotifications) {
                if (active.id == NotificationChannels.FGS_ID_CONTROLLER || active.id == NotificationChannels.FGS_ID_HOST) continue
                nm.cancel(active.tag, active.id)
                cancelled++
            }
        } catch (_: Throwable) {
        }
        return cancelled
    }

    private fun notificationsEnabled(app: Context): Boolean {
        return try {
            app.getSystemService(NotificationManager::class.java)?.areNotificationsEnabled() ?: false
        } catch (_: Throwable) {
            false
        }
    }

    private fun broadcastChanged(app: Context) {
        try {
            app.sendBroadcast(Intent(ACTION_CALLS_CHANGED).setPackage(app.packageName))
        } catch (_: Throwable) {
        }
    }

    /**
     * 来电号码清洗：去掉控制字符、合并空白、最多 48 个 code point（先截断原始长度）。
     * 空值/全空白 → [UNKNOWN_CALLER]。
     * 清洗结果只用于应用内 UI 展示，**绝不**进入通知字段、data URI、extras 或日志。
     */
    private fun sanitizeCallerNumber(raw: String): String {
        val limited = raw.take(MAX_RAW_CALLER_LENGTH)
        val builder = StringBuilder()
        var count = 0
        var index = 0
        while (index < limited.length && count < MAX_DISPLAY_CALLER_CODEPOINTS) {
            val cp = limited.codePointAt(index)
            index += Character.charCount(cp)
            if (Character.isISOControl(cp)) continue
            builder.appendCodePoint(cp)
            count += 1
        }
        val cleaned = builder.toString().trim().replace(WHITESPACE, " ")
        return cleaned.ifEmpty { UNKNOWN_CALLER }
    }

    private fun buildCallNotification(app: Context, record: IncomingCallRecord): Notification {
        val channel = if (record.ringingChannel) {
            NotificationChannels.CHANNEL_INCOMING_CALL
        } else {
            NotificationChannels.CHANNEL_INCOMING_CALL_QUIET
        }
        val hostId = record.hostId
        val callId = record.callId
        val sessionId = record.sessionId

        // contentIntent：MainActivity 普通入口（ACTION_MAIN/LAUNCHER），不带业务 extras。
        // 是否验证由 MainActivity/AppLock 根据 60s/冷启动/锁屏状态决定。
        val contentIntent = NotificationChannels.launcherPendingIntent(
            context = app,
            data = CallNotificationIdentity.dataUri(hostId, callId, CallNotificationIdentity.ACTION_OPEN, sessionId),
            requestCode = CallNotificationIdentity.requestCode(hostId, callId, CallNotificationIdentity.ACTION_OPEN, sessionId),
        )

        val answerIntent = Intent(app, CallActionReceiver::class.java).apply {
            action = CallActionReceiver.ACTION_ANSWER
            data = Uri.parse(CallNotificationIdentity.dataUri(hostId, callId, CallNotificationIdentity.ACTION_ANSWER, sessionId))
            putExtra(EXTRA_HOST_ID, hostId)
            putExtra(EXTRA_CALL_ID, callId)
            putExtra(EXTRA_SESSION_ID, sessionId)
        }
        val answerPending = PendingIntent.getBroadcast(
            app,
            CallNotificationIdentity.requestCode(hostId, callId, CallNotificationIdentity.ACTION_ANSWER, sessionId),
            answerIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val declineIntent = Intent(app, CallActionReceiver::class.java).apply {
            action = CallActionReceiver.ACTION_DECLINE
            data = Uri.parse(CallNotificationIdentity.dataUri(hostId, callId, CallNotificationIdentity.ACTION_DECLINE, sessionId))
            putExtra(EXTRA_HOST_ID, hostId)
            putExtra(EXTRA_CALL_ID, callId)
            putExtra(EXTRA_SESSION_ID, sessionId)
        }
        val declinePending = PendingIntent.getBroadcast(
            app,
            CallNotificationIdentity.requestCode(hostId, callId, CallNotificationIdentity.ACTION_DECLINE, sessionId),
            declineIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        // 通知**绝不**包含号码：标题固定为「TailPhone 来电」，正文是通用提示。
        // 号码只出现在应用内 UI（call_page / incoming_page），不进标题/正文/extras/data URI/ticker/日志。
        //
        // 可见性用 PRIVATE 而不是 SECRET：SECRET 的语义是「安全锁屏上完全不展示这条通知的任何部分」，
        // 连「接听 / 挂断」动作按钮都不会渲染——通知接听会直接失效，这比「不显示号码」严重得多。
        // PRIVATE 才是我们要的取舍：横幅与动作在锁屏可见，但内容为空（号码只在应用内 UI）。
        // 安全锁屏只渲染 publicVersion，非安全锁屏渲染本体，两者都只有通用文案。
        // 不设置 fullScreenIntent（由产品决定只用 HIGH 渠道 heads-up；避免任何免验证入口）。
        // 测试来电使用同一渠道/同一响铃行为，但明确标为「测试」，且不带任何接听/挂断动作，
        // 避免把合成事件误当成真实来电去下发 answer_call / hangup。
        val title = if (record.isTest) "TailPhone 测试来电" else "TailPhone 来电"
        val text = if (record.isTest) "测试通知 · 点击查看" else "点击接听或拒绝"
        val publicVersion = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setShowWhen(false)
            .build()
        val builder = Notification.Builder(app, channel)
            .setSmallIcon(R.drawable.ic_phone)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            .setPriority(Notification.PRIORITY_HIGH)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(publicVersion)
            .setOngoing(true)
            .setAutoCancel(false)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(contentIntent)
        if (!record.isTest) {
            // 动作按钮保留（接听/拒绝本身不带号码），锁屏仍可操作。
            builder.addAction(Notification.Action.Builder(null, "接听", answerPending).build())
            builder.addAction(Notification.Action.Builder(null, "挂断", declinePending).build())
        }
        return builder.build()
    }

    private const val MAX_RAW_CALLER_LENGTH = 256
    private const val MAX_DISPLAY_CALLER_CODEPOINTS = 48
}
