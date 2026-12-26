package app.tailphone.direct

import android.app.Activity
import android.app.NotificationManager
import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import app.tailphone.direct.activation.Activation
import app.tailphone.direct.audio.CallAudioRouter
import app.tailphone.direct.core.Args
import app.tailphone.direct.core.ErrorCodes
import app.tailphone.direct.core.TailPhoneException
import app.tailphone.direct.host.HostControlPlane
import app.tailphone.direct.host.PublicApiTelephonyBackend
import app.tailphone.direct.host.TelephonyBridgeController
import app.tailphone.direct.host.TelephonyOps
import app.tailphone.direct.lock.AppLockManager
import app.tailphone.direct.lock.NativeCallActionBus
import app.tailphone.direct.notify.CallNotificationManager
import app.tailphone.direct.notify.IncomingSmsNotificationManager
import app.tailphone.direct.power.PowerKeeper
import app.tailphone.direct.privilege.RootActivationChannel
import app.tailphone.direct.privilege.ShizukuPrivilege
import app.tailphone.direct.role.RoleManager
import app.tailphone.direct.role.ActivationState
import app.tailphone.direct.service.ControllerForegroundService
import app.tailphone.direct.service.HostService
import app.tailphone.direct.tailnet.ClientControlPlane
import app.tailphone.direct.tailnet.NetworkMonitor
import app.tailphone.direct.tailnet.TailnetController
import app.tailphone.direct.update.AppUpdateManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.lang.ref.WeakReference
import java.util.concurrent.Executors

/**
 * Flutter MethodChannel：app.tailphone.direct/native（只在普通进程注册）。
 *
 * 所有返回值均为可 JSON 序列化的 Map / List / 基本类型；已知方法失败统一 result.error(code, message, details)。
 * 未实现的方法返回 {ok:false, code:"unsupported_method"}（而不是 notImplemented），
 * 这样 Dart 侧 ChannelNativeBridge 不会因为调用到可选业务方法而把整个原生桥标记为不可用。
 */
class TailPhoneChannel(context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val app: Context = context.applicationContext
    private val channel = MethodChannel(messenger, CHANNEL).also {
        it.setMethodCallHandler(this)
        NativeCallActionBus.attachChannel(it)
    }
    private var activityRef: WeakReference<Activity>? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private val tailnetExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "tailphone-tailnet").apply { isDaemon = true }
    }

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    fun detachActivity(activity: Activity) {
        if (activityRef?.get() === activity) activityRef = null
    }

    /** MainActivity.onDestroy 调用：解绑 native→Dart push 通道并回填未完成的权限请求。 */
    fun release() {
        NativeCallActionBus.detachChannel(channel)
        try {
            channel.setMethodCallHandler(null)
        } catch (_: Throwable) {
        }
        val pending = pendingNotificationPermissionResult
        pendingNotificationPermissionResult = null
        if (pending != null) {
            try {
                pending.success(
                    linkedMapOf(
                        "ok" to false,
                        "code" to "activity_destroyed",
                        "message" to "界面已关闭，通知权限申请已取消。",
                        "granted" to postNotificationsGranted(app),
                        "notificationsEnabled" to notificationsEnabled(app),
                        "permanentlyDenied" to false,
                        "openSettings" to false,
                    ),
                )
            } catch (_: Throwable) {
            }
        }
    }

    /** 公开 API 电话通道需要的运行时权限。 */
    private val telephonyPermissions = listOf(
        Manifest.permission.RECORD_AUDIO,
        Manifest.permission.READ_PHONE_STATE,
        Manifest.permission.READ_SMS,
        Manifest.permission.SEND_SMS,
        Manifest.permission.RECEIVE_SMS,
        Manifest.permission.READ_CALL_LOG,
        Manifest.permission.ANSWER_PHONE_CALLS,
        Manifest.permission.CALL_PHONE,
    )

    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingNotificationPermissionResult: MethodChannel.Result? = null
    private var pendingShizukuResult: MethodChannel.Result? = null
    private var shizukuListener: Shizuku.OnRequestPermissionResultListener? = null

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            @Suppress("UNCHECKED_CAST")
            val args: Map<*, *> = (call.arguments as? Map<*, *>) ?: emptyMap<String, Any?>()
            // AppLock 的方法不经过 dispatch()：enable/disable/unlock 与权限申请都可能在
            // 系统 BiometricPrompt / 权限弹窗之后才异步回包（不能走同步 result.success(dispatch(...))）。
            when (call.method) {
                "getAppLockStatus" -> {
                    result.success(AppLockManager.getStatus(app))
                    return
                }
                "enableAppLock" -> {
                    requestAppLockAuth("enableAppLock", result)
                    return
                }
                "disableAppLock" -> {
                    requestAppLockAuth("disableAppLock", result)
                    return
                }
                "requestPostNotifications" -> {
                    requestPostNotificationPermission(result)
                    return
                }
                "openBiometricSettings" -> {
                    result.success(AppLockManager.openBiometricSettings(activityRef?.get(), app))
                    return
                }
                "openNotificationSettings" -> {
                    result.success(AppLockManager.openNotificationSettings(activityRef?.get(), app))
                    return
                }
            }
            if (call.method == "requestTelephonyPermissions") {
                requestTelephonyPermissions(result)
                return
            }
            if (call.method == "requestShizukuPermission") {
                requestShizukuPermission(result)
                return
            }
            if (call.method in BLOCKING_TAILNET_METHODS) {
                // tsnet 的 nodeStatus/joinNetwork/logoutNode 可能等待内核/网络或交互登录 URL，不占用 UI 线程。
                tailnetExecutor.execute {
                    try {
                        val value = dispatch(call.method, args)
                        mainHandler.post { result.success(value) }
                    } catch (error: Throwable) {
                        mainHandler.post { finishWithError(call.method, error, result) }
                    }
                }
                return
            }
            result.success(dispatch(call.method, args))
        } catch (error: Throwable) {
            finishWithError(call.method, error, result)
        }
    }

    private fun finishWithError(method: String, error: Throwable, result: MethodChannel.Result) {
        when (error) {
            is TailPhoneException -> result.error(error.code, error.message ?: error.code, error.details)
            is SecurityException -> result.error(ErrorCodes.ROLE_FORBIDDEN, error.message ?: "角色、代次或权限校验失败", null)
            else -> {
                Log.e(TAG, "Native method failed: $method", error)
                result.error(ErrorCodes.INTERNAL_ERROR, error.message ?: error.javaClass.simpleName, null)
            }
        }
    }

    /**
     * 申请公开 API 电话通道所需的运行时权限。
     *
     * 权限弹窗必须由 Activity 发起，所以结果无法同步返回：这里先挂起 [MethodChannel.Result]，
     * 等 MainActivity 转发 [onRequestPermissionsResult] 时再回填。
     */
    private fun requestTelephonyPermissions(result: MethodChannel.Result) {
        val activity = activityRef?.get()
        if (activity == null) {
            result.error(ErrorCodes.INTERNAL_ERROR, "当前没有可用界面，无法申请电话权限", null)
            return
        }
        val missing = telephonyPermissions.filter {
            activity.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
        }
        if (missing.isEmpty()) {
            result.success(permissionStatusMap(activity))
            return
        }
        if (pendingPermissionResult != null) {
            result.error(ErrorCodes.INTERNAL_ERROR, "已有权限申请正在进行，请稍候", null)
            return
        }
        pendingPermissionResult = result
        mainHandler.post {
            try {
                activity.requestPermissions(missing.toTypedArray(), REQUEST_TELEPHONY_PERMISSIONS)
            } catch (error: Throwable) {
                pendingPermissionResult = null
                result.error(ErrorCodes.INTERNAL_ERROR, "权限申请失败：${error.message ?: error.javaClass.simpleName}", null)
            }
        }
    }

    // ------------------------------------------------------------ 应用锁 / 通知权限

    /** enable/disable/unlock 的回包可能在 BiometricPrompt 回调后到达；确保 MethodChannel.Result 只回一次。 */
    private fun requestAppLockAuth(method: String, result: MethodChannel.Result) {
        val activity = activityRef?.get()
        var replied = false
        val callback: (Map<String, Any?>) -> Unit = { payload ->
            if (!replied) {
                replied = true
                try {
                    result.success(payload)
                } catch (error: Throwable) {
                    Log.w(TAG, "app_lock_result_delivery_failed ${error.javaClass.simpleName}")
                }
            }
        }
        when (method) {
            "enableAppLock" -> AppLockManager.enableAppLock(activity, callback)
            "disableAppLock" -> AppLockManager.disableAppLock(activity, callback)
            else -> callback(
                linkedMapOf("ok" to false, "code" to "invalid_arguments", "message" to "未知应用锁操作"),
            )
        }
    }

    private fun postNotificationsGranted(context: Context): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED

    private fun notificationsEnabled(context: Context): Boolean = try {
        context.getSystemService(NotificationManager::class.java)?.areNotificationsEnabled() == true
    } catch (_: Throwable) {
        false
    }

    /**
     * requestPostNotifications 的结果：
     * {ok, granted, notificationsEnabled, permanentlyDenied, openSettings, code?, message?}。
     * 用户取消/拒绝、永久拒绝、App 级通知被关闭都会返回 ok:false 并给出可操作 code。
     */
    private fun postNotificationStatusMap(activity: Activity?): Map<String, Any?> {
        val context: Context = activity ?: app
        val granted = postNotificationsGranted(context)
        val enabled = notificationsEnabled(context)
        if (granted && enabled) {
            return linkedMapOf(
                "ok" to true,
                "granted" to true,
                "notificationsEnabled" to true,
                "permanentlyDenied" to false,
                "openSettings" to false,
                "message" to "通知权限已授予。",
            )
        }
        if (granted && !enabled) {
            return linkedMapOf(
                "ok" to false,
                "granted" to true,
                "notificationsEnabled" to false,
                "permanentlyDenied" to false,
                "openSettings" to true,
                "code" to "notifications_blocked",
                "message" to "系统已关闭 TailPhone 的通知，请到系统通知设置中开启。",
            )
        }
        val canAskAgain = activity != null && activity.shouldShowRequestPermissionRationale(
            Manifest.permission.POST_NOTIFICATIONS,
        )
        val permanentlyDenied = !canAskAgain
        return linkedMapOf(
            "ok" to false,
            "granted" to false,
            "notificationsEnabled" to enabled,
            "permanentlyDenied" to permanentlyDenied,
            "openSettings" to permanentlyDenied,
            "code" to if (permanentlyDenied) "permanently_denied" else "notification_denied",
            "message" to if (permanentlyDenied) {
                "通知权限已被永久拒绝，请到系统通知设置中开启。"
            } else {
                "尚未授予通知权限，无法显示新短信/来电提醒。"
            },
        )
    }

    private fun requestPostNotificationPermission(result: MethodChannel.Result) {
        val activity = activityRef?.get()
        if (activity == null) {
            result.success(
                linkedMapOf(
                    "ok" to false,
                    "code" to "no_activity",
                    "message" to "当前没有可用界面，无法申请通知权限。",
                    "granted" to postNotificationsGranted(app),
                    "notificationsEnabled" to notificationsEnabled(app),
                    "permanentlyDenied" to false,
                    "openSettings" to false,
                ),
            )
            return
        }
        if (Build.VERSION.SDK_INT < 33 || postNotificationsGranted(activity)) {
            result.success(postNotificationStatusMap(activity))
            return
        }
        if (pendingNotificationPermissionResult != null) {
            result.success(
                linkedMapOf(
                    "ok" to false,
                    "code" to "in_progress",
                    "message" to "已有通知权限申请正在进行，请稍候。",
                    "granted" to false,
                    "notificationsEnabled" to notificationsEnabled(activity),
                    "permanentlyDenied" to false,
                    "openSettings" to false,
                ),
            )
            return
        }
        pendingNotificationPermissionResult = result
        mainHandler.post {
            try {
                activity.requestPermissions(
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    REQUEST_POST_NOTIFICATIONS,
                )
            } catch (error: Throwable) {
                pendingNotificationPermissionResult = null
                result.success(
                    linkedMapOf(
                        "ok" to false,
                        "code" to "request_failed",
                        "message" to "通知权限申请失败：${error.message ?: error.javaClass.simpleName}",
                        "granted" to false,
                        "notificationsEnabled" to notificationsEnabled(activity),
                        "permanentlyDenied" to false,
                        "openSettings" to false,
                    ),
                )
            }
        }
    }

    /** 由 MainActivity.onRequestPermissionsResult 转发；返回 true 表示该请求码已被本通道消费。 */
    fun onRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode == REQUEST_TELEPHONY_PERMISSIONS) {
            val pending = pendingPermissionResult ?: return true
            pendingPermissionResult = null
            val activity = activityRef?.get()
            pending.success(if (activity != null) permissionStatusMap(activity) else emptyMap<String, Any?>())
            return true
        }
        if (requestCode == REQUEST_POST_NOTIFICATIONS) {
            val pending = pendingNotificationPermissionResult ?: return true
            pendingNotificationPermissionResult = null
            pending.success(postNotificationStatusMap(activityRef?.get()))
            return true
        }
        return false
    }

    private fun permissionStatusMap(activity: Activity): Map<String, Any?> {
        val granted = telephonyPermissions.filter {
            activity.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
        }
        val denied = telephonyPermissions.filterNot { it in granted }
        return linkedMapOf(
            "granted" to granted,
            "denied" to denied,
            "capabilities" to TelephonyBridgeController.publicApiCapabilities(app).toList().sorted(),
            "message" to if (denied.isEmpty()) {
                "电话权限已全部授予，短信与通话能力可用。"
            } else {
                "还有 ${denied.size} 项权限未授予，对应的短信/通话能力会不可用。"
            },
        )
    }

    /** 尚未授予的电话相关运行时权限（用 application context 检查，不依赖 Activity）。 */
    private fun missingTelephonyPermissions(): List<String> = telephonyPermissions.filter {
        app.checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED
    }

    /** 申请 Shizuku 授权（异步：授权结果由 Shizuku 回调，需要用户之后刷新激活状态）。 */
    private fun requestShizukuPermission(result: MethodChannel.Result) {
        if (!ShizukuPrivilege.isAvailable(app)) {
            result.error(ErrorCodes.ACTIVATION_REQUIRED, "Shizuku 服务未运行：请先安装并启动 Shizuku", null)
            return
        }
        if (ShizukuPrivilege.hasPermission()) {
            result.success(linkedMapOf("ok" to true, "granted" to true, "message" to "Shizuku 已授权。"))
            return
        }
        if (pendingShizukuResult != null) {
            result.error(ErrorCodes.INTERNAL_ERROR, "已有 Shizuku 授权请求正在进行", null)
            return
        }
        pendingShizukuResult = result
        val listener = Shizuku.OnRequestPermissionResultListener { _, grantResult ->
            val pending = pendingShizukuResult
            pendingShizukuResult = null
            shizukuListener?.let { runCatching { ShizukuPrivilege.removePermissionListener(it) } }
            shizukuListener = null
            val granted = grantResult == PackageManager.PERMISSION_GRANTED
            mainHandler.post {
                pending?.success(
                    linkedMapOf(
                        "ok" to granted,
                        "granted" to granted,
                        "message" to if (granted) "Shizuku 已授权，请刷新激活状态。" else "Shizuku 授权被拒绝。",
                    ),
                )
            }
        }
        shizukuListener = listener
        if (!ShizukuPrivilege.requestPermission(listener, SHIZUKU_PERMISSION_CODE)) {
            shizukuListener = null
            pendingShizukuResult = null
            result.error(ErrorCodes.ACTIVATION_REQUIRED, "Shizuku 授权请求未能发出", null)
        }
    }

    /**
     * 各条激活通道的可用性概览（不含敏感信息），供 UI 引导用户选择。
     *
     * 注意：root 的可用性用的是**缓存值**，不会在这里触发 `su` 探测（探测会弹授权框且阻塞），
     * 需要真实探测时由 Dart 侧显式调用 `probeRoot`。
     */
    private fun privilegeChannels(): List<Map<String, Any?>> {
        val shizukuAvailable = ShizukuPrivilege.isAvailable(app)
        val activation = RoleManager.get(app).activationState()
        val privileged = activation == ActivationState.ACTIVE
        val prefs = app.getSharedPreferences("tailphone_host_autostart", 0)
        val rootAuto = prefs.getBoolean("rootAutoHost", false)
        val savedChannel = prefs.getString("activationChannel", "").orEmpty()
        val publicActive = activation == ActivationState.PUBLIC_API
        val rootAvailable = RootActivationChannel.knownAvailable ?: if (rootAuto) true else null
        return listOf(
            linkedMapOf(
                "id" to "public-api",
                "label" to "公开 API 模式",
                "available" to true,
                "active" to publicActive,
                "detail" to "无需任何额外授权：短信收发、拨号、接听挂断、通话记录；没有通话语音与切卡。",
            ),
            linkedMapOf(
                "id" to "adb",
                "label" to "ADB 激活",
                "available" to true,
                "active" to (privileged && savedChannel == "adb"),
                "detail" to "在电脑上执行一次命令；设备/App 重启后需要重跑。能力最全。",
            ),
            linkedMapOf(
                "id" to "root",
                "label" to "root 自动激活",
                "available" to rootAvailable,
                "active" to (privileged && savedChannel == "root"),
                "detail" to "本机有 root 时由 App 自己激活，重启后无需电脑。能力最全。",
            ),
            linkedMapOf(
                "id" to "shizuku",
                "label" to "Shizuku",
                "available" to shizukuAvailable,
                "active" to (shizukuAvailable && ShizukuPrivilege.hasPermission()),
                "detail" to "一次授权；但 Shizuku 无法提供通话语音采集（那需要 ADB 或 root）。",
            ),
        )
    }

    private fun dispatch(method: String, args: Map<*, *>): Any? {
        val roles = RoleManager.get(app)
        roles.ensureInitialized()
        return when (method) {
            "getSnapshot" -> roles.snapshot()

            "setRole" -> {
                val raw = args["role"]
                val roleWire: String? = when (raw) {
                    null -> null
                    is String -> raw
                    else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "role 必须是 client、host 或 null")
                }
                roles.setRole(roleWire)
            }

            "getTailnetStatus" -> TailnetController.get(app).statusMap(refresh = true)

            "joinNetwork" -> {
                val nodeName = Args.string(args, "nodeName").trim()
                if (nodeName.isEmpty()) throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "nodeName 不能为空")
                val authKey = Args.optionalString(args, "authKey").orEmpty().trim()
                TailnetController.get(app).join(nodeName, authKey)
            }

            "logoutTailnet" -> TailnetController.get(app).logout()

            // 只建节点身份、不入网：系统 Tailnet / 局域网直连的主控端握手要用设备公钥。
            // 主控直连只需要设备身份；不要启动未入网的完整 tsnet（会持续重试登录耗电耗流量）。
            "ensureLocalNode" -> TailnetController.get(app).ensureLocalIdentity(
                Args.optionalString(args, "nodeName") ?: "",
            )

            // 用系统浏览器打开 Tailscale 授权页（用户点「重新登录」时调用）。
            "openAuthUrl" -> {
                val url = Args.string(args, "url").trim()
                if (!url.startsWith("https://")) {
                    throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "只允许打开 https 授权页")
                }
                val intent = android.content.Intent(
                    android.content.Intent.ACTION_VIEW,
                    android.net.Uri.parse(url),
                ).addFlags(android.content.Intent.FLAG_ACTIVITY_NEW_TASK)
                app.startActivity(intent)
                linkedMapOf("ok" to true, "opened" to url)
            }

            // ---------------------------------------------------- 应用内更新与关于
            // 构建信息（版本 / ABI / 缓存目录），供设置页、关于页与更新匹配使用。
            "getAppInfo" -> AppUpdateManager.appInfo(app)

            // 只安装应用私有更新缓存目录中的 APK；未授权时返回 install_permission_required。
            "installUpdate" -> AppUpdateManager.install(app, Args.string(args, "path"))

            "openInstallPermissionSettings" -> AppUpdateManager.openInstallPermissionSettings(app)

            // 打开外部 https 链接（项目主页 / 发布页）；非 https 一律拒绝。
            "openExternalUrl" -> AppUpdateManager.openExternalUrl(
                app,
                Args.optionalString(args, "url") ?: "",
            )

            // ---------------------------------------------------- Host 控制面
            "hostStartControl" -> {
                val nodeHandle = Args.string(args, "nodeHandle")
                val hostId = Args.id(args, "hostId")
                val bindAddress = Args.optionalString(args, "bindAddress")
                val systemTailnet = args["systemTailnet"] == true
                // 记住控制面配置，供开机 / 进程重建后无人值守自动恢复。
                app.getSharedPreferences("tailphone_host_autostart", 0).edit()
                    .putString("hostId", hostId)
                    .putBoolean("systemTailnet", systemTailnet)
                    .putString("bindAddress", bindAddress)
                    .apply()
                // bindAddress 非空即局域网直连模式：不启 tsnet，直接监听 TCP。
                HostControlPlane.get(app).start(
                    nodeHandle = nodeHandle,
                    hostId = hostId,
                    port = (args["port"] as? Number)?.toInt() ?: 8443,
                    bindAddress = bindAddress,
                    systemTailnet = systemTailnet,
                )
            }

            "hostStopControl" -> HostControlPlane.get(app).stop()

            "hostPairingCode" -> HostControlPlane.get(app).pairingCode()

            "hostPendingPairings" -> HostControlPlane.get(app).pendingPairings()

            "hostApprovePairing" -> HostControlPlane.get(app).approvePairing(
                Args.string(args, "token"),
                Args.optionalString(args, "permissions") ?: "[]",
            )

            "hostRejectPairing" -> HostControlPlane.get(app).rejectPairing(Args.string(args, "token"))

            "hostPairedClients" -> HostControlPlane.get(app).pairedClients()

            "hostRevokeClient" -> HostControlPlane.get(app).revokeClient(Args.string(args, "clientId"))

            // 已配对主控的权限集合（**逗号分隔**）：用于把 screen.control 授权持久化到 Go 侧。
            "hostSetClientPermissions" -> {
                val clientId = Args.string(args, "clientId").trim()
                if (clientId.isEmpty() || clientId.length > 128) {
                    throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "clientId 无效")
                }
                HostControlPlane.get(app).setClientPermissions(
                    clientId,
                    Args.optionalString(args, "permissions") ?: "",
                )
            }

            "hostControlEvents" -> HostControlPlane.get(app).drainEvents(
                (args["limit"] as? Int) ?: 32,
            )

            // 设置页「测试通知」：向已连接主控广播一次真实的 Direct v3 事件
            // （sms_received / call_state），验证从被控端到主控系统通知栏的整条链路。
            "hostTestNotification" -> HostControlPlane.get(app).publishTestNotification(
                Args.string(args, "kind").trim(),
            )

            // ---------------------------------------------------- Client 控制面
            "clientConnect" -> ClientControlPlane.get().connect(
                nodeHandle = Args.optionalString(args, "nodeHandle"),
                hostId = Args.id(args, "hostId"),
                hostNodeId = Args.string(args, "hostNodeId"),
                hostPublicKey = Args.optionalString(args, "hostPublicKey"),
                address = Args.string(args, "address"),
                pairingToken = Args.optionalString(args, "pairingToken"),
                permissions = (args["permissions"] as? List<*>)?.mapNotNull { it as? String },
                lanOnly = (args["lanOnly"] as? Boolean) ?: false,
            )

            "clientSend" -> ClientControlPlane.get().send(
                op = Args.string(args, "op"),
                requestId = Args.optionalString(args, "requestId") ?: "",
                argsJson = Args.optionalString(args, "args") ?: "{}",
                sessionId = Args.optionalString(args, "sessionId"),
                callId = Args.optionalString(args, "callId"),
                generation = (args["generation"] as? Number)?.toLong(),
            )

            "clientControlEvents" -> ClientControlPlane.get().drainEvents(
                (args["limit"] as? Int) ?: 32,
            )

            // 应用层 ping/pong RTT（毫秒）；Go 侧原生消费 pong，不依赖 Dart 的轮询节拍。
            "clientPing" -> ClientControlPlane.get().ping(
                (args["timeoutMs"] as? Number)?.toLong() ?: 1500L,
            )

            "clientStatus" -> ClientControlPlane.get().status()

            "setControllerBackgroundMode" -> {
                ControllerForegroundService.setBackgroundMode(app, Args.bool(args, "background"))
                linkedMapOf("ok" to true)
            }

            // 主动断开当前控制面连接（撤销配对时用；connect() 内部也会先断开）。
            "clientDisconnect" -> ClientControlPlane.get().disconnect()

            // 主控复用系统 Tailscale 时，通知栏不应再提示“加入内置 Tailnet / 浏览器授权”。
            "setSystemTailnetClientMode" -> {
                ControllerForegroundService.setSystemTailnetMode(app, Args.bool(args, "enabled"))
                linkedMapOf("ok" to true)
            }

            // ---------------------------------------------------- 后台存活
            "requestIgnoreBatteryOptimizations" -> linkedMapOf(
                "ok" to true,
                "granted" to PowerKeeper.requestIgnoreBatteryOptimizations(app),
            )

                "openAutoStartSettings" -> linkedMapOf(
                    "ok" to true,
                    "opened" to PowerKeeper.openAutoStartSettings(app),
                )

                "openBackgroundSettings" -> linkedMapOf(
                    "ok" to true,
                    "opened" to PowerKeeper.openBackgroundSettings(app),
                )

                "setSessionKeepAlive" -> {
                val enabled = Args.bool(args, "enabled")
                if (enabled) {
                    PowerKeeper.acquire(app)
                    NetworkMonitor.get(app).start()
                } else {
                    PowerKeeper.release()
                    NetworkMonitor.get(app).stop()
                }
                linkedMapOf("ok" to true, "enabled" to enabled)
            }

            "setHosting" -> roles.setHosting(Args.bool(args, "enabled"))

            "refreshActivation" -> roles.refreshActivation()

            "setCallAudio" -> CallAudioRouter.set(
                app,
                muted = Args.bool(args, "muted"),
                speakerOn = Args.bool(args, "speakerOn"),
            )

            "notifyCall" -> CallNotificationManager.notifyCall(
                app,
                hostId = Args.id(args, "hostId"),
                callId = Args.id(args, "callId"),
                action = Args.string(args, "action"),
                sessionId = Args.optionalString(args, "sessionId"),
                number = Args.optionalString(args, "number"),
                missed = args["missed"] == true,
                test = args["test"] == true,
            )

            // 隐私短信通知：只允许内部标识，绝不接收正文/号码/发件人。
            "notifyIncomingSms" -> IncomingSmsNotificationManager.notifySms(
                app,
                hostId = Args.id(args, "hostId"),
                smsId = Args.id(args, "smsId"),
            )

            // 主控重新同步短信历史时，把离线/进程被杀期间错过的 incoming 短信按水位线补成通知。
            "notifyIncomingSmsFromHistory" -> {
                val items = ArrayList<Pair<String, Long>>()
                val rawMessages = args["messages"] as? List<*>
                rawMessages?.forEach { raw ->
                    val row = raw as? Map<*, *> ?: return@forEach
                    val smsId = row["smsId"] as? String ?: return@forEach
                    val ts = (row["timestampMs"] as? Number)?.toLong() ?: 0L
                    items.add(smsId to ts)
                }
                IncomingSmsNotificationManager.notifySmsHistory(
                    app,
                    hostId = Args.id(args, "hostId"),
                    items = items,
                )
            }

            "cancelAllNotifications" -> {
                val cancelled = CallNotificationManager.cancelAllNonForeground(app)
                linkedMapOf(
                    "ok" to true,
                    "cancelled" to cancelled,
                    "activeCallCount" to 0,
                    "note" to "已取消所有非前台服务通知并清空来电表；正在运行的前台服务常驻通知保留。",
                )
            }

            // Dart 角色切换流程会调用；原生骨架不持有业务会话/媒体，只清理通知、来电表与音频期望状态。
            "revokeAllBusinessSessions" -> {
                CallNotificationManager.cancelAllNonForeground(app)
                CallAudioRouter.reset(app)
                linkedMapOf(
                    "ok" to true,
                    "cleared" to true,
                    "note" to "原生层未持有业务会话/WebRTC；已清空来电通知、来电表与音频期望状态。",
                )
            }

            "consumeCallAction" -> {
                // pending answer 由 NativeCallActionBus 持有（push 成功会清掉，否则留作 pull 兜底）。
                val pending = NativeCallActionBus.takePendingAnswer()
                linkedMapOf("ok" to true, "action" to pending)
            }

            // 通知接听免验证状态机（只对带一次性 grant 的 answer 生效）。
            "confirmCallUiShown" -> AppLockManager.confirmCallUiShown(
                app,
                hostId = Args.id(args, "hostId"),
                callId = Args.id(args, "callId"),
            )

            "cancelCallExemption" -> AppLockManager.cancelCallExemption(app)

            "onCallEnded" -> AppLockManager.onCallEnded(app)

            // ---------------------------------------------------- 电话通道与能力
            // 本机（被控端）自己的电话状态：真实订阅列表 + 通话状态 + 电量。
            // 订阅列表与通话状态都取自本机真实数据，不依赖 Dart 侧的演示种子数据。
            "getHostTelephonyStatus" -> {
                val controller = HostService.telephony()
                val deviceModel = android.os.Build.MODEL ?: ""
                val deviceOs = "Android " + (android.os.Build.VERSION.RELEASE ?: "")
                val hostId = app.getSharedPreferences("tailphone_host_autostart", 0)
                    .getString("hostId", "home")?.takeIf { it.isNotBlank() } ?: "home"
                if (controller != null) {
                    try {
                        // subscriptions 是 JSONArray，标准编解码器不认，所以整体序列化成 JSON 字符串回传。
                        linkedMapOf(
                            "ok" to true,
                            "mode" to controller.mode,
                            "capabilities" to controller.capabilities.toList().sorted(),
                            "statusJson" to controller.request("status", emptyMap()).toString(),
                            "deviceModel" to deviceModel,
                            "deviceOs" to deviceOs,
                            "hostId" to hostId,
                        )
                    } catch (error: TailPhoneException) {
                        linkedMapOf(
                            "ok" to false,
                            "code" to error.code,
                            "message" to (error.message ?: error.code),
                        )
                    }
                } else {
                    // 托管服务未运行时也要能看本机号码：直接用公开 API 后端读一次订阅。
                    // 用户开启托管之前就该知道这台机器有几张卡、是哪家运营商。
                    val fallback = PublicApiTelephonyBackend(app)
                    val caps = fallback.capabilities
                    if (TelephonyOps.STATUS !in caps) {
                        linkedMapOf(
                            "ok" to false,
                            "code" to "activation_required",
                            "message" to "尚未授予电话权限，无法读取本机号码与订阅。",
                        )
                    } else {
                        try {
                            linkedMapOf(
                                "ok" to true,
                                "mode" to fallback.id,
                                "capabilities" to caps.toList().sorted(),
                                "statusJson" to fallback.request(TelephonyOps.STATUS, emptyMap()).toString(),
                                "deviceModel" to deviceModel,
                                "deviceOs" to deviceOs,
                                "hostId" to hostId,
                            )
                        } catch (error: Throwable) {
                            linkedMapOf(
                                "ok" to false,
                                "code" to "internal_error",
                                "message" to (error.message ?: error.javaClass.simpleName),
                            )
                        }
                    }
                }
            }

            // 本机（被控端）切卡：真实走 TelephonyBridgeController 的 switch_profile，
            // 由特权进程通过系统 STK 菜单启用目标配置。公开 API 模式会明确拒绝。
            "switchHostSim" -> {
                val controller = HostService.telephony()
                    ?: throw TailPhoneException("hosting_off", "托管服务未运行，无法切换号码")
                val targetLabel = Args.string(args, "targetLabel").trim()
                val expectedIccid = Args.string(args, "expectedIccid").trim()
                if (expectedIccid.length !in 18..22 || !expectedIccid.all { it.isDigit() }) {
                    throw TailPhoneException("invalid_arguments", "切卡需要目标卡的完整 ICCID（18–22 位数字）")
                }
                val requestId = Args.optionalString(args, "requestId") ?: "tp-switch-${System.currentTimeMillis()}"
                val data = controller.request(
                    "switch_profile",
                    mapOf("targetLabel" to targetLabel, "expectedIccid" to expectedIccid),
                    requestId,
                )
                linkedMapOf("ok" to true, "dataJson" to data.toString())
            }

            // 三条通道的可用性 + 当前生效模式 + 当前实际能力，供 UI 展示与引导。
            "getTelephonyCapabilities" -> {
                val controller = HostService.telephony()
                val mode = controller?.mode ?: "public-api"
                val capabilities = controller?.capabilities
                    ?: TelephonyBridgeController.publicApiCapabilities(app)
                linkedMapOf(
                    "ok" to true,
                    "mode" to mode,
                    "privileged" to (mode == "privileged-shell"),
                    "capabilities" to capabilities.toList().sorted(),
                    "publicApiCapabilities" to TelephonyBridgeController.publicApiCapabilities(app).toList().sorted(),
                    // 显式回报权限授予情况：Dart 侧不应靠「capabilities 是否等于 publicApiCapabilities」反推，
                    // 那种推断在集合恰好相等时会失效。
                    "permissionsGranted" to missingTelephonyPermissions().isEmpty(),
                    "missingPermissions" to missingTelephonyPermissions(),
                    "channels" to privilegeChannels(),
                )
            }

            // 由 App 自己发起激活：root 通道用 su 复用现有 instrumentation；adb 通道只回命令文本。
            "activatePrivileged" -> {
                when (val requested = Args.string(args, "channel").trim().lowercase()) {
                    "root" -> {
                        if (!RootActivationChannel.isAvailable()) {
                            throw TailPhoneException(
                                ErrorCodes.ACTIVATION_REQUIRED,
                                "本机没有可用的 root（su 不可用或未授权），无法使用 root 通道",
                            )
                        }
                        val ok = RootActivationChannel.activate(app.packageName)
                        if (ok) {
                            app.getSharedPreferences("tailphone_host_autostart", 0).edit()
                                .putBoolean("rootAutoHost", true)
                                .putString("activationChannel", "root")
                                .putLong("lastRootAutoAttemptAt", System.currentTimeMillis())
                                .apply()
                        }
                        linkedMapOf(
                            "ok" to ok,
                            "channel" to "root",
                            "message" to if (ok) {
                                "已通过 root 发起激活；特权桥就绪后激活状态会自动变为已激活。"
                            } else {
                                (RootActivationChannel.diagnostics()["lastError"] as? String) ?: "root 激活失败"
                            },
                        )
                    }
                    "adb" -> linkedMapOf(
                        "ok" to true,
                        "channel" to "adb",
                        "command" to Activation.startCommand(app.packageName),
                        "message" to "请在电脑上执行返回的命令完成 ADB 激活。",
                    )
                    "shizuku" -> linkedMapOf(
                        "ok" to (ShizukuPrivilege.isAvailable(app) && ShizukuPrivilege.hasPermission()),
                        "channel" to "shizuku",
                        "message" to when {
                            !ShizukuPrivilege.isAvailable(app) -> "Shizuku 服务未运行，请先安装并启动 Shizuku。"
                            !ShizukuPrivilege.hasPermission() -> "尚未授予 Shizuku 权限，请先调用 requestShizukuPermission。"
                            else -> "Shizuku 已就绪。注意：Shizuku 无法提供通话语音采集（需要 ADB 或 root）。"
                        },
                    )
                    else -> throw TailPhoneException(ErrorCodes.INVALID_ARGUMENTS, "未知的激活通道：$requested")
                }
            }

            // 显式探测 root（会执行 `su -c id`，可能弹 Magisk 授权框，所以放在阻塞线程上跑）。
            "probeRoot" -> linkedMapOf(
                "ok" to true,
                "available" to RootActivationChannel.isAvailable(force = true),
                "diagnostics" to RootActivationChannel.diagnostics(),
            )

            // 不返回 notImplemented：避免 Dart ChannelNativeBridge 将整个通道标记为不可用。
            else -> linkedMapOf(
                "ok" to false,
                "code" to "unsupported_method",
                "message" to "原生层未实现方法：$method",
            )
        }
    }

    companion object {
        const val CHANNEL = "app.tailphone.direct/native"
        private const val TAG = "TailPhoneChannel"
        private const val REQUEST_TELEPHONY_PERMISSIONS = 0x7A01
        private const val SHIZUKU_PERMISSION_CODE = 0x7A02
        private const val REQUEST_POST_NOTIFICATIONS = 0x7A03
        private val BLOCKING_TAILNET_METHODS = setOf(
            "getTailnetStatus", "joinNetwork", "logoutTailnet",
            "hostStartControl", "hostStopControl", "hostPairingCode", "hostPendingPairings",
            "hostApprovePairing", "hostRejectPairing", "hostPairedClients", "hostRevokeClient",
            "hostSetClientPermissions",
            "hostControlEvents", "clientConnect", "clientSend", "clientControlEvents",
            "clientPing", "clientDisconnect",
            // su 会弹授权框并可能阻塞，root 探测/激活必须离开主线程。
            "activatePrivileged", "probeRoot",
            // 读取本机订阅要访问 TelephonyManager / SubscriptionManager，不占 UI 线程。
            "getHostTelephonyStatus",
            // 切卡通过 STK 菜单，最长可等待数十秒，必须在后台线程执行。
            "switchHostSim",
        )
    }
}
