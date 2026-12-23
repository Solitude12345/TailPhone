package app.tailphone.direct.lock

import android.Manifest
import android.app.Activity
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import android.util.Log
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import app.tailphone.direct.MainActivity
import io.flutter.embedding.android.FlutterActivity
import java.lang.ref.WeakReference

/**
 * 主控端应用锁的原生权威实现。
 *
 * 安全边界：
 *  - 状态以这里的 [AppLockPolicy] 为准，Dart 只能通过窄 MethodChannel 接口请求打开/关闭/解锁；
 *  - enabled 持久化在私有 SharedPreferences（tailphone_security/app_lock_enabled），
 *    计时/认证状态只在进程内，进程死亡即冷启动强制验证；
 *  - 锁定与「正在接听」期间，不透明 [AppLockOverlay] 盖住整页且 FlutterView 设为 INVISIBLE，
 *    Flutter 首帧、最近任务缩略图与无障碍遍历都不会暴露内容；
 *  - 不设置 FLAG_SECURE，也不关闭最近任务截图；截图/录屏/最近任务缩略图可正常显示当前界面，
 *    锁定期间由不透明 overlay 遮住内容；
 *  - 使用平台 android.hardware.biometrics.BiometricPrompt（无 androidx.biometric 依赖），
 *    canAuthenticate 用 BIOMETRIC_STRONG；认证允许 BIOMETRIC_STRONG|DEVICE_CREDENTIAL 兜底。
 *
 * 这不是 WebAuthn/passkey，也不做数据库加密；它是本机 UI 门禁。
 */
object AppLockManager {
    const val PREFS_NAME = "tailphone_security"
    const val KEY_APP_LOCK_ENABLED = "app_lock_enabled"
    private const val TAG = "TailPhoneAppLock"
    private const val ANSWER_TIMEOUT_MILLIS = AppLockPolicy.DEFAULT_ANSWER_TTL_MILLIS
    private const val GRACE_MILLIS = AppLockPolicy.DEFAULT_GRACE_MILLIS

    enum class AuthPurpose { ENABLE, DISABLE, UNLOCK }

    private val policy = AppLockPolicy(
        clock = { SystemClock.elapsedRealtime() },
        graceMillis = GRACE_MILLIS,
        answerTtlMillis = ANSWER_TIMEOUT_MILLIS,
    )
    private val mainHandler = Handler(Looper.getMainLooper())

    private var appContext: Context? = null
    private var prefs: SharedPreferences? = null
    private var activityRef: WeakReference<MainActivity>? = null
    private var resumed: Boolean = false

    private var overlay: AppLockOverlay? = null
    private var flutterView: View? = null
    private var flutterOriginalVisibility: Int = View.VISIBLE
    private var flutterOriginalImportant: Int = View.IMPORTANT_FOR_ACCESSIBILITY_AUTO

    /** 当前显示过的 UI 状态，用来识别「进入 LOCKED」的边沿并重置一次性自动弹窗标记。 */
    private var lastUi: LockUiState = LockUiState.NONE
    private var autoPrompted: Boolean = false

    private var answerTimeout: Runnable? = null
    private var answerTimeoutSequence: Long = 0L

    private var promptSeqCounter: Long = 0L
    private var activePromptSeq: Long = 0L
    private var promptInFlight: Boolean = false
    private var activeCancellation: CancellationSignal? = null
    private var activeBiometricPrompt: BiometricPrompt? = null
    private var activePromptCallback: ((Map<String, Any?>) -> Unit)? = null

    // --------------------------------------------------------------------- init/status

    @Synchronized
    private fun ensureInitialized(context: Context) {
        if (appContext != null) return
        val app = context.applicationContext
        val preferences = app.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        appContext = app
        prefs = preferences
        policy.setEnabled(preferences.getBoolean(KEY_APP_LOCK_ENABLED, false))
    }

    /** 固定接口：{ok, enabled, strongAvailable, strongCode, deviceCredentialSet, notificationsEnabled, postNotificationsGranted}。 */
    fun getStatus(context: Context): Map<String, Any?> {
        ensureInitialized(context)
        val app = context.applicationContext
        val strong = strongAuthenticateCode(app)
        val keyguard = app.getSystemService(KeyguardManager::class.java)
        val notificationsEnabled = try {
            app.getSystemService(NotificationManager::class.java)?.areNotificationsEnabled() == true
        } catch (_: Throwable) {
            false
        }
        val postNotificationsGranted = if (Build.VERSION.SDK_INT < 33) {
            true
        } else {
            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
        }
        return linkedMapOf(
            "ok" to true,
            "enabled" to policy.enabled,
            "strongAvailable" to (strong == BiometricManager.BIOMETRIC_SUCCESS),
            "strongCode" to strong,
            "deviceCredentialSet" to (keyguard?.isDeviceSecure == true),
            "notificationsEnabled" to notificationsEnabled,
            "postNotificationsGranted" to postNotificationsGranted,
            // 只读诊断：最近一次通知接听是否因设备仍锁屏而未能解除应用锁。
            "answerUnlockBlockedByKeyguard" to policy.answerUnlockBlockedByKeyguard,
        )
    }

    private fun strongAuthenticateCode(context: Context): Int {
        return try {
            val manager = context.getSystemService(BiometricManager::class.java)
            manager?.canAuthenticate(BiometricManager.Authenticators.BIOMETRIC_STRONG)
                ?: BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE
        } catch (_: Throwable) {
            BiometricManager.BIOMETRIC_ERROR_HW_UNAVAILABLE
        }
    }

    private fun authFailure(context: Context, code: String, message: String): Map<String, Any?> {
        val strong = strongAuthenticateCode(context.applicationContext)
        return linkedMapOf(
            "ok" to false,
            "code" to code,
            "message" to message,
            "strongAvailable" to (strong == BiometricManager.BIOMETRIC_SUCCESS),
            "strongCode" to strong,
        )
    }

    private fun strongFailureCode(strongCode: Int): String = when (strongCode) {
        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED -> "biometric_not_enrolled"
        BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE -> "biometric_no_hardware"
        BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED -> "biometric_update_required"
        else -> "biometric_unavailable"
    }

    private fun strongFailureMessage(strongCode: Int): String = when (strongCode) {
        BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED ->
            "尚未在系统中录入指纹或面容，请先在系统设置中完成录入后再开启应用锁。"
        BiometricManager.BIOMETRIC_ERROR_NO_HARDWARE ->
            "此设备没有可用的强生物识别硬件，无法开启应用锁。"
        BiometricManager.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED ->
            "需要先更新系统安全组件，才能使用生物识别。"
        else -> "生物识别暂时不可用，请稍后重试。"
    }

    // ------------------------------------------------------------ activity/lifecycle

    /**
     * MainActivity.onCreate 在 super.onCreate 之后、首帧绘制之前调用。
     * 这里安装不透明 overlay、判定冷启动并同步刷新 UI。
     */
    fun onActivityCreated(activity: MainActivity) {
        ensureInitialized(activity)
        activityRef = WeakReference(activity)
        resumed = false
        // 新的 Activity 实例：强制下一次绘制重新做边沿检测（锁定时会重新允许自动弹一次）。
        lastUi = LockUiState.NONE
        autoPrompted = false
        policy.onActivityCreated()
        installOverlay(activity)
        refreshUi()
        Log.i(TAG, "activity_created enabled=${policy.enabled} locked=${policy.locked}")
    }

    private fun installOverlay(activity: MainActivity) {
        overlay = null
        flutterView = null
        val content = activity.findViewById<ViewGroup>(android.R.id.content)
        if (content == null) {
            Log.e(TAG, "lock_overlay_not_installed: content view missing")
            return
        }
        val view = AppLockOverlay(
            context = activity,
            onVerify = { requestUnlockFromOverlay() },
            onCancelToBackground = { cancelToBackground() },
        )
        content.addView(
            view,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.MATCH_PARENT,
            ),
        )
        overlay = view
        val flutter = activity.findViewById<View>(FlutterActivity.FLUTTER_VIEW_ID)
        flutterView = flutter
        if (flutter != null) {
            flutterOriginalVisibility = flutter.visibility
            flutterOriginalImportant = flutter.importantForAccessibility
        } else {
            Log.w(TAG, "flutter_view_not_found")
        }
    }

    fun onActivityStarted(activity: MainActivity) {
        if (activityRef?.get() !== activity) return
        val wasAnswering = policy.answering
        policy.onStart()
        if (wasAnswering && !policy.answering) {
            // onStart 发现 answer TTL 已过期并上了锁：别留下可被拉取的旧 answer。
            dropAnswerPendingAndTimer()
        }
        refreshUi()
        Log.d(TAG, "activity_started locked=${policy.locked} answering=${policy.answering}")
    }

    fun onActivityResumed(activity: MainActivity) {
        if (activityRef?.get() !== activity) return
        resumed = true
        refreshUi()
        // 等当前主线程回调结束、窗口可见后再自动弹一次系统 BiometricPrompt。
        mainHandler.post {
            if (activityRef?.get() === activity && resumed) maybeAutoPrompt()
        }
    }

    fun onActivityPaused(activity: MainActivity) {
        if (activityRef?.get() !== activity) return
        resumed = false
    }

    fun onActivityStopped(activity: MainActivity) {
        if (activityRef?.get() !== activity) return
        val wasAnswering = policy.answering
        policy.onStop()
        if (wasAnswering && !policy.answering) {
            // 在「正在接听…」过渡态中离开：立即作废免验证并回锁。
            dropAnswerPendingAndTimer()
        }
        resumed = false
        refreshUi()
        Log.d(TAG, "activity_stopped enabled=${policy.enabled} locked=${policy.locked}")
    }

    fun onActivityDestroyed(activity: MainActivity) {
        if (activityRef?.get() !== activity) return
        cancelPromptForDestroy()
        val wasAnswering = policy.answering
        // 正常路径 onStop 已调用；这里再调一次是 onStop 缺失时的兜底（onStop 只在 bgAt 为空时记时）。
        policy.onStop()
        if (wasAnswering && !policy.answering) dropAnswerPendingAndTimer()
        resumed = false
        activityRef = null
        overlay = null
        flutterView = null
        Log.i(TAG, "activity_destroyed enabled=${policy.enabled} locked=${policy.locked}")
    }

    /** 灭屏/锁屏：立即锁定，不等 60s。由 MainActivity 的动态 ACTION_SCREEN_OFF 接收器调用。 */
    fun onScreenOff() {
        if (appContext == null) return
        cancelActivePrompt("screen_off", "屏幕已锁定，请重新验证身份。")
        val wasAnswering = policy.answering
        policy.onScreenOff()
        if (wasAnswering) dropAnswerPendingAndTimer()
        refreshUi()
        Log.i(TAG, "screen_off enabled=${policy.enabled} locked=${policy.locked}")
    }

    /** 返回 true 表示 MainActivity.onBackPressed 应直接返回（调用方已 moveTaskToBack）。 */
    fun handleBackPressed(activity: MainActivity): Boolean {
        val ui = policy.currentUi()
        if (ui == LockUiState.NONE) return false
        cancelActivePrompt("auth_canceled", "已取消身份验证。")
        if (ui == LockUiState.ANSWERING) {
            dropAnswerPendingAndTimer()
            policy.cancelAnswerExemption()
            refreshUi()
        }
        moveTaskToBackground(activity)
        Log.i(TAG, "back_pressed_while_protected ui=$ui")
        return true
    }

    private fun cancelToBackground() {
        val activity = activityRef?.get() ?: return
        cancelActivePrompt("auth_canceled", "已取消身份验证。")
        if (policy.answering) {
            dropAnswerPendingAndTimer()
            policy.cancelAnswerExemption()
            refreshUi()
        }
        moveTaskToBackground(activity)
        Log.i(TAG, "cancel_to_background")
    }

    private fun moveTaskToBackground(activity: Activity) {
        try {
            activity.moveTaskToBack(true)
        } catch (error: Throwable) {
            Log.w(TAG, "move_task_to_back_failed ${error.javaClass.simpleName}")
        }
    }

    // ------------------------------------------------------------- answer exemption

    /**
     * 仅由 MainActivity 在消费了 CallNotificationManager 的一次性 answer grant 后调用。
     * 显示 opaque「正在接听…」、隐藏 Flutter，并安排 10s 自动回锁。
     */
    fun beginAnswering(hostId: String, callId: String, sessionId: String?) {
        if (appContext == null) return
        policy.beginAnswering(hostId, callId, sessionId)
        scheduleAnswerTimeout()
        refreshUi()
        NativeCallActionBus.queueAndPushAnswer(hostId, callId, sessionId)
        Log.i(TAG, "answer_exemption_begin")
    }

    private fun scheduleAnswerTimeout() {
        cancelAnswerTimer()
        val seq = ++answerTimeoutSequence
        val runnable = Runnable {
            if (seq != answerTimeoutSequence) return@Runnable
            if (!policy.answering) return@Runnable
            Log.w(TAG, "answer_exemption_timeout")
            expireAnswering()
        }
        answerTimeout = runnable
        mainHandler.postDelayed(runnable, ANSWER_TIMEOUT_MILLIS)
    }

    private fun cancelAnswerTimer() {
        answerTimeoutSequence += 1L
        answerTimeout?.let { mainHandler.removeCallbacks(it) }
        answerTimeout = null
    }

    private fun dropAnswerPendingAndTimer() {
        cancelAnswerTimer()
        NativeCallActionBus.clearPendingAnswers()
    }

    /** 超时或 TTL 到后回锁（enabled 时），并在界面仍在前台时自动弹一次验证。 */
    private fun expireAnswering() {
        cancelAnswerTimer()
        NativeCallActionBus.clearPendingAnswers()
        policy.cancelAnswerExemption()
        refreshUi()
        Log.w(TAG, "answer_exemption_expired locked=${policy.locked}")
        maybeAutoPrompt()
    }

    /**
     * Dart 已接听成功并显示通话页：只有 hostId/callId 匹配、未超时、**且设备已解锁**才解除。
     * 成功后才隐藏 overlay 并显示 FlutterView。
     *
     * 锁屏状态下（`isKeyguardLocked == true`）保持锁定：返回 `keyguard_locked` 且不撤遮罩。
     * 通话本身不受影响——接听动作在 beginAnswering 时已通过 NativeCallActionBus 下发，
     * 通知里的「挂断」也仍然可用；设备解锁后 Dart 再次确认即可进入通话界面。
     */
    fun confirmCallUiShown(context: Context, hostId: String, callId: String): Map<String, Any?> {
        ensureInitialized(context)
        if (!policy.answering) {
            return linkedMapOf(
                "ok" to false,
                "code" to "no_call_exemption",
                "message" to "当前没有待确认的通知接听免验证。",
            )
        }
        if (policy.isAnswerExpired()) {
            expireAnswering()
            return linkedMapOf(
                "ok" to false,
                "code" to "answer_expired",
                "message" to "接听确认超时，应用已重新锁定。",
            )
        }
        val keyguardLocked = isKeyguardLocked(context)
        if (!policy.confirmAnswer(hostId, callId, keyguardLocked)) {
            if (keyguardLocked && policy.answering) {
                // 仍处于锁屏：不撤遮罩、不重新弹验证（锁屏上弹不出有意义的验证），
                // 只记录诊断并让通话继续；解锁后 Dart 会再确认一次。
                refreshUi()
                Log.i(TAG, "answer_confirm_blocked_by_keyguard enabled=${policy.enabled}")
                return linkedMapOf(
                    "ok" to false,
                    "code" to "keyguard_locked",
                    "message" to "设备仍处于锁屏，应用锁未解除；解锁后即可进入通话界面。",
                    "answerUnlockBlockedByKeyguard" to true,
                )
            }
            val expired = !policy.answering
            if (expired) {
                dropAnswerPendingAndTimer()
                refreshUi()
                maybeAutoPrompt()
            }
            return linkedMapOf(
                "ok" to false,
                "code" to if (expired) "answer_expired" else "call_mismatch",
                "message" to "通话标识与当前免验证接听不匹配。",
            )
        }
        cancelAnswerTimer()
        refreshUi()
        // 确认后清掉该通话可能残留的 pending answer，避免之后被 consume 再处理一次。
        NativeCallActionBus.discardPendingAnswers(hostId, callId)
        Log.i(TAG, "answer_confirmed enabled=${policy.enabled}")
        return linkedMapOf("ok" to true)
    }

    /**
     * 设备是否处于锁屏/未解锁状态。取不到 KeyguardManager 时**返回 true**（fail-closed）：
     * 宁可不解除应用锁，也不能因为查询失败而放行。
     */
    private fun isKeyguardLocked(context: Context): Boolean = try {
        val keyguard = context.applicationContext.getSystemService(KeyguardManager::class.java)
        keyguard?.isKeyguardLocked ?: true
    } catch (_: Throwable) {
        true
    }

    /**
     * 接听失败（或 Dart 侧兜底）：立即作废 answer 豁免并回锁；即使当前不在 ANSWERING
     * 也会（enabled 时）强制锁定，确保 fail-closed。
     */
    fun cancelCallExemption(context: Context): Map<String, Any?> {
        ensureInitialized(context)
        cancelAnswerTimer()
        NativeCallActionBus.clearPendingAnswers()
        policy.cancelAnswerExemption()
        refreshUi()
        Log.i(TAG, "answer_exemption_cancelled enabled=${policy.enabled} locked=${policy.locked}")
        maybeAutoPrompt()
        return linkedMapOf("ok" to true)
    }

    /**
     * 通话结束（Dart 的本地挂断和远端 ended 都会调用）：强制下次入口验证。
     * 若当前 Activity 在前台，就立刻退到后台；如果已在后台则不 bring-to-front。
     */
    fun onCallEnded(context: Context): Map<String, Any?> {
        ensureInitialized(context)
        // 结束通话会重新上锁；任何尚未完成的系统验证都必须作废，不能让它把锁解开。
        cancelActivePrompt("call_ended", "通话已结束，应用已重新锁定，请重新验证身份。")
        cancelAnswerTimer()
        NativeCallActionBus.clearPendingAnswers()
        policy.onCallEnded()
        refreshUi()
        Log.i(TAG, "call_ended enabled=${policy.enabled} locked=${policy.locked}")
        val activity = activityRef?.get()
        if (resumed && activity != null && !activity.isFinishing) {
            mainHandler.post {
                if (activityRef?.get() === activity && resumed && !activity.isFinishing) {
                    moveTaskToBackground(activity)
                }
            }
        }
        return linkedMapOf("ok" to true)
    }

    // ---------------------------------------------------------------- overlay refresh

    private fun refreshUi() {
        activityRef?.get() ?: return
        val ui = policy.currentUi()
        if (ui == LockUiState.LOCKED && lastUi != LockUiState.LOCKED) {
            // 每次新的锁定事件只允许自动弹一次。手动取消后同一次锁定内不再自动弹。
            autoPrompted = false
        }
        lastUi = ui
        val lockView = overlay
        val flutter = flutterView
        when (ui) {
            LockUiState.NONE -> {
                lockView?.render(LockUiState.NONE)
                if (flutter != null) {
                    flutter.visibility = flutterOriginalVisibility
                    flutter.importantForAccessibility = flutterOriginalImportant
                }
            }
            LockUiState.LOCKED, LockUiState.ANSWERING -> {
                lockView?.render(ui)
                if (flutter != null) {
                    flutter.visibility = View.INVISIBLE
                    flutter.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
                }
            }
        }
    }

    // ------------------------------------------------------------ enable/disable/auth

    fun enableAppLock(activity: Activity?, callback: (Map<String, Any?>) -> Unit) {
        val context = activity ?: appContext
        if (context == null) {
            callback(linkedMapOf("ok" to false, "code" to "no_activity", "message" to "当前没有可用界面。"))
            return
        }
        ensureInitialized(context)
        if (policy.enabled) {
            callback(linkedMapOf("ok" to true, "enabled" to true))
            return
        }
        if (activity == null || activity.isFinishing) {
            callback(authFailure(context, "no_activity", "当前没有可用界面，请回到应用设置后再试。"))
            return
        }
        val strong = strongAuthenticateCode(activity)
        if (strong != BiometricManager.BIOMETRIC_SUCCESS) {
            callback(authFailure(activity, strongFailureCode(strong), strongFailureMessage(strong)))
            return
        }
        startBiometric(activity, AuthPurpose.ENABLE, callback)
    }

    fun disableAppLock(activity: Activity?, callback: (Map<String, Any?>) -> Unit) {
        val context = activity ?: appContext
        if (context == null) {
            callback(linkedMapOf("ok" to false, "code" to "no_activity", "message" to "当前没有可用界面。"))
            return
        }
        ensureInitialized(context)
        if (!policy.enabled) {
            callback(linkedMapOf("ok" to true, "enabled" to false))
            return
        }
        if (activity == null || activity.isFinishing) {
            callback(authFailure(context, "no_activity", "当前没有可用界面，请回到应用设置后再试。"))
            return
        }
        // 认证允许 STRONG|DEVICE_CREDENTIAL 兜底：即使强生物识别后来失效，也仍可用锁屏凭据关闭。
        startBiometric(activity, AuthPurpose.DISABLE, callback)
    }

    private fun requestUnlockFromOverlay() {
        val activity = activityRef?.get() ?: return
        if (promptInFlight) return
        if (!policy.enabled || !policy.locked) return
        if (activity.isFinishing) return
        startBiometric(activity, AuthPurpose.UNLOCK, null)
    }

    private fun maybeAutoPrompt() {
        if (!resumed || promptInFlight || autoPrompted) return
        if (!policy.enabled || !policy.locked) return
        val activity = activityRef?.get() ?: return
        if (activity.isFinishing) return
        autoPrompted = true
        startBiometric(activity, AuthPurpose.UNLOCK, null)
    }

    private fun startBiometric(
        activity: Activity,
        purpose: AuthPurpose,
        callback: ((Map<String, Any?>) -> Unit)?,
    ) {
        if (promptInFlight) {
            callback?.invoke(authFailure(activity, "auth_in_progress", "身份验证正在进行，请稍候。"))
            return
        }
        if (purpose == AuthPurpose.UNLOCK) autoPrompted = true
        promptInFlight = true
        val seq = ++promptSeqCounter
        activePromptSeq = seq
        val cancellation = CancellationSignal()
        activeCancellation = cancellation
        activePromptCallback = callback
        val title = when (purpose) {
            AuthPurpose.ENABLE -> "开启应用锁"
            AuthPurpose.DISABLE -> "关闭应用锁"
            AuthPurpose.UNLOCK -> "解锁 TailPhone"
        }
        val allowed = BiometricManager.Authenticators.BIOMETRIC_STRONG or
            BiometricManager.Authenticators.DEVICE_CREDENTIAL
        try {
            val prompt = BiometricPrompt.Builder(activity)
                .setTitle(title)
                .setSubtitle("验证身份以保护短信与通话")
                .setAllowedAuthenticators(allowed)
                .setConfirmationRequired(false)
                .build()
            activeBiometricPrompt = prompt
            prompt.authenticate(
                cancellation,
                activity.mainExecutor,
                object : BiometricPrompt.AuthenticationCallback() {
                    override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                        handleAuthSucceeded(seq, purpose)
                    }

                    override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                        handleAuthError(seq, errorCode, errString?.toString())
                    }
                },
            )
        } catch (error: Throwable) {
            if (activePromptSeq == seq) {
                clearPromptSession()
                Log.w(TAG, "biometric_prompt_unavailable ${error.javaClass.simpleName}")
                callback?.invoke(
                    authFailure(
                        activity,
                        "biometric_unavailable",
                        "无法启动身份验证，请确认已设置锁屏密码或录入指纹后重试。",
                    ),
                )
            }
        }
    }

    private fun handleAuthSucceeded(seq: Long, purpose: AuthPurpose) {
        if (seq != activePromptSeq) return
        val callback = activePromptCallback
        val app = appContext
        clearPromptSession()
        if (app == null) return
        val result: Map<String, Any?> = when (purpose) {
            AuthPurpose.UNLOCK -> {
                policy.onAuthenticated()
                refreshUi()
                Log.i(TAG, "unlocked")
                linkedMapOf("ok" to true, "enabled" to true)
            }
            AuthPurpose.ENABLE -> {
                if (!persistEnabled(true)) {
                    authFailure(app, "persist_failed", "无法保存应用锁设置，请重试。")
                } else {
                    policy.setEnabled(true)
                    refreshUi()
                    Log.i(TAG, "app_lock_enabled")
                    linkedMapOf("ok" to true, "enabled" to true)
                }
            }
            AuthPurpose.DISABLE -> {
                if (!persistEnabled(false)) {
                    authFailure(app, "persist_failed", "无法保存应用锁设置，请重试。")
                } else {
                    policy.setEnabled(false)
                    refreshUi()
                    Log.i(TAG, "app_lock_disabled")
                    linkedMapOf("ok" to true, "enabled" to false)
                }
            }
        }
        callback?.invoke(result)
    }

    private fun handleAuthError(seq: Long, errorCode: Int, errString: String?) {
        if (seq != activePromptSeq) return
        val callback = activePromptCallback
        val app = appContext
        clearPromptSession()
        if (app == null) return
        val (code, message) = mapBiometricError(errorCode)
        Log.w(TAG, "auth_error code=$errorCode")
        refreshUi()
        callback?.invoke(authFailure(app, code, message))
    }

    private fun mapBiometricError(errorCode: Int): Pair<String, String> = when (errorCode) {
        BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
        BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
        -> "auth_canceled" to "已取消身份验证。"
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT,
        BiometricPrompt.BIOMETRIC_ERROR_LOCKOUT_PERMANENT,
        -> "biometric_lockout" to "生物识别已暂时锁定，请使用锁屏密码或稍后重试。"
        BiometricPrompt.BIOMETRIC_ERROR_NO_BIOMETRICS -> "biometric_not_enrolled" to "尚未录入指纹或面容。"
        BiometricPrompt.BIOMETRIC_ERROR_NO_DEVICE_CREDENTIAL ->
            "biometric_unavailable" to "需要先设置锁屏密码或录入指纹后再验证。"
        BiometricPrompt.BIOMETRIC_ERROR_HW_UNAVAILABLE,
        BiometricPrompt.BIOMETRIC_ERROR_HW_NOT_PRESENT,
        -> "biometric_unavailable" to "生物识别硬件暂时不可用。"
        BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> "auth_timeout" to "身份验证超时，请重试。"
        BiometricPrompt.BIOMETRIC_ERROR_SECURITY_UPDATE_REQUIRED ->
            "biometric_update_required" to "需要更新系统安全组件后才能使用生物识别。"
        else -> "auth_error_$errorCode" to "身份验证未通过，请重试。"
    }

    private fun clearPromptSession() {
        activePromptSeq = 0L
        promptInFlight = false
        activeCancellation = null
        activeBiometricPrompt = null
        activePromptCallback = null
    }

    private fun cancelPromptForDestroy() {
        cancelActivePrompt("activity_destroyed", "界面已关闭，身份验证已取消。")
    }

    /**
     * 取消进行中的系统验证并回填调用方失败结果（若来自 MethodChannel）。
     * 先让 seq 失效再 cancel：CancelSignal 可能同步触发 onAuthenticationError，必须被忽略。
     */
    private fun cancelActivePrompt(code: String, message: String) {
        val seq = activePromptSeq
        if (seq == 0L) return
        val callback = activePromptCallback
        val app = appContext
        val cancellation = activeCancellation
        clearPromptSession()
        try {
            cancellation?.cancel()
        } catch (_: Throwable) {
        }
        if (callback != null && app != null) callback(authFailure(app, code, message))
    }

    private fun persistEnabled(value: Boolean): Boolean {
        val preferences = prefs ?: return false
        return try {
            preferences.edit().putBoolean(KEY_APP_LOCK_ENABLED, value).commit()
        } catch (_: Throwable) {
            false
        }
    }

    // ------------------------------------------------------------------- settings UI

    fun openBiometricSettings(activity: Activity?, context: Context): Map<String, Any?> {
        val starter: Context = activity ?: context.applicationContext
        val flags = if (activity == null) Intent.FLAG_ACTIVITY_NEW_TASK else 0
        try {
            val intent = Intent(Settings.ACTION_BIOMETRIC_ENROLL).apply {
                putExtra(
                    Settings.EXTRA_BIOMETRIC_AUTHENTICATORS_ALLOWED,
                    BiometricManager.Authenticators.BIOMETRIC_STRONG,
                )
                addFlags(flags)
            }
            starter.startActivity(intent)
            return linkedMapOf("ok" to true, "opened" to "biometric_enroll")
        } catch (_: Throwable) {
        }
        try {
            val intent = Intent(Settings.ACTION_SECURITY_SETTINGS).apply { addFlags(flags) }
            starter.startActivity(intent)
            return linkedMapOf("ok" to true, "opened" to "security_settings")
        } catch (error: Throwable) {
            return linkedMapOf(
                "ok" to false,
                "code" to "open_settings_failed",
                "message" to "无法打开系统设置：${error.message ?: error.javaClass.simpleName}",
            )
        }
    }

    fun openNotificationSettings(activity: Activity?, context: Context): Map<String, Any?> {
        val starter: Context = activity ?: context.applicationContext
        val flags = if (activity == null) Intent.FLAG_ACTIVITY_NEW_TASK else 0
        try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
                addFlags(flags)
            }
            starter.startActivity(intent)
            return linkedMapOf("ok" to true, "opened" to "app_notification_settings")
        } catch (error: Throwable) {
            return linkedMapOf(
                "ok" to false,
                "code" to "open_settings_failed",
                "message" to "无法打开系统通知设置：${error.message ?: error.javaClass.simpleName}",
            )
        }
    }
}
