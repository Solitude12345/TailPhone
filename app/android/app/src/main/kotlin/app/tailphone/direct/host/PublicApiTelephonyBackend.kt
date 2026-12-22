package app.tailphone.direct.host

import android.Manifest
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.AccessNetworkConstants
import android.telephony.ServiceState
import android.telephony.SmsManager
import android.telephony.SmsMessage
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

/**
 * 只用公开 API 的电话后端（非特权）。
 *
 * 与 [TelephonyBackend] 的关系：
 *  - `id = "public-api"`、`privileged = false`、`displayName = "公开 API 模式"`；
 *  - 普通用户装上 App 后逐项授予运行时权限即可使用，不需要 ADB/Shizuku 激活；
 *  - 返回字段与 `bridge/telephony/TelephonyCore.java` 同名同义，便于控制面与客户端复用同一套解析。
 *
 * 与特权实现**无法对齐**的字段（客户端必须按降级语义处理，详见各字段注释）：
 *  - `call.number`：公开 API 拿不到远端号码，固定返回空串；
 *  - `call.phase` / `call.precise` / `call.subscriptionId`：只能拿到粗粒度通话状态，无法判断是哪张卡；
 *  - `subscriptions[].imsRegistered` / `imsRegistrationTech` / `wifiCallingEnabled` / `wifiCallingRegistered`：
 *    公开 API 无 IMS 注册查询入口，固定返回 `null` / `"unknown"`；
 *  - `media`：固定 `enabled = false`（无法采集通话语音）；
 *  - `switchCapability`：固定 `available = false`（无法切卡）；
 *  - `smsReceiver`：固定 `false`（本后端只处理发送回执，不推送新到短信事件）。
 *
 * 安全约定：
 *  - 本文件不写任何日志；[diagnostics] 只包含权限名、计数与状态字符串；
 *  - 异常消息绝不回显手机号、短信正文或验证码（系统异常原文一律不带出，只保留异常类名）；
 *  - 所有系统调用的异常都包装成 [TailPhoneException]，`details` 恒为 null。
 */
class PublicApiTelephonyBackend(private val context: Context) : TelephonyBackend {

    /** 只保留 Application Context，避免持有 Activity 造成泄漏。 */
    private val appContext: Context = context.applicationContext ?: context

    private val main = Handler(Looper.getMainLooper())

    private val telephony: TelephonyManager? = appContext.getSystemService(TelephonyManager::class.java)
    private val telecom: TelecomManager? = appContext.getSystemService(TelecomManager::class.java)
    private val subscriptionManager: SubscriptionManager? =
        appContext.getSystemService(SubscriptionManager::class.java)

    private val sequence = AtomicLong(0L)
    private val epoch: String = UUID.randomUUID().toString()

    /** 短信回执广播 action：每个后端实例独立，避免与其他进程/实例串台。 */
    private val sentAction = "app.tailphone.direct.PUBLIC_API.SMS_SENT.$epoch"
    private val deliveredAction = "app.tailphone.direct.PUBLIC_API.SMS_DELIVERED.$epoch"

    /** PendingIntent requestCode 单调递增，保证每个分片/阶段都是独立的 PendingIntent。 */
    private val receiptRequestCodes = AtomicLong(1L)

    @Volatile
    private var listener: TelephonyBackendListener? = null

    @Volatile
    private var started = false

    @Volatile
    private var callListenerRegistered = false

    @Volatile
    private var receiptReceiverRegistered = false

    @Volatile
    private var lastError: String? = null

    /** 粗粒度通话状态（TelephonyManager.CALL_STATE_*），由 TelephonyCallback 与 status 刷新。 */
    @Volatile
    private var coarseCallState: Int = TelephonyManager.CALL_STATE_IDLE

    @Volatile
    private var callStateAt: Long = System.currentTimeMillis()

    private var callCallback: TelephonyCallback? = null

    private val receiptReceiver = object : BroadcastReceiver() {
        override fun onReceive(receiverContext: Context?, intent: Intent?) {
            handleReceipt(intent, resultCode)
        }
    }

    override val id: String = "public-api"

    override val displayName: String = "公开 API 模式"

    override val privileged: Boolean = false

    /**
     * 动态能力：每次读取都按**当前**运行时权限计算，不在 [start] 里冻结。
     * 规则见 [computeCapabilities]。
     */
    override val capabilities: Set<String>
        get() = computeCapabilities()

    // ------------------------------------------------------------------ 生命周期

    @Synchronized
    override fun start(listener: TelephonyBackendListener) {
        // 重复调用是幂等的：只替换投递目标，不重复注册系统回调。
        this.listener = listener
        if (started) return
        started = true
        lastError = null
        refreshCoarseCallState()
        runOnMain { registerCallStateListener() }
        runOnMain { registerReceiptReceiver() }
    }

    /**
     * 停止事件投递与采集；实例保留以便同一会话内 [start] 恢复。
     *
     * 与 `TelephonyCore.disconnect()` 一致：listener 引用保留，因此 [TelephonyBackendListener.markAttempt]
     * 的幂等占位仍然可用，`send` / `dial` 不会因为一次 stop 就变成“未启动”。
     */
    @Synchronized
    override fun stop() {
        if (!started) return
        started = false
        runOnMain { unregisterCallStateListener() }
        runOnMain { unregisterReceiptReceiver() }
    }

    // ------------------------------------------------------------------ 请求分发

    @Synchronized
    override fun request(op: String, args: Map<String, Any?>): JSONObject {
        if (op !in TelephonyOps.ALL) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "未知电话操作：$op")
        }
        if (op in TelephonyOps.PRIVILEGED_ONLY) {
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "「${TelephonyOps.describe(op)}」需要特权模式（ADB/Shizuku），公开 API 模式无法提供",
            )
        }
        val available = capabilities
        if (op !in available) {
            val missing = requiredPermissions(op)
                .filterNot { granted(it) }
                .map { permissionLabel(it) }
            // 通话记录缺权限必须**如实**报 permission_required 并列出缺失权限：
            // 静默返回空列表会被主控当成「这台设备没有任何通话」，属于误导性降级。
            if (op == TelephonyOps.CALL_LOG) {
                throw TailPhoneException(
                    PERMISSION_REQUIRED,
                    "「${TelephonyOps.describe(op)}」缺少运行时权限：${missing.joinToString("、")}",
                    linkedMapOf(
                        "missingPermissions" to requiredPermissions(op).filterNot { granted(it) },
                    ),
                )
            }
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "「${TelephonyOps.describe(op)}」缺少运行时权限：${missing.joinToString("、")}",
            )
        }
        return when (op) {
            TelephonyOps.STATUS -> status()
            TelephonyOps.HISTORY -> history(args)
            TelephonyOps.CALL_LOG -> callLog(args)
            TelephonyOps.SEND -> send(args)
            TelephonyOps.DIAL -> dial(args)
            TelephonyOps.ANSWER -> answer()
            TelephonyOps.HANGUP -> hangup()
            else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "未知电话操作：$op")
        }
    }

    // ------------------------------------------------------------------ status

    /** 与 `TelephonyCore.execute("status")` 同名同义；公开 API 模式下 call/media/switchCapability 为降级值。 */
    private fun status(): JSONObject {
        refreshCoarseCallState()
        return json(
            "call" to callSnapshot(),
            "subscriptions" to subscriptions(),
            "battery" to battery(),
            "highestSmsId" to highestSmsId(),
            // 公开 API 模式不注册 SMS_RECEIVED（不在本后端的 op 范围内），新短信需由上层用 history 轮询。
            "smsReceiver" to false,
            "callListener" to callListenerRegistered,
            "switchCapability" to json(
                "method" to "none",
                "available" to false,
                "locked" to isDeviceLocked(),
                "reason" to "公开 API 模式无法切换 SIM 配置，需要特权模式（ADB/Shizuku）",
            ),
            "media" to json(
                "enabled" to false,
                "sampleRate" to 16000,
                "channels" to 1,
                "encoding" to "s16le",
                "downlinkSource" to "none",
                "reason" to "公开 API 无法采集通话语音，需要特权模式（ADB/Shizuku）",
            ),
        ).apply {
            // 本机存储：被控端「托管概览」的存储行直接读电话层 status（`getHostTelephonyStatus`
            // 的 statusJson），而不是 Direct v3 的 statusToProtocol，所以两个出口都要带。
            // 字段名与协议路径、Dart 侧完全一致；取不到就不写（老端按「未知」处理，不显示 0 B）。
            storageFields()?.let { (total, free) ->
                put("storageTotalBytes", total)
                put("storageFreeBytes", free)
            }
        }
    }

    /**
     * data 分区总量/可用量；任何异常或读数不自洽都返回 null（存储是可选诊断信息，
     * 绝不能让整条 status 失败，也不能上报 `free > total` 这种会被 Dart 丢弃的读数）。
     */
    private fun storageFields(): Pair<Long, Long>? = runCatching {
        val stat = StatFs(Environment.getDataDirectory().absolutePath)
        val total = stat.totalBytes
        val free = stat.availableBytes
        if (total > 0L && free in 0L..total) total to free else null
    }.getOrNull()

    /** 粗粒度通话快照；字段名与 `TelephonyCore.callSnapshot()` 一致。 */
    private fun callSnapshot(): JSONObject {
        val coarse = coarseCallState
        val state = when (coarse) {
            TelephonyManager.CALL_STATE_RINGING -> "ringing"
            TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
            else -> "idle"
        }
        val phase = when (coarse) {
            TelephonyManager.CALL_STATE_RINGING -> "incoming"
            TelephonyManager.CALL_STATE_OFFHOOK -> "active"
            else -> "idle"
        }
        return json(
            "state" to state,
            // 公开 API 拿不到远端号码，固定空串（不是 null，避免客户端解析类型变化）。
            "number" to "",
            "at" to callStateAt,
            // 粗粒度状态下无法判断是哪张卡的呼叫。
            "subscriptionId" to JSONObject.NULL,
            "phase" to phase,
            "precise" to false,
            "foreground" to if (coarse == TelephonyManager.CALL_STATE_OFFHOOK) "active" else "idle",
            "background" to "idle",
            "ringing" to if (coarse == TelephonyManager.CALL_STATE_RINGING) "incoming" else "idle",
            "disconnectCause" to JSONObject.NULL,
            "preciseDisconnectCause" to JSONObject.NULL,
            "imsDisconnectCause" to JSONObject.NULL,
        )
    }

    /** 电量：与 `ShellPlatform.queryBattery()` 相同的粘性广播读取。 */
    private fun battery(): JSONObject? = try {
        val sticky = appContext.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        if (sticky == null) {
            null
        } else {
            val level = sticky.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
            val scale = sticky.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
            val status = sticky.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
            val plugged = sticky.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0)
            val temperature = sticky.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
            val percent = if (level >= 0 && scale > 0) Math.round(level * 100f / scale) else -1
            val pluggedType = when {
                plugged and BatteryManager.BATTERY_PLUGGED_AC != 0 -> "ac"
                plugged and BatteryManager.BATTERY_PLUGGED_USB != 0 -> "usb"
                plugged and BatteryManager.BATTERY_PLUGGED_WIRELESS != 0 -> "wireless"
                else -> "none"
            }
            json(
                "level" to if (percent >= 0) percent else JSONObject.NULL,
                "charging" to (status == BatteryManager.BATTERY_STATUS_CHARGING),
                "full" to (status == BatteryManager.BATTERY_STATUS_FULL),
                "plugged" to (plugged != 0),
                "pluggedType" to pluggedType,
            ).apply {
                if (temperature != Int.MIN_VALUE) {
                    put("temperatureC", Math.round(temperature.toDouble()) / 10.0)
                }
            }
        }
    } catch (_: Throwable) {
        null
    }

    /** 短信库最大 id；无 READ_SMS 时返回 0（调用方不应在缺权限时依赖该字段）。 */
    private fun highestSmsId(): Long {
        if (!granted(Manifest.permission.READ_SMS)) return 0L
        return try {
            appContext.contentResolver
                .query(SMS_URI, arrayOf("_id"), null, null, "_id DESC LIMIT 1")
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getLong(0) else 0L }
                ?: 0L
        } catch (_: Throwable) {
            0L
        }
    }

    // ------------------------------------------------------------------ history

    /** 与 `TelephonyCore.history()` 相同的分页参数与返回结构。 */
    private fun history(args: Map<String, Any?>): JSONObject {
        ensureFields(args, "limit", "beforeId", "afterId")
        if (args.containsKey("beforeId") && args.containsKey("afterId")) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "beforeId 与 afterId 只能二选一")
        }
        val limit = (optionalBoundedLong(args, "limit", 1L, 100L) ?: 50L).toInt()
        val before = optionalBoundedLong(args, "beforeId", 1L, Long.MAX_VALUE) ?: Long.MAX_VALUE
        val after = optionalBoundedLong(args, "afterId", 0L, Long.MAX_VALUE) ?: 0L
        val ascending = args.containsKey("afterId")
        val sortOrder = "_id " + (if (ascending) "ASC" else "DESC") + " LIMIT " + (limit + 1)

        val rows = JSONArray()
        var next = 0L
        try {
            appContext.contentResolver.query(
                SMS_URI,
                SMS_COLUMNS,
                "_id < ? AND _id > ?",
                arrayOf(before.toString(), after.toString()),
                sortOrder,
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndex("_id")
                val addressIndex = cursor.getColumnIndex("address")
                val bodyIndex = cursor.getColumnIndex("body")
                val dateIndex = cursor.getColumnIndex("date")
                val typeIndex = cursor.getColumnIndex("type")
                val subIndex = cursor.getColumnIndex("sub_id")
                while (cursor.moveToNext()) {
                    if (rows.length() == limit) {
                        // 与特权实现一致：nextId 指向本页最后一条，下一页用 beforeId 续读。
                        next = rows.getJSONObject(rows.length() - 1).getLong("id")
                        break
                    }
                    rows.put(
                        json(
                            "id" to if (idIndex < 0) 0L else cursor.getLong(idIndex),
                            "number" to if (addressIndex < 0 || cursor.isNull(addressIndex)) "" else cursor.getString(addressIndex),
                            "body" to if (bodyIndex < 0 || cursor.isNull(bodyIndex)) "" else cursor.getString(bodyIndex),
                            "date" to if (dateIndex < 0 || cursor.isNull(dateIndex)) 0L else cursor.getLong(dateIndex),
                            "type" to if (typeIndex < 0 || cursor.isNull(typeIndex)) 0 else cursor.getInt(typeIndex),
                            "subscriptionId" to if (subIndex < 0 || cursor.isNull(subIndex)) -1 else cursor.getInt(subIndex),
                        ),
                    )
                }
            }
        } catch (error: SecurityException) {
            throw TailPhoneException(ErrorCodes.ACTIVATION_REQUIRED, "缺少读取短信的权限，无法读取短信记录", null, error)
        } catch (error: Throwable) {
            throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "读取短信记录失败（细节已省略，避免泄漏正文）", null, error)
        }
        return json("messages" to rows, "nextId" to next)
    }

    // ------------------------------------------------------------------ call_log

    /**
     * 系统通话记录（`content://call_log/calls`）。返回结构与特权实现
     * `TelephonyCore.callLog()` 逐字一致：`{calls:[{id,number,date,duration,type,subscriptionId}],nextId}`。
     *
     * 分页语义与 [history] 相同：
     *  - 固定倒序 `_id DESC`，只向前翻页（有 `beforeId` 时 `_id < ?`）；
     *  - 查询取 `limit + 1` 行，多出的一行只用于让控制面判断 `hasMore`；
     *  - `nextId` = 本页最后一条的 `_id`，下一页用 `beforeId` 续读。
     *
     * 隐私：本方法只读通话记录的号码/时长/类型，不写任何日志；
     * 异常消息一律不回显号码（系统异常原文可能带号码，故只保留类名）。
     */
    private fun callLog(args: Map<String, Any?>): JSONObject {
        // 字段白名单与特权侧 `Wire.fields(args, "limit", "beforeId")` 一致。
        ensureFields(args, "limit", "beforeId")
        val limit = (optionalBoundedLong(args, "limit", 1L, 100L) ?: 50L).toInt()
        val before = optionalBoundedLong(args, "beforeId", 1L, Long.MAX_VALUE)
        val sortOrder = "_id DESC LIMIT " + (limit + 1)
        val selection = if (before != null) "_id < ?" else null
        val selectionArgs = if (before != null) arrayOf(before.toString()) else null

        val rows = JSONArray()
        var next = 0L
        try {
            appContext.contentResolver.query(
                CALL_LOG_URI,
                CALL_LOG_COLUMNS,
                selection,
                selectionArgs,
                sortOrder,
            )?.use { cursor ->
                val idIndex = cursor.getColumnIndex("_id")
                val numberIndex = cursor.getColumnIndex("number")
                val dateIndex = cursor.getColumnIndex("date")
                val durationIndex = cursor.getColumnIndex("duration")
                val typeIndex = cursor.getColumnIndex("type")
                val subIndex = cursor.getColumnIndex("subscription_id")
                while (cursor.moveToNext()) {
                    if (rows.length() == limit) {
                        // 与特权实现一致：nextId 指向本页最后一条，下一页用 beforeId 续读。
                        next = rows.getJSONObject(rows.length() - 1).getLong("id")
                        break
                    }
                    rows.put(
                        json(
                            "id" to if (idIndex < 0) 0L else cursor.getLong(idIndex),
                            "number" to if (numberIndex < 0 || cursor.isNull(numberIndex)) "" else cursor.getString(numberIndex),
                            "date" to if (dateIndex < 0 || cursor.isNull(dateIndex)) 0L else cursor.getLong(dateIndex),
                            "duration" to if (durationIndex < 0 || cursor.isNull(durationIndex)) 0L else cursor.getLong(durationIndex),
                            "type" to if (typeIndex < 0 || cursor.isNull(typeIndex)) 0 else cursor.getInt(typeIndex),
                            "subscriptionId" to if (subIndex < 0 || cursor.isNull(subIndex)) -1 else cursor.getInt(subIndex),
                        ),
                    )
                }
            }
        } catch (error: SecurityException) {
            // 权限在查询过程中被撤销（或厂商 ROM 额外校验）时同样如实上报，不吞异常。
            throw TailPhoneException(
                PERMISSION_REQUIRED,
                "缺少读取通话记录的权限：读取通话记录",
                linkedMapOf("missingPermissions" to listOf(Manifest.permission.READ_CALL_LOG)),
                error,
            )
        } catch (error: Throwable) {
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "读取通话记录失败（${error.javaClass.simpleName}；系统异常原文已省略，避免泄漏号码）",
                null,
                error,
            )
        }
        return json("calls" to rows, "nextId" to next)
    }

    // ------------------------------------------------------------------ send

    /** 与 `TelephonyCore.execute("send")` 相同的返回结构；回执改用显式广播 PendingIntent。 */
    private fun send(args: Map<String, Any?>): JSONObject {
        ensureFields(args, "number", "body", "subscriptionId")
        val number = validatedNumber(args)
        val body = validatedBody(args)
        val subscriptionId = requireActiveSubscription(args, allowDefault = true)
        val attempt = attemptId(args)
        // 幂等：必须在真正提交短信之前占位，重复请求直接拒绝。
        markAttempt(attempt)

        val sms = smsManagerFor(subscriptionId)
        val parts = try {
            sms.divideMessage(body)
        } catch (error: Throwable) {
            throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "短信内容无法切分（细节已省略）", null, error)
        }
        if (parts.isEmpty()) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "短信正文切分结果为空，拒绝提交")
        }
        val sentIntents = ArrayList<PendingIntent>(parts.size)
        val deliveredIntents = ArrayList<PendingIntent>(parts.size)
        for (index in parts.indices) {
            sentIntents.add(receipt(sentAction, attempt, index, parts.size))
            deliveredIntents.add(receipt(deliveredAction, attempt, index, parts.size))
        }
        try {
            sms.sendMultipartTextMessage(number, null, parts, sentIntents, deliveredIntents)
        } catch (error: Throwable) {
            // 系统异常原文可能包含目标号码，连 cause 一起丢弃，只保留异常类名。
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "短信提交失败（${error.javaClass.simpleName}；系统异常原文已省略，避免泄漏号码；结果未知，请勿自动重试）",
            )
        }
        return json(
            "accepted" to true,
            "parts" to parts.size,
            "status" to "submitted",
            "subscriptionId" to subscriptionId,
        )
    }

    private fun smsManagerFor(subscriptionId: Int): SmsManager {
        val base = appContext.getSystemService(SmsManager::class.java)
            ?: throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "设备不支持短信服务（SmsManager 不可用）")
        return try {
            base.createForSubscriptionId(subscriptionId)
        } catch (error: Throwable) {
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "无法为指定订阅创建 SmsManager（细节已省略）",
                null,
                error,
            )
        }
    }

    /** 显式广播（setPackage + 实例专属 action）的回执 PendingIntent，供动态注册的 receiver 接收。 */
    private fun receipt(action: String, attempt: String, part: Int, parts: Int): PendingIntent {
        val intent = Intent(action).apply {
            setPackage(appContext.packageName)
            putExtra(EXTRA_ATTEMPT_ID, attempt)
            putExtra(EXTRA_PART, part)
            putExtra(EXTRA_PARTS, parts)
        }
        val requestCode = receiptRequestCodes.getAndIncrement().toInt()
        return PendingIntent.getBroadcast(
            appContext,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /** 事件结构与 `TelephonyCore.receipt()` 一致：`{id, part, parts, resultCode, deliveryStatus, phase}`。 */
    private fun handleReceipt(intent: Intent?, resultCode: Int) {
        if (intent == null) return
        val phase = when (intent.action) {
            sentAction -> "sent"
            deliveredAction -> "delivered"
            else -> return
        }
        val attempt = intent.getStringExtra(EXTRA_ATTEMPT_ID) ?: return
        val part = intent.getIntExtra(EXTRA_PART, 0)
        val parts = intent.getIntExtra(EXTRA_PARTS, 0)
        var deliveryStatus = -1
        if (phase == "delivered") {
            try {
                val pdu = intent.getByteArrayExtra("pdu")
                if (pdu != null) {
                    val report = SmsMessage.createFromPdu(pdu, intent.getStringExtra("format"))
                    if (report != null) deliveryStatus = report.status
                }
            } catch (_: Throwable) {
                deliveryStatus = -1
            }
        }
        emit(
            "sms_status",
            json(
                "id" to attempt,
                "part" to part,
                "parts" to parts,
                "resultCode" to resultCode,
                "deliveryStatus" to deliveryStatus,
                "phase" to phase,
            ),
        )
    }

    // ------------------------------------------------------------------ dial

    /** 与 `TelephonyCore.execute("dial")` 相同的返回结构；公开 API 模式不要求先 media_prepare。 */
    private fun dial(args: Map<String, Any?>): JSONObject {
        ensureFields(args, "number", "subscriptionId")
        val number = validatedNumber(args)
        if (granted(Manifest.permission.READ_PHONE_STATE) &&
            currentCallState() != TelephonyManager.CALL_STATE_IDLE
        ) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "当前已有通话进行中，禁止重复拨号")
        }
        val subscriptionId = if (args.containsKey("subscriptionId")) {
            requireBoundedLong(args, "subscriptionId", 1L, Int.MAX_VALUE.toLong()).toInt()
        } else {
            -1
        }
        // 指定了 subId 就必须解析出对应的 PhoneAccountHandle，禁止静默回退到别的卡。
        val handle = if (subscriptionId > 0) resolvePhoneAccountHandle(subscriptionId) else null
        markAttempt(attemptId(args))

        val manager = telecom
            ?: throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "设备不支持电话服务（TelecomManager 不可用）")
        val extras = Bundle()
        if (handle != null) extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, handle)
        try {
            manager.placeCall(Uri.fromParts("tel", number, null), extras)
        } catch (error: Throwable) {
            // 系统异常原文可能包含目标号码，连 cause 一起丢弃，只保留异常类名。
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "拨号失败（${error.javaClass.simpleName}；系统异常原文已省略，避免泄漏号码）",
            )
        }
        return json(
            "accepted" to true,
            "subscriptionId" to if (subscriptionId > 0) subscriptionId else JSONObject.NULL,
        )
    }

    /** subId → PhoneAccountHandle：与 `TelephonyCore.mapPhoneAccounts()` 同样的映射与回退规则。 */
    private fun mapPhoneAccounts(): Map<Int, PhoneAccountHandle> {
        val manager = telecom ?: return emptyMap()
        val phone = telephony
        val result = HashMap<Int, PhoneAccountHandle>()
        val accounts = try {
            manager.callCapablePhoneAccounts
        } catch (_: Throwable) {
            null
        } ?: return result
        for (handle in accounts) {
            var mapped = -1
            try {
                mapped = phone?.getSubscriptionId(handle) ?: -1
            } catch (_: Throwable) {
                mapped = -1
            }
            if (mapped <= 0 &&
                handle.componentName?.flattenToShortString()?.contains("TelephonyConnectionService") == true
            ) {
                mapped = handle.id?.toIntOrNull() ?: -1
            }
            if (mapped > 0) result[mapped] = handle
        }
        return result
    }

    private fun resolvePhoneAccountHandle(subscriptionId: Int): PhoneAccountHandle {
        if (activeSubscriptions().none { it.subscriptionId == subscriptionId && it.simSlotIndex >= 0 }) {
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "目标 SIM 订阅（subId=$subscriptionId）未激活，禁止回退到其他卡拨号",
            )
        }
        return mapPhoneAccounts()[subscriptionId]
            ?: throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "未找到 subId=$subscriptionId 对应的 PhoneAccountHandle，禁止静默回退到错卡",
            )
    }

    // ------------------------------------------------------------------ answer / hangup

    // acceptRingingCall 自 API 29 起标记废弃，但公开 API 下非默认拨号器仍只能走它接听来电。
    @Suppress("DEPRECATION")
    private fun answer(): JSONObject {
        if (granted(Manifest.permission.READ_PHONE_STATE) &&
            currentCallState() != TelephonyManager.CALL_STATE_RINGING
        ) {
            throw TailPhoneException(ErrorCodes.CALL_NOT_FOUND, "当前没有响铃中的来电，无法接听")
        }
        val manager = telecom
            ?: throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "设备不支持电话服务（TelecomManager 不可用）")
        try {
            manager.acceptRingingCall()
        } catch (error: Throwable) {
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "接听来电失败（${error.javaClass.simpleName}）",
                null,
                error,
            )
        }
        return json("accepted" to true)
    }

    /** 与特权实现一致：`accepted` 是 `TelecomManager.endCall()` 的返回值，而不是恒为 true。 */
    @Suppress("DEPRECATION")
    private fun hangup(): JSONObject {
        val manager = telecom
            ?: throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "设备不支持电话服务（TelecomManager 不可用）")
        val ended = try {
            manager.endCall()
        } catch (error: Throwable) {
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "挂断失败（${error.javaClass.simpleName}）",
                null,
                error,
            )
        }
        return json("accepted" to ended)
    }

    // ------------------------------------------------------------------ 诊断

    override fun diagnostics(): Map<String, Any?> = linkedMapOf(
        "backend" to id,
        "displayName" to displayName,
        "privileged" to privileged,
        "started" to started,
        "callListener" to callListenerRegistered,
        "smsReceiptReceiver" to receiptReceiverRegistered,
        "capabilities" to capabilities.sorted(),
        "deniedPermissions" to REQUIRED_PERMISSIONS
            .distinct()
            .filterNot { granted(it) }
            .map { permissionLabel(it) },
        "activeSubscriptions" to activeSubscriptions().size,
        "callState" to coarseCallStateName(),
        "highestSmsId" to highestSmsId(),
        "lastError" to lastError,
    )

    // ------------------------------------------------------------------ 能力计算

    /**
     * 动态能力规则（全部基于**当前**运行时权限，每次读取都重新计算）：
     *  - `status`   ← `READ_PHONE_STATE`（没有它拿不到通话状态与订阅列表）；
     *  - `history`  ← `READ_SMS`；
     *  - `call_log` ← `READ_CALL_LOG`（与短信权限彼此独立，缺一不影响另一项）；
     *  - `send`     ← `SEND_SMS` + `READ_PHONE_STATE`（需要枚举已激活订阅，禁止静默回退到别的卡）；
     *  - `dial`     ← `CALL_PHONE` + `READ_PHONE_STATE`（需要解析 subId 对应的 PhoneAccountHandle）；
     *  - `answer`   ← `ANSWER_PHONE_CALLS`；
     *  - `hangup`   ← `ANSWER_PHONE_CALLS` + `READ_PHONE_STATE`（对指定通话生效需要通话状态）。
     *
     * `switch_profile` / `media_prepare` / `media_start` / `media_stop` 永远不在能力内。
     */
    private fun computeCapabilities(): Set<String> {
        val phoneState = granted(Manifest.permission.READ_PHONE_STATE)
        val readSms = granted(Manifest.permission.READ_SMS)
        val readCallLog = granted(Manifest.permission.READ_CALL_LOG)
        val sendSms = granted(Manifest.permission.SEND_SMS)
        val callPhone = granted(Manifest.permission.CALL_PHONE)
        val answerCalls = granted(Manifest.permission.ANSWER_PHONE_CALLS)

        val result = LinkedHashSet<String>()
        if (phoneState) result.add(TelephonyOps.STATUS)
        if (readSms) result.add(TelephonyOps.HISTORY)
        if (readCallLog) result.add(TelephonyOps.CALL_LOG)
        if (sendSms && phoneState) result.add(TelephonyOps.SEND)
        if (callPhone && phoneState) result.add(TelephonyOps.DIAL)
        if (answerCalls) result.add(TelephonyOps.ANSWER)
        if (answerCalls && phoneState) result.add(TelephonyOps.HANGUP)
        return result
    }

    private fun requiredPermissions(op: String): List<String> = when (op) {
        TelephonyOps.STATUS -> listOf(Manifest.permission.READ_PHONE_STATE)
        TelephonyOps.HISTORY -> listOf(Manifest.permission.READ_SMS)
        TelephonyOps.CALL_LOG -> listOf(Manifest.permission.READ_CALL_LOG)
        TelephonyOps.SEND -> listOf(Manifest.permission.SEND_SMS, Manifest.permission.READ_PHONE_STATE)
        TelephonyOps.DIAL -> listOf(Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE)
        TelephonyOps.ANSWER -> listOf(Manifest.permission.ANSWER_PHONE_CALLS)
        TelephonyOps.HANGUP -> listOf(Manifest.permission.ANSWER_PHONE_CALLS, Manifest.permission.READ_PHONE_STATE)
        else -> emptyList()
    }

    private fun permissionLabel(permission: String): String = when (permission) {
        Manifest.permission.READ_PHONE_STATE -> "电话状态"
        Manifest.permission.READ_SMS -> "读取短信"
        Manifest.permission.READ_CALL_LOG -> "读取通话记录"
        Manifest.permission.SEND_SMS -> "发送短信"
        Manifest.permission.CALL_PHONE -> "拨打电话"
        Manifest.permission.ANSWER_PHONE_CALLS -> "接听/挂断电话"
        else -> permission.substringAfterLast('.')
    }

    private fun granted(permission: String): Boolean =
        appContext.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    // ------------------------------------------------------------------ 订阅

    private fun activeSubscriptions(): List<SubscriptionInfo> {
        val manager = subscriptionManager ?: return emptyList()
        return try {
            manager.activeSubscriptionInfoList ?: emptyList()
        } catch (_: Throwable) {
            emptyList()
        }
    }

    /**
     * 目标订阅必须**已激活**，否则抛异常，绝不静默回退到其他卡。
     * 语义照抄 `TelephonyCore.requireActiveSubscription`。
     */
    private fun requireActiveSubscription(args: Map<String, Any?>, allowDefault: Boolean): Int {
        val subscriptionId = if (args.containsKey("subscriptionId")) {
            requireBoundedLong(args, "subscriptionId", 1L, Int.MAX_VALUE.toLong()).toInt()
        } else if (allowDefault) {
            try {
                SubscriptionManager.getDefaultSmsSubscriptionId()
            } catch (_: Throwable) {
                -1
            }
        } else {
            return -1
        }
        if (subscriptionId <= 0) {
            throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "未找到可用的默认短信订阅，禁止静默回退到其他卡",
            )
        }
        if (activeSubscriptions().any { it.subscriptionId == subscriptionId && it.simSlotIndex >= 0 }) {
            return subscriptionId
        }
        throw TailPhoneException(
            ErrorCodes.ACTIVATION_REQUIRED,
            "目标 SIM 订阅（subId=$subscriptionId）未激活，禁止静默回退到其他卡",
        )
    }

    /** 与 `TelephonyCore.subscriptions()` 同名同义；公开 API 只能枚举已激活订阅，IMS 相关字段为 null/unknown。 */
    private fun subscriptions(): JSONArray {
        val list = JSONArray()
        val active = activeSubscriptions()
        val accounts = mapPhoneAccounts()
        val storedNumbers = HashMap<Int, String>()
        for (info in active) {
            val stored = safeStoredNumber(info)
            if (stored.isNotEmpty()) storedNumbers[info.subscriptionId] = stored
        }
        for (info in active) {
            val subscriptionId = info.subscriptionId
            val slot = guarded(-1) { info.simSlotIndex }
            val isActive = slot >= 0
            val displayName = guarded("") { info.displayName?.toString().orEmpty() }
            val carrierName = guarded("") { info.carrierName?.toString().orEmpty() }
            val iccid = guarded("") { info.iccId?.trim().orEmpty() }
            val otherNumbers = storedNumbers
                .filterKeys { it != subscriptionId }
                .values
                .toSet()
            val (number, numberSource) = phoneNumberFor(info, isActive, otherNumbers)
            val cellular = cellularSnapshot(subscriptionId)
            list.put(
                json(
                    "id" to subscriptionId,
                    "slot" to if (isActive) slot else -1,
                    "label" to displayName.ifEmpty { carrierName.ifEmpty { "SIM $subscriptionId" } },
                    "active" to isActive,
                    "iccid" to iccid,
                    "displayName" to displayName,
                    "carrierName" to carrierName,
                    "mcc" to guarded("") { info.mccString ?: "" },
                    "mnc" to guarded("") { info.mncString ?: "" },
                    "phoneNumber" to number,
                    "phoneNumberSource" to numberSource,
                    "phoneAccountId" to (accounts[subscriptionId]?.id ?: JSONObject.NULL),
                    "cellularState" to cellular.state,
                    "cellularNetworkType" to cellular.networkType,
                    "signalLevel" to cellular.signalLevel,
                    "signalDbm" to cellular.signalDbm,
                    "iwlanRegistered" to cellular.iwlanRegistered,
                    // 公开 API 没有 IMS 注册查询入口（ImsMmTelManager 的实例获取是 SystemApi）。
                    "imsRegistered" to JSONObject.NULL,
                    "imsRegistrationTech" to "unknown",
                    "wifiCallingEnabled" to JSONObject.NULL,
                    "wifiCallingRegistered" to JSONObject.NULL,
                ),
            )
        }
        return list
    }

    private fun safeStoredNumber(info: SubscriptionInfo): String = guarded("") {
        @Suppress("DEPRECATION")
        info.number?.trim().orEmpty()
    }

    /** 与 `ShellPlatform.readPhoneNumber` 相同的来源优先级，但不做跨卡号码回退。 */
    @Suppress("DEPRECATION")
    private fun phoneNumberFor(
        info: SubscriptionInfo,
        active: Boolean,
        otherKnownNumbers: Set<String>,
    ): Pair<String, String> {
        val stored = safeStoredNumber(info)
        if (active) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val viaManager = guarded("") {
                    subscriptionManager?.getPhoneNumber(info.subscriptionId)?.trim().orEmpty()
                }
                if (viaManager.isNotEmpty() &&
                    (stored.isNotEmpty() || viaManager !in otherKnownNumbers)
                ) {
                    return viaManager to "subscription_manager"
                }
            }
            val line1 = guarded("") {
                telephony?.createForSubscriptionId(info.subscriptionId)?.line1Number?.trim().orEmpty()
            }
            if (line1.isNotEmpty() && (stored.isNotEmpty() || line1 !in otherKnownNumbers)) {
                return line1 to "line1"
            }
        }
        if (stored.isNotEmpty()) return stored to "sub_info"
        return "" to "none"
    }

    private class CellularSnapshot(
        val state: String,
        val networkType: String,
        val iwlanRegistered: Boolean?,
        val signalLevel: Int?,
        val signalDbm: Int?,
    )

    // NetworkRegistrationInfo.isRegistered 已废弃，但公开 API 仍只能用它判断注册状态。
    @Suppress("DEPRECATION")
    private fun cellularSnapshot(subscriptionId: Int): CellularSnapshot {
        var state = "unknown"
        var networkType = "UNKNOWN"
        var iwlan: Boolean? = null
        var signalLevel: Int? = null
        var signalDbm: Int? = null
        val subManager = telephony?.let { manager ->
            try {
                manager.createForSubscriptionId(subscriptionId)
            } catch (_: Throwable) {
                null
            }
        } ?: return CellularSnapshot(state, networkType, iwlan, signalLevel, signalDbm)

        try {
            val serviceState = subManager.serviceState
            if (serviceState != null) {
                state = serviceStateName(serviceState.state)
                var foundIwlan = false
                var wwan = TelephonyManager.NETWORK_TYPE_UNKNOWN
                for (registration in serviceState.networkRegistrationInfoList) {
                    if (registration.transportType == AccessNetworkConstants.TRANSPORT_TYPE_WLAN &&
                        registration.isRegistered
                    ) {
                        foundIwlan = true
                    }
                    if (registration.transportType == AccessNetworkConstants.TRANSPORT_TYPE_WWAN &&
                        registration.isRegistered &&
                        registration.accessNetworkTechnology > 0
                    ) {
                        wwan = registration.accessNetworkTechnology
                    }
                }
                iwlan = foundIwlan
                networkType = when {
                    wwan > 0 -> networkTypeName(wwan)
                    foundIwlan -> "IWLAN"
                    else -> "UNKNOWN"
                }
            }
        } catch (_: Throwable) {
            // 缺权限或调制解调器异常时保持降级值。
        }

        try {
            val strength = subManager.signalStrength
            if (strength != null) {
                val level = strength.level
                if (level in 0..4) signalLevel = level
                var best = Int.MIN_VALUE
                for (cell in strength.cellSignalStrengths) {
                    val dbm = cell.dbm
                    if (dbm < 0 && dbm > -150 && dbm > best) best = dbm
                }
                if (best != Int.MIN_VALUE) signalDbm = best
            }
        } catch (_: Throwable) {
            // 同上：拿不到信号强度时保持 null。
        }
        return CellularSnapshot(state, networkType, iwlan, signalLevel, signalDbm)
    }

    private fun serviceStateName(state: Int): String = when (state) {
        ServiceState.STATE_IN_SERVICE -> "in_service"
        ServiceState.STATE_OUT_OF_SERVICE -> "out_of_service"
        ServiceState.STATE_EMERGENCY_ONLY -> "emergency_only"
        ServiceState.STATE_POWER_OFF -> "power_off"
        else -> "unknown"
    }

    private fun networkTypeName(type: Int): String = when (type) {
        TelephonyManager.NETWORK_TYPE_NR -> "NR"
        TelephonyManager.NETWORK_TYPE_LTE -> "LTE"
        TelephonyManager.NETWORK_TYPE_IWLAN -> "IWLAN"
        TelephonyManager.NETWORK_TYPE_HSPAP,
        TelephonyManager.NETWORK_TYPE_HSPA,
        TelephonyManager.NETWORK_TYPE_UMTS,
        -> "3G"
        TelephonyManager.NETWORK_TYPE_EDGE,
        TelephonyManager.NETWORK_TYPE_GPRS,
        TelephonyManager.NETWORK_TYPE_GSM,
        -> "2G"
        else -> if (type > 0) "NET_$type" else "UNKNOWN"
    }

    // ------------------------------------------------------------------ 通话状态采集

    // getCallState 自 API 31 起废弃（推荐 getCallStateForSubscription），但后者需要额外权限且不覆盖跨卡汇总。
    @Suppress("DEPRECATION")
    private fun currentCallState(): Int = try {
        telephony?.callState ?: TelephonyManager.CALL_STATE_IDLE
    } catch (_: Throwable) {
        TelephonyManager.CALL_STATE_IDLE
    }

    private fun refreshCoarseCallState() {
        val current = currentCallState()
        if (current != coarseCallState) {
            coarseCallState = current
            callStateAt = System.currentTimeMillis()
        }
    }

    private fun coarseCallStateName(): String = when (coarseCallState) {
        TelephonyManager.CALL_STATE_RINGING -> "ringing"
        TelephonyManager.CALL_STATE_OFFHOOK -> "offhook"
        else -> "idle"
    }

    private fun registerCallStateListener() {
        val manager = telephony
        if (manager == null) {
            lastError = "设备不支持电话服务（TelephonyManager 不可用）"
            return
        }
        if (!granted(Manifest.permission.READ_PHONE_STATE)) {
            // 无 READ_PHONE_STATE：注册必然失败，status 仍可返回电量等降级信息。
            return
        }
        if (callCallback != null) return
        val callback = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
            override fun onCallStateChanged(state: Int) {
                if (state == coarseCallState) return
                coarseCallState = state
                callStateAt = System.currentTimeMillis()
                emit("call", callSnapshot())
            }
        }
        try {
            manager.registerTelephonyCallback(appContext.mainExecutor, callback)
            callCallback = callback
            callListenerRegistered = true
            lastError = null
        } catch (error: Throwable) {
            callListenerRegistered = false
            lastError = "注册通话状态回调失败（${error.javaClass.simpleName}）"
        }
    }

    private fun unregisterCallStateListener() {
        val callback = callCallback ?: return
        callCallback = null
        callListenerRegistered = false
        try {
            telephony?.unregisterTelephonyCallback(callback)
        } catch (_: Throwable) {
            // 注销失败不影响后续逻辑。
        }
    }

    // ------------------------------------------------------------------ 短信回执接收器

    private fun registerReceiptReceiver() {
        if (receiptReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(sentAction)
            addAction(deliveredAction)
        }
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                // Android 13+ 起动态注册必须显式声明导出性；回执只来自本应用自己的 PendingIntent。
                appContext.registerReceiver(receiptReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                appContext.registerReceiver(receiptReceiver, filter)
            }
            receiptReceiverRegistered = true
        } catch (error: Throwable) {
            receiptReceiverRegistered = false
            lastError = "注册短信回执接收器失败（${error.javaClass.simpleName}）"
        }
    }

    private fun unregisterReceiptReceiver() {
        if (!receiptReceiverRegistered) return
        receiptReceiverRegistered = false
        try {
            appContext.unregisterReceiver(receiptReceiver)
        } catch (_: Throwable) {
            // 未注册或已被系统回收时忽略。
        }
    }

    // ------------------------------------------------------------------ 事件与幂等

    /** 事件信封与 `TelephonyCore.emit()` 一致：`{v,t,event,eventId,data}`。 */
    private fun emit(event: String, data: JSONObject) {
        if (!started) return
        val target = listener ?: return
        val payload = JSONObject()
        try {
            payload.put("v", 1)
            payload.put("t", "event")
            payload.put("event", event)
            payload.put("eventId", "$epoch:${sequence.incrementAndGet()}")
            payload.put("data", data)
        } catch (error: Throwable) {
            lastError = "构造事件失败（${error.javaClass.simpleName}）"
            return
        }
        try {
            target.onEvent(payload.toString())
        } catch (error: Throwable) {
            // 不把事件内容写入诊断，只记录异常类型。
            lastError = "事件投递失败（${error.javaClass.simpleName}）"
        }
    }

    /**
     * 幂等占位：语义照抄 `TelephonyCore.markAttempt`。
     * 返回 false 表示该请求已经尝试过、结果未知，必须中止且不允许自动重试。
     */
    private fun markAttempt(attempt: String) {
        val target = listener
            ?: throw TailPhoneException(
                ErrorCodes.ACTIVATION_REQUIRED,
                "公开 API 电话后端尚未启动，无法执行有副作用的操作",
            )
        val accepted = try {
            target.markAttempt(attempt)
        } catch (error: Throwable) {
            throw TailPhoneException(
                ErrorCodes.INTERNAL_ERROR,
                "幂等占位失败，已中止操作以避免重复执行",
                null,
                error,
            )
        }
        if (!accepted) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "该请求已尝试过，结果未知，请勿自动重试",
            )
        }
    }

    /** 幂等 id 只从参数里取，不存在时直接拒绝，绝不退化成“每次都新 id”。 */
    private fun attemptId(args: Map<String, Any?>): String {
        val raw = args["requestId"] ?: args["id"] ?: args["attemptId"]
            ?: throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "缺少幂等请求 id（requestId），拒绝执行以避免重复发送/重复拨号",
            )
        val value = raw as? String
            ?: throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 requestId 必须是字符串")
        if (!ATTEMPT_ID_PATTERN.matches(value)) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "参数 requestId 格式不合法（仅允许 1–100 位字母、数字与 -）",
            )
        }
        return value
    }

    // ------------------------------------------------------------------ 参数校验

    /** 与 `Wire.fields` 等价的严格字段校验；额外允许幂等 id 字段。 */
    private fun ensureFields(args: Map<String, Any?>, vararg allowed: String) {
        val permitted = allowed.toSet() + ATTEMPT_ID_KEYS
        val unknown = args.keys.firstOrNull { it !in permitted }
        if (unknown != null) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "不支持的电话参数：$unknown")
        }
    }

    private fun numberArgument(args: Map<String, Any?>, key: String): Long? {
        if (!args.containsKey(key)) return null
        return when (val raw = args[key]) {
            null -> null
            is Number -> {
                val asDouble = raw.toDouble()
                if (asDouble.isNaN() || asDouble != Math.floor(asDouble)) {
                    throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 $key 必须是整数")
                }
                raw.toLong()
            }
            is String -> raw.trim().toLongOrNull()
                ?: throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 $key 必须是整数")
            else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 $key 必须是整数")
        }
    }

    private fun optionalBoundedLong(
        args: Map<String, Any?>,
        key: String,
        min: Long,
        max: Long,
    ): Long? {
        val value = numberArgument(args, key) ?: return null
        if (value < min || value > max) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 $key 超出允许范围")
        }
        return value
    }

    private fun requireBoundedLong(
        args: Map<String, Any?>,
        key: String,
        min: Long,
        max: Long,
    ): Long {
        val value = numberArgument(args, key)
            ?: throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "缺少参数 $key")
        if (value < min || value > max) {
            throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 $key 超出允许范围")
        }
        return value
    }

    /** 与 `Wire.number` 相同的号码校验；校验失败时不回显号码本身。 */
    private fun validatedNumber(args: Map<String, Any?>): String {
        val raw = args["number"] as? String
            ?: throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 number 必须是字符串")
        if (!NUMBER_PATTERN.matches(raw)) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "号码格式不合法（仅允许可选的 + 与 3–20 位数字）",
            )
        }
        return raw
    }

    /** 与 `Wire.body` 相同的正文校验；校验失败时不回显正文。 */
    private fun validatedBody(args: Map<String, Any?>): String {
        val body = args["body"] as? String
            ?: throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "参数 body 必须是字符串")
        if (body.isEmpty() || body.length > 2000 || body.isBlank()) {
            throw TailPhoneException(
                ErrorCodes.INVALID_ARGUMENTS,
                "短信正文必须是 1–2000 个 UTF-16 单元且不能只有空白",
            )
        }
        var index = 0
        while (index < body.length) {
            val ch = body[index]
            if ((ch.code < 32 && ch != '\n' && ch != '\r' && ch != '\t') || ch.code in 127..159) {
                throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "短信正文包含不支持的控制字符")
            }
            if (Character.isHighSurrogate(ch)) {
                index++
                if (index >= body.length || !Character.isLowSurrogate(body[index])) {
                    throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "短信正文包含非法 Unicode 代理对")
                }
            } else if (Character.isLowSurrogate(ch)) {
                throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "短信正文包含非法 Unicode 代理对")
            }
            index++
        }
        return body
    }

    // ------------------------------------------------------------------ 工具

    private fun json(vararg pairs: Pair<String, Any?>): JSONObject {
        val value = JSONObject()
        for ((key, raw) in pairs) {
            try {
                value.put(key, raw ?: JSONObject.NULL)
            } catch (error: Throwable) {
                throw TailPhoneException(ErrorCodes.INTERNAL_ERROR, "构造 JSON 失败（字段 $key）", null, error)
            }
        }
        return value
    }

    /** 所有系统 getter 都经过它，避免个别机型/权限状态下抛异常打断整个 status。 */
    private fun <T> guarded(fallback: T, block: () -> T): T = try {
        block()
    } catch (_: Throwable) {
        fallback
    }

    private fun isDeviceLocked(): Boolean = try {
        val keyguard = appContext.getSystemService(android.app.KeyguardManager::class.java)
        keyguard != null && keyguard.isDeviceSecure &&
            (keyguard.isDeviceLocked || keyguard.isKeyguardLocked)
    } catch (_: Throwable) {
        false
    }

    /** 注册/注销系统回调必须发生在有 Looper 的线程上（这里固定投递到主线程）。 */
    private fun runOnMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            block()
        } else {
            main.post(block)
        }
    }

    private companion object {
        const val EXTRA_ATTEMPT_ID = "app.tailphone.direct.attempt_id"
        const val EXTRA_PART = "app.tailphone.direct.part"
        const val EXTRA_PARTS = "app.tailphone.direct.parts"

        /**
         * 缺权限时的稳定错误码。控制面/主控靠它区分「权限不足」与「其他失败」，
         * 因此不能与 `activation_required`（需要 ADB/Shizuku）混用。
         */
        const val PERMISSION_REQUIRED = "permission_required"

        val SMS_URI: Uri = Uri.parse("content://sms")
        val SMS_COLUMNS = arrayOf("_id", "address", "body", "date", "type", "sub_id")

        /** `content://call_log/calls` 的等价 Uri；列名用系统 CallLog.Calls 常量对应的字符串。 */
        val CALL_LOG_URI: Uri = Uri.parse("content://call_log/calls")
        val CALL_LOG_COLUMNS = arrayOf("_id", "number", "date", "duration", "type", "subscription_id")

        val ATTEMPT_ID_PATTERN = Regex("^[A-Za-z0-9-]{1,100}$")
        val NUMBER_PATTERN = Regex("^\\+?[0-9]{3,20}$")

        /** 允许随请求传入、但不参与业务语义的路由字段（幂等 id）。 */
        val ATTEMPT_ID_KEYS = setOf("requestId", "id", "attemptId")

        val REQUIRED_PERMISSIONS = listOf(
            Manifest.permission.READ_PHONE_STATE,
            Manifest.permission.READ_SMS,
            Manifest.permission.READ_CALL_LOG,
            Manifest.permission.SEND_SMS,
            Manifest.permission.CALL_PHONE,
            Manifest.permission.ANSWER_PHONE_CALLS,
        )
    }
}
