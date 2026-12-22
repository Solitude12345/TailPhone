package app.tailphone.direct.host

import java.nio.charset.StandardCharsets
import java.security.MessageDigest

enum class AttemptDecision { NEW, DUPLICATE, CONFLICT }

/**
 * 纯 Kotlin 的请求去重规则（可 JVM 单测），由 HostStore 在 SQLite 中持久化。
 *
 *  - 同一 requestId + 同一 op + 同一参数摘要：DUPLICATE（不得再次执行副作用）。
 *  - 同一 requestId + 不同参数摘要：CONFLICT（拒绝，不覆盖旧记录）。
 *  - 新 requestId：NEW（先落 pending，再调用系统 API；结果未知时保持 unknown，禁止自动重试）。
 */
object AttemptPolicy {
    const val STATUS_PENDING = "pending"

    private val SENSITIVE_KEYS = setOf(
        "number", "body", "phoneNumber", "line1", "iccid", "imsi", "token", "authKey", "authUrl",
        "password", "pin", "puk", "smsCode", "verificationCode", "otp", "targetLabel",
    )

    fun decide(existingDigest: String?, incomingDigest: String): AttemptDecision = when {
        existingDigest == null -> AttemptDecision.NEW
        existingDigest == incomingDigest -> AttemptDecision.DUPLICATE
        else -> AttemptDecision.CONFLICT
    }

    fun digest(op: String, args: Map<String, Any?>): String = sha256Hex(op + "\n" + canonicalArgs(args))

    /** 参数规范化：键按字典序排序，值递归序列化，结果与 Map 插入顺序无关。 */
    fun canonicalArgs(args: Map<String, Any?>): String =
        args.toSortedMap().entries.joinToString("&") { entry ->
            quote(entry.key) + "=" + canonicalValue(entry.value)
        }

    private fun canonicalValue(value: Any?): String = when (value) {
        null -> "null"
        is Boolean -> "b:$value"
        is Number -> "n:" + value.toString()
        is String -> "s:" + quote(value)
        is Map<*, *> -> {
            val sorted = value.entries
                .map { it.key.toString() to it.value }
                .sortedBy { it.first }
            "m:{" + sorted.joinToString(",") { quote(it.first) + "=" + canonicalValue(it.second) } + "}"
        }
        is Iterable<*> -> "l:[" + value.joinToString(",") { canonicalValue(it) } + "]"
        is Array<*> -> "l:[" + value.joinToString(",") { canonicalValue(it) } + "]"
        else -> "o:" + quote(value.javaClass.name)
    }

    /** 本地日志摘要：号码、正文、ICCID、令牌等一律脱敏，只保留长度。 */
    fun summarize(op: String, args: Map<String, Any?>): String {
        val parts = args.toSortedMap().entries.map { entry ->
            val key = entry.key
            val rendered = if (SENSITIVE_KEYS.any { key.equals(it, ignoreCase = true) }) {
                val length = entry.value?.toString()?.length ?: 0
                "<redacted:len=$length>"
            } else {
                when (val value = entry.value) {
                    null -> "null"
                    is Boolean, is Number -> value.toString()
                    is String -> if (value.length <= 48) value else value.take(32) + "…(len=${value.length})"
                    else -> "<${value.javaClass.simpleName}>"
                }
            }
            "$key=$rendered"
        }
        return op + " " + parts.joinToString(" ")
    }

    /** 结果摘要同样禁止携带号码/短信正文/验证码。 */
    fun summarizeResult(result: Map<String, Any?>?): String? {
        if (result == null) return null
        return result.toSortedMap().entries.joinToString(" ") { entry ->
            val key = entry.key
            val value = entry.value
            when {
                value == null -> "$key=null"
                SENSITIVE_KEYS.any { key.equals(it, ignoreCase = true) } -> "$key=<redacted:len=${value.toString().length}>"
                value is Boolean || value is Number -> "$key=$value"
                value is String && value.length <= 40 && !value.all { it.isDigit() } -> "$key=$value"
                else -> "$key=<${value.javaClass.simpleName}>"
            }
        }.take(500)
    }

    private fun quote(value: String): String = buildString {
        append('"')
        for (ch in value) {
            when (ch) {
                '\\' -> append("\\\\")
                '"' -> append("\\\"")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\u0000' -> append("\\0")
                else -> append(ch)
            }
        }
        append('"')
    }

    fun sha256Hex(value: String): String =
        MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(StandardCharsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
}
