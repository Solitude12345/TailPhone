package app.tailphone.direct.role

/** 本机角色。wire 值与 MethodChannel / SharedPreferences / 原生通知共用。 */
enum class Role(val wire: String) {
    CLIENT("client"),
    HOST("host");

    companion object {
        fun fromWire(value: String?): Role? = entries.firstOrNull { it.wire == value }
    }
}

enum class SwitchState(val wire: String) {
    IDLE("idle"),
    SWITCHING("switching"),
    RECOVERING("recovering");

    companion object {
        fun fromWire(value: String?): SwitchState = entries.firstOrNull { it.wire == value } ?: IDLE
    }
}

enum class ActivationState(val wire: String) {
    UNAVAILABLE("unavailable"),
    REQUIRES_ACTIVATION("requiresActivation"),
    ACTIVATING("activating"),
    ACTIVE("active"),
    /**
     * 没有特权桥，但公开 API 电话通道可用（普通用户路径）：
     * 短信收发 / 拨号 / 接听挂断 / 通话记录可用，**通话语音与切卡不可用**。
     * 这种状态下允许开启托管，只是能力受限。
     */
    PUBLIC_API("publicApi"),
    FAILED("failed");

    /** 是否允许开启托管。 */
    val allowsHosting: Boolean
        get() = this == ACTIVE || this == PUBLIC_API

    companion object {
        fun fromWire(value: String?): ActivationState =
            entries.firstOrNull { it.wire == value } ?: UNAVAILABLE
    }
}
