package app.tailphone.direct.notify

import java.net.URLEncoder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest

/**
 * 纯 Kotlin 的通知唯一标识计算（无 Android 依赖，可 JVM 单测）。
 *
 * 每个 (hostId, callId) 拥有独立的 tag 与 notificationId；每个动作拥有由 hostId/callId/action
 * 派生出的唯一 data URI 与 requestCode。只改 extras 不会改变 PendingIntent 身份，因此 data URI 是必需的。
 */
object CallNotificationIdentity {
    val ID_PATTERN = Regex("^[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}$")

    const val ACTION_RING = "ring"
    const val ACTION_STOP = "stop"
    const val ACTION_UPDATE = "update"
    const val ACTION_ANSWER = "answer"
    const val ACTION_DECLINE = "decline"
    const val ACTION_OPEN = "open"

    fun key(hostId: String, callId: String): String = "$hostId\u0000$callId"

    fun tag(hostId: String, callId: String): String = "tailphone.call." + sha256Hex(key(hostId, callId))

    fun notificationId(hostId: String, callId: String): Int {
        val bytes = sha256(key(hostId, callId))
        val value = ((bytes[0].toInt() and 0xFF).toLong() shl 24) or
            ((bytes[1].toInt() and 0xFF).toLong() shl 16) or
            ((bytes[2].toInt() and 0xFF).toLong() shl 8) or
            (bytes[3].toInt() and 0xFF).toLong()
        // 20000..800019999，远离前台服务保留 ID 1001/1002。
        return 20000 + (value % 800_000_000L).toInt()
    }

    // ----------------------------------------------------------- 隐私短信通知标识
    // 只由 hostId+smsId 派生；不把号码/正文放进 tag、data URI 或 extras。

    fun smsHash(hostId: String, smsId: String): String =
        sha256Hex("sms\u0000$hostId\u0000$smsId")

    fun smsTag(hostId: String, smsId: String): String = "tailphone.sms." + smsHash(hostId, smsId)

    fun smsNotificationId(hostId: String, smsId: String): Int {
        val bytes = sha256("sms\u0000$hostId\u0000$smsId")
        val value = ((bytes[0].toInt() and 0xFF).toLong() shl 24) or
            ((bytes[1].toInt() and 0xFF).toLong() shl 16) or
            ((bytes[2].toInt() and 0xFF).toLong() shl 8) or
            (bytes[3].toInt() and 0xFF).toLong()
        // 同样避开前台服务保留 ID 1001/1002；与来电通知靠 tag 区分，不依赖 ID 唯一。
        return 40000 + (value % 800_000_000L).toInt()
    }

    fun smsDataUri(hostId: String, smsId: String): String = "tailphone://sms/" + smsHash(hostId, smsId)

    fun smsRequestCode(hostId: String, smsId: String): Int {
        val bytes = sha256("sms-open\u0000$hostId\u0000$smsId")
        val value = ((bytes[0].toInt() and 0x7F) shl 24) or
            ((bytes[1].toInt() and 0xFF) shl 16) or
            ((bytes[2].toInt() and 0xFF) shl 8) or
            (bytes[3].toInt() and 0xFF)
        return value and 0x7FFFFFFF
    }

    // ----------------------------------------------------------- 未接来电历史提醒

    fun missedHash(hostId: String, callId: String): String =
        sha256Hex("missed\u0000$hostId\u0000$callId")

    fun missedTag(hostId: String, callId: String): String = "tailphone.missed." + missedHash(hostId, callId)

    fun missedNotificationId(hostId: String, callId: String): Int {
        val bytes = sha256("missed\u0000$hostId\u0000$callId")
        val value = ((bytes[0].toInt() and 0xFF).toLong() shl 24) or
            ((bytes[1].toInt() and 0xFF).toLong() shl 16) or
            ((bytes[2].toInt() and 0xFF).toLong() shl 8) or
            (bytes[3].toInt() and 0xFF).toLong()
        // 避开前台服务通知 ID（1001/1002）与短信/来电通知的 ID 区段。
        return 60000 + (value % 800_000_000L).toInt()
    }

    fun missedDataUri(hostId: String, callId: String): String = "tailphone://missed/" + missedHash(hostId, callId)

    fun missedRequestCode(hostId: String, callId: String, tag: String = "missed"): Int {
        val bytes = sha256("$tag\u0000$hostId\u0000$callId")
        val value = ((bytes[0].toInt() and 0x7F) shl 24) or
            ((bytes[1].toInt() and 0xFF) shl 16) or
            ((bytes[2].toInt() and 0xFF) shl 8) or
            (bytes[3].toInt() and 0xFF)
        return value and 0x7FFFFFFF
    }

    fun dataUri(hostId: String, callId: String, action: String, sessionId: String? = null): String {
        val base = "tailphone://call/${enc(hostId)}/${enc(callId)}/${enc(action)}"
        return if (sessionId == null) base else "$base?s=${enc(sessionId)}"
    }

    fun requestCode(hostId: String, callId: String, action: String, sessionId: String? = null): Int {
        val bytes = sha256(dataUri(hostId, callId, action, sessionId))
        val value = ((bytes[0].toInt() and 0x7F) shl 24) or
            ((bytes[1].toInt() and 0xFF) shl 16) or
            ((bytes[2].toInt() and 0xFF) shl 8) or
            (bytes[3].toInt() and 0xFF)
        return value and 0x7FFFFFFF
    }

    private fun enc(value: String): String = URLEncoder.encode(value, StandardCharsets.UTF_8.name()).replace("+", "%20")

    private fun sha256(value: String): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(value.toByteArray(StandardCharsets.UTF_8))

    private fun sha256Hex(value: String): String =
        sha256(value).joinToString("") { "%02x".format(it) }
}
