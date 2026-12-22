package app.tailphone.direct.lock

import android.os.SystemClock

/** 当前 MainActivity 应该呈现的原生界面。 */
enum class LockUiState {
    /** 未锁定：Flutter 内容可见。 */
    NONE,

    /** 已锁定：不透明锁 overlay，隐藏 FlutterView。 */
    LOCKED,

    /** 通知内「接听」的免验证过渡态：显示「正在接听…」，等 Dart 确认通话页。 */
    ANSWERING,
}

/**
 * 应用锁的纯状态机（不依赖 Activity / Flutter），便于 JVM 单测。
 *
 * 规则：
 *  - enabled 是唯一持久化状态；进程重启后当次为冷启动，enabled ⇒ 首次 UI 必须验证。
 *  - 同一进程内首次创建 Activity 视为冷启动入口；之后按 onStop 记录的后台时间判断 60s。
 *  - 屏幕关闭立即锁定（不等 60s）。
 *  - 有效的一次性 answer grant 可从 LOCKED 进入 ANSWERING；confirm 后才显示 Flutter；
 *    超时/离开页面/取消失败都会回到 LOCKED（enabled 时）。
 *  - **钥匙串门控**：confirmAnswer 只有在设备已解锁（isKeyguardLocked == false）时才解除锁定；
 *    锁屏状态下从通知接听不会解除应用锁，遮罩保持到设备解锁后再次 confirm。
 */
class AppLockPolicy(
    private val clock: () -> Long = { SystemClock.elapsedRealtime() },
    private val graceMillis: Long = DEFAULT_GRACE_MILLIS,
    private val answerTtlMillis: Long = DEFAULT_ANSWER_TTL_MILLIS,
) {
    var enabled: Boolean = false
        private set

    var locked: Boolean = false
        private set

    var answering: Boolean = false
        private set

    /** 本次后台开始的 elapsedRealtime；onStart 检查一次后消费，认证成功也会清除。 */
    var backgroundedAt: Long? = null
        private set

    /** 本进程是否已经创建过 MainActivity（冷启动判定用）。 */
    var processAttached: Boolean = false
        private set

    /**
     * 只读诊断标志：最近一次 [confirmAnswer] 是否因为设备仍处于锁屏而被拒绝解除应用锁。
     * 仅用于诊断（不打印号码），**不参与**任何解锁判定。
     */
    var answerUnlockBlockedByKeyguard: Boolean = false
        private set

    private var answerHostId: String? = null
    private var answerCallId: String? = null
    private var answerSessionId: String? = null
    private var answerStartedAt: Long = 0L

    fun setEnabled(value: Boolean) {
        enabled = value
        locked = false
        clearAnswer()
        backgroundedAt = null
    }

    /** 每次进程内首次 Activity onCreate（且仅在尚未 attach 过时）执行冷启动锁定。 */
    fun onActivityCreated() {
        if (processAttached) return
        processAttached = true
        if (enabled) lockInternal()
    }

    /**
     * 后台计时起点。若在「正在接听」过渡态中离开（Home/切走/锁屏），
     * 立即作废免验证并回锁，避免未确认的接听豁免被带到后台。
     */
    fun onStop(now: Long = clock()) {
        if (answering) {
            clearAnswer()
            backgroundedAt = now
            if (enabled) locked = true else locked = false
            return
        }
        if (backgroundedAt == null) backgroundedAt = now
    }

    /** 回到前台：连续后台 ≥ graceMillis 则锁定；返回当前应显示的 UI 状态。 */
    fun onStart(now: Long = clock()): LockUiState {
        if (answering) {
            if (!isAnswerExpired(now)) return LockUiState.ANSWERING
            clearAnswer()
            backgroundedAt = null
            if (enabled) locked = true
            return currentUi(now)
        }
        if (enabled) {
            val since = backgroundedAt
            if (since != null) {
                backgroundedAt = null
                if (!locked && now - since >= graceMillis) lockInternal()
            }
        }
        return currentUi(now)
    }

    /** 灭屏/锁屏：立即锁；不再等 60s。 */
    fun onScreenOff() {
        clearAnswer()
        backgroundedAt = null
        if (enabled) locked = true
    }

    fun onAuthenticated() {
        locked = false
        clearAnswer()
        backgroundedAt = null
    }

    fun beginAnswering(
        hostId: String,
        callId: String,
        sessionId: String?,
        now: Long = clock(),
    ) {
        answerHostId = hostId
        answerCallId = callId
        answerSessionId = sessionId
        answerStartedAt = now
        answering = true
        locked = false
        backgroundedAt = null
    }

    fun isAnswerExpired(now: Long = clock()): Boolean =
        answering && now - answerStartedAt >= answerTtlMillis

    /**
     * Dart 已接受来电并显示通话页：解除 ANSWERING。
     *
     * **钥匙串门控**：只有在设备本身已解锁（`KeyguardManager.isKeyguardLocked == false`）时才允许
     * 把 `locked` 置为 false。锁屏状态下从通知接听**不会**解除应用锁——遮罩与 FlutterView 隐藏
     * 保持原样（通话照常继续，通知动作仍可挂断），否则任何能点到锁屏通知的人都等于绕过了生物识别。
     *
     * @param keyguardLocked 当前系统锁屏状态，由调用方（AppLockManager）查询 KeyguardManager 得到。
     * @return true 表示已解除锁定；false 表示未解除（超时、标识不匹配、或仍处于锁屏）。
     */
    fun confirmAnswer(
        hostId: String,
        callId: String,
        keyguardLocked: Boolean,
        now: Long = clock(),
    ): Boolean {
        if (!answering) return false
        if (answerHostId != hostId || answerCallId != callId) return false
        if (isAnswerExpired(now)) {
            clearAnswer()
            backgroundedAt = null
            locked = enabled
            return false
        }
        if (keyguardLocked) {
            // 保持 ANSWERING 过渡态与 locked=true：overlay 不撤、FlutterView 继续隐藏，
            // 但通话不受影响（接听动作已由 NativeCallActionBus 下发）。
            // 设备解锁后 Dart 会再次调用本方法，届时才真正解除。
            answerUnlockBlockedByKeyguard = true
            locked = true
            return false
        }
        clearAnswer()
        locked = false
        backgroundedAt = null
        return true
    }

    /**
     * 接听失败、超时或被调用方兜底：作废豁免并立即回锁（enabled 时）。
     * 即使当前不在 ANSWERING，也会 force lock，满足 fail-closed 兜底。
     */
    fun cancelAnswerExemption() {
        clearAnswer()
        backgroundedAt = null
        locked = enabled
    }

    /** 通话结束：清豁免、强制下次入口验证；enabled=false 时只清状态。 */
    fun onCallEnded() {
        clearAnswer()
        backgroundedAt = null
        locked = enabled
    }

    fun currentUi(now: Long = clock()): LockUiState {
        if (answering) {
            if (!isAnswerExpired(now)) return LockUiState.ANSWERING
            clearAnswer()
            backgroundedAt = null
            if (enabled) locked = true
        }
        return if (enabled && locked) LockUiState.LOCKED else LockUiState.NONE
    }

    fun answerHostId(): String? = answerHostId
    fun answerCallId(): String? = answerCallId
    fun answerSessionId(): String? = answerSessionId

    private fun lockInternal() {
        locked = true
        clearAnswer()
        backgroundedAt = null
    }

    private fun clearAnswer() {
        answering = false
        answerHostId = null
        answerCallId = null
        answerSessionId = null
        answerStartedAt = 0L
        answerUnlockBlockedByKeyguard = false
    }

    companion object {
        const val DEFAULT_GRACE_MILLIS: Long = 60_000L
        /**
         * 通知内「接听」免验证的等待上限，必须与 Dart `notificationAnswerTimeout` 一致。
         * 这段时间里只显示不透明「正在接听…」并隐藏 FlutterView，所以放宽上限不会
         * 泄露内容，只会降低「被控端接听较慢导致误回锁」的概率。
         */
        const val DEFAULT_ANSWER_TTL_MILLIS: Long = 20_000L
    }
}
