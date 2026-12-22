package app.tailphone.direct.core

/**
 * 原生层向 Flutter 报告的可处理错误。
 * MethodChannel 统一映射为 result.error(code, message, details)，details 只含可 JSON 序列化的非敏感数据。
 */
class TailPhoneException(
    val code: String,
    message: String,
    val details: Any? = null,
    cause: Throwable? = null,
) : Exception(message, cause)

/** 稳定的错误码（MethodChannel result.error 的 code，以及内部 TailPhoneException.code）。 */
object ErrorCodes {
    const val INVALID_ARGUMENTS = "invalid_arguments"
    const val ROLE_REQUIRED = "role_required"
    const val ROLE_FORBIDDEN = "role_forbidden"
    const val ROLE_SWITCHING = "role_switching"
    const val ACTIVATION_REQUIRED = "activation_required"
    const val CLEANUP_FAILED = "cleanup_failed"
    const val PERSIST_FAILED = "persist_failed"
    const val FOREGROUND_START_DENIED = "foreground_start_denied"
    const val BRIDGE_UNAVAILABLE = "bridge_unavailable"
    const val CALL_NOT_FOUND = "call_not_found"
    const val STALE_GENERATION = "stale_generation"
    const val INTERNAL_ERROR = "internal_error"
}

/** 参数读取工具：MethodChannel 的参数是 Map<*, *>，所有类型都显式校验。 */
object Args {
    private val ID_PATTERN = Regex("^[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}$")

    fun string(args: Map<*, *>, key: String, allowBlank: Boolean = false): String {
        val raw = args[key]
        if (raw !is String) throw TailPhoneException("invalid_arguments", "参数 $key 必须是字符串")
        if (!allowBlank && raw.isBlank()) throw TailPhoneException("invalid_arguments", "参数 $key 不能为空")
        return raw
    }

    fun optionalString(args: Map<*, *>, key: String): String? {
        if (!args.containsKey(key)) return null
        val raw = args[key] ?: return null
        if (raw !is String) throw TailPhoneException("invalid_arguments", "参数 $key 必须是字符串或 null")
        return raw
    }

    fun bool(args: Map<*, *>, key: String): Boolean {
        val raw = args[key]
        if (raw !is Boolean) throw TailPhoneException("invalid_arguments", "参数 $key 必须是布尔值")
        return raw
    }

    fun id(args: Map<*, *>, key: String): String {
        val value = string(args, key)
        if (!ID_PATTERN.matches(value)) {
            throw TailPhoneException("invalid_arguments", "参数 $key 格式不合法（仅允许 1–64 位字母、数字与 _ . : -）")
        }
        return value
    }
}
