package app.tailphone.direct.host

import org.json.JSONObject

/**
 * 电话能力后端。
 *
 * 引入这一层的目的：把「电话能力从哪来」与「控制面怎么用电话能力」解耦。
 *  - 特权通道：经 ADB / root / Shizuku 获得 shell 身份，跑在 `:privileged`，能力最全
 *    （精确通话状态、通话语音、切卡），但需要用户做一次额外授权。它仍由
 *    [TelephonyBridgeController] 自己持有 AIDL 生命周期，尚未拆成独立类。
 *  - [PublicApiTelephonyBackend]：只用公开 API，普通用户装上点几次「允许」即可，
 *    覆盖短信收发 / 拨号 / 接听挂断 / 通话记录 / 来电通知，但拿不到通话语音与切卡。
 *
 * 所有 op 与返回结构沿用现有 v1 约定，参考实现见 `bridge/telephony/TelephonyCore.java`。
 * 新增后端必须返回与特权实现**同名同义**的字段，否则控制面与客户端会解析失败。
 */
interface TelephonyBackend {
    /** 稳定标识，用于诊断与 UI：`privileged-shell` / `public-api`。 */
    val id: String

    /** 人读名称，用于界面展示。 */
    val displayName: String

    /** 是否通过 shell/root 等特权身份获得系统能力。 */
    val privileged: Boolean

    /**
     * 该后端**当前实际**支持的 op 集合。必须随运行状态变化（例如公开 API 模式下
     * 用户拒绝了 READ_SMS，就不应该再声称支持 [TelephonyOps.SEND]）。
     */
    val capabilities: Set<String>

    /** 建立监听与初始化；同一后端重复调用应当是幂等的。 */
    fun start(listener: TelephonyBackendListener)

    /** 停止事件投递与采集，但保留后端实例以便同一次会话内恢复。 */
    fun stop()

    /** 受控请求。只接受 [TelephonyOps] 中的 op，且必须已在 [capabilities] 内。 */
    fun request(op: String, args: Map<String, Any?>): JSONObject

    /** 诊断信息（不包含号码、短信正文等敏感内容）。 */
    fun diagnostics(): Map<String, Any?>
}

/** 后端向控制面回传事件与去重标记的出口。 */
interface TelephonyBackendListener {
    /**
     * 事件 JSON，格式与 `IHostEvents.event` 一致：
     * `{"event":"call"|"media"|"error"|"sms_status", ...}`。
     */
    fun onEvent(value: String)

    /** 幂等标记：同一次操作重复执行时必须返回 false，避免重复发短信/重复拨号。 */
    fun markAttempt(id: String): Boolean

    /** 通话 PCM（仅特权后端会产生；公开 API 后端不会调用）。 */
    fun onPcm(frame: ByteArray)
}

/** v1 电话操作白名单与能力分级。 */
object TelephonyOps {
    const val STATUS = "status"
    const val HISTORY = "history"
    /**
     * 系统通话记录（`content://call_log/calls`）。
     *
     * 与 [HISTORY]（短信）分开成独立 op 的原因：两者权限模型完全不同
     * （`READ_SMS` vs `READ_CALL_LOG`），公开 API 模式下用户可能只授其一；
     * 合在一个 op 里会让「只缺通话记录权限」退化成整条历史都不可用。
     */
    const val CALL_LOG = "call_log"
    const val SEND = "send"
    const val DIAL = "dial"
    const val ANSWER = "answer"
    const val HANGUP = "hangup"
    const val SWITCH_PROFILE = "switch_profile"
    const val MEDIA_PREPARE = "media_prepare"
    const val MEDIA_START = "media_start"
    const val MEDIA_STOP = "media_stop"
    // 远程控制（屏幕镜像 + 输入注入）：只有 :privileged 的 UiAutomation 能提供。
    const val REMOTE_BEGIN = "remote_begin"
    const val REMOTE_FRAME = "remote_frame"
    const val REMOTE_INPUT = "remote_input"
    const val REMOTE_END = "remote_end"

    /** 协议里全部合法 op。 */
    val ALL: Set<String> = setOf(
        STATUS, HISTORY, CALL_LOG, SEND, DIAL, ANSWER, HANGUP,
        SWITCH_PROFILE, MEDIA_PREPARE, MEDIA_START, MEDIA_STOP,
        REMOTE_BEGIN, REMOTE_FRAME, REMOTE_INPUT, REMOTE_END,
    )

    /**
     * 普通用户无需任何特权即可获得的能力（公开 API 模式）。
     * 注意 [STATUS] 在公开 API 模式下是**降级**版本：没有精确通话状态与媒体能力。
     * [CALL_LOG] 同样只需要运行时权限 `READ_CALL_LOG`，不需要 shell 身份。
     */
    val PUBLIC_API: Set<String> = setOf(STATUS, HISTORY, CALL_LOG, SEND, DIAL, ANSWER, HANGUP)

    /** 必须 shell/root 的能力：切卡、通话语音采集与远程控制（UiAutomation）。 */
    val PRIVILEGED_ONLY: Set<String> = setOf(
        SWITCH_PROFILE, MEDIA_PREPARE, MEDIA_START, MEDIA_STOP,
        REMOTE_BEGIN, REMOTE_FRAME, REMOTE_INPUT, REMOTE_END,
    )

    /** 中文能力说明，用于 UI 与错误信息。 */
    fun describe(op: String): String = when (op) {
        STATUS -> "设备与通话状态"
        HISTORY -> "短信与通话记录"
        CALL_LOG -> "系统通话记录"
        SEND -> "发送短信"
        DIAL -> "拨出电话"
        ANSWER -> "接听来电"
        HANGUP -> "挂断通话"
        SWITCH_PROFILE -> "切换 SIM 配置"
        MEDIA_PREPARE, MEDIA_START -> "通话语音采集"
        MEDIA_STOP -> "停止通话语音采集"
        REMOTE_BEGIN, REMOTE_FRAME, REMOTE_INPUT, REMOTE_END -> "远程控制屏幕与输入"
        else -> op
    }
}
