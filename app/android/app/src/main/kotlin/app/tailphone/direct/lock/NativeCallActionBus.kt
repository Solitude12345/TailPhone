package app.tailphone.direct.lock

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.util.ArrayDeque

/**
 * allow native → Dart 的来电动作推送，以及 answer 的 pull 兜底队列。
 *
 * 约定（与 Dart 侧对齐）：
 *  - push method: `nativeCallAction`，平铺参数 {hostId, callId, sessionId, action}；
 *  - answer 的 pull: 仍通过 consumeCallAction 返回 `{ok:true, action:{...}|null}`。
 *
 * 推送成功（Dart 回调 success）后会移除对应 pending answer；推送失败/无 Dart handler
 * 时保留 pending，供 Dart 下次 consumeCallAction 拉取。decline 不排队：无 Dart 时直接 drop
 * （fail-closed，绝不能因此拉起 Activity）。任何没有 MethodChannel 的场景都不会抛异常。
 */
object NativeCallActionBus {
    private const val TAG = "TailPhoneCallAction"
    const val METHOD_NATIVE_CALL_ACTION = "nativeCallAction"

    private data class PendingAnswer(val id: Long, val payload: Map<String, Any?>)

    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()
    private val pendingAnswers = ArrayDeque<PendingAnswer>()
    private var nextPendingId = 0L
    private var channel: MethodChannel? = null

    fun attachChannel(channel: MethodChannel) {
        synchronized(stateLock) { this.channel = channel }
    }

    fun detachChannel(channel: MethodChannel?) {
        synchronized(stateLock) { if (this.channel === channel) this.channel = null }
    }

    /**
     * 记录一条已验证的 answer 并立即尝试 push。即使 push 发给 Dart 时 handler 尚未注册，
     * pending 仍在队列里，Dart 可在初始化/resume 时通过 consumeCallAction 拉取。
     */
    fun queueAndPushAnswer(hostId: String, callId: String, sessionId: String?) {
        val payload = actionPayload(hostId, callId, sessionId, "answer")
        val pendingId = synchronized(stateLock) {
            nextPendingId += 1L
            pendingAnswers.addLast(PendingAnswer(nextPendingId, payload))
            nextPendingId
        }
        push(
            payload = payload,
            onDelivered = {
                synchronized(stateLock) {
                    pendingAnswers.removeAll { it.id == pendingId }
                }
            },
        )
    }

    /** 拒接只推给 Dart，不排队；没有 Dart engine 时丢弃并记录日志（fail-closed）。 */
    fun pushDecline(hostId: String, callId: String, sessionId: String?) {
        push(
            payload = actionPayload(hostId, callId, sessionId, "decline"),
            onDelivered = null,
        )
    }

    /** consumeCallAction 的 pull 兜底：取出最早一条尚未被 push 成功确认的 answer。 */
    fun takePendingAnswer(): Map<String, Any?>? = synchronized(stateLock) {
        pendingAnswers.pollFirst()?.payload
    }

    /** 豁免被取消/超时/接听被离开/通话结束时丢弃所有旧 pending，避免之后被误消费。 */
    fun clearPendingAnswers() {
        synchronized(stateLock) { pendingAnswers.clear() }
    }

    /** 仅丢弃某通电话的旧 answer（例如该来电 stop/被新 ring 覆盖时）。 */
    fun discardPendingAnswers(hostId: String, callId: String) {
        synchronized(stateLock) {
            pendingAnswers.removeAll {
                it.payload["hostId"] == hostId && it.payload["callId"] == callId
            }
        }
    }

    private fun actionPayload(
        hostId: String,
        callId: String,
        sessionId: String?,
        action: String,
    ): Map<String, Any?> = linkedMapOf(
        "hostId" to hostId,
        "callId" to callId,
        "sessionId" to sessionId,
        "action" to action,
    )

    private fun push(payload: Map<String, Any?>, onDelivered: (() -> Unit)?) {
        val target = synchronized(stateLock) { channel } ?: run {
            Log.w(TAG, "No Dart channel; call action kept pending only if answer")
            return
        }
        val dispatch = Runnable {
            try {
                target.invokeMethod(
                    METHOD_NATIVE_CALL_ACTION,
                    payload,
                    object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            onDelivered?.invoke()
                        }

                        override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                            // Dart handler 尚未注册/抛错：answer 保留 pending 给 pull 兜底。
                            Log.w(TAG, "nativeCallAction push failed: $errorCode")
                        }

                        override fun notImplemented() {
                            Log.w(TAG, "nativeCallAction is not implemented in Dart yet")
                        }
                    },
                )
            } catch (error: Throwable) {
                Log.w(TAG, "nativeCallAction push threw ${error.javaClass.simpleName}")
            }
        }
        if (Looper.myLooper() == Looper.getMainLooper()) {
            dispatch.run()
        } else {
            mainHandler.post(dispatch)
        }
    }
}
