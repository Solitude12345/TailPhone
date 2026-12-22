package app.tailphone.direct.host

import org.json.JSONArray
import org.json.JSONObject

/**
 * 电话层通话记录行 → Direct v3 协议 `CallLogData` 的纯转换器。
 *
 * 为什么单独成文件（而不是像 `smsHistoryToProtocol` 那样留在 [HostControlPlane]）：
 *  - 转换规则是本层最容易出错、也最需要回归保护的一段（类型映射 / 游标 / 逐条丢弃脏行），
 *    放在独立 object 里才能被 JVM 单测直接调用——[HostControlPlane] 会引用 gomobile AAR 与
 *    Android 服务，在纯 JVM 单测里加载不了；
 *  - 本文件只依赖 `org.json`，不碰任何 Android API，所以规则可以被确定性验证。
 *
 * 严格性来源（Go 侧 `mobile/tailbridge/protocol.go` 的 `CallLogData.validate`）：
 *  - `callId` 必须匹配 `tokenText`（字母/数字/._-）且 ≤ 64；
 *  - `profileId` 必须匹配 `^[a-z0-9][a-z0-9_-]{0,15}$`（`IsValidProfileID`）；
 *  - `number` 必须匹配 `smsPeerRe`（`^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$`）；
 *  - `direction` ∈ incoming|outgoing|missed|rejected|unknown；
 *  - `startedAt` ≥ 0；`durationSec` ∈ 0..86400；每页 ≤ 200 条。
 *
 * **一条脏行都不能透传**：Go 的 `ValidateInbound` 是整页校验，任何一行不合法都会让整页
 * 响应被拒（主控只能看到 `query response failed validation`）。所以这里与
 * `smsRowToRecord` 采取同一策略——不满足约束的行直接跳过。
 */
internal object CallLogProtocolMapper {

    /** 协议侧一页最多 200 条（Go `CallLogData.validate` 的硬上限）。 */
    private const val MAX_ENTRIES = 200

    /** 单条通话时长上限（秒），与协议 `durationSec` 约束一致。 */
    private const val MAX_DURATION_SEC = 86_400

    /** `callId` 前缀：`tokenText` 允许字母数字，十进制 `_id` 直接拼接即可。 */
    private const val CALL_ID_PREFIX = "cl"

    /**
     * 与 Go `tokenText` 等价的字符集校验（Go 侧另有 ≤ 64 的长度上限）。
     * 前缀是 `cl`，因此实际只会因畸形 `_id` 失败，但这里仍然完整实现，避免以后改前缀时漏检。
     */
    private val TOKEN_RE = Regex("^[A-Za-z0-9._-]+$")

    /** 与 Go `profileIDRe` 一致：小写字母/数字开头，后续小写字母/数字/_/-，总长 ≤ 16。 */
    private val PROFILE_ID_RE = Regex("^[a-z0-9][a-z0-9_-]{0,15}$")

    /** 与 Go `smsPeerRe` 一致；控制面已用同一形状校验短信对端号码。 */
    private val PEER_RE = Regex("^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$")

    /**
     * 把电话层 `call_log` 结果转成协议 `CallLogData`。
     *
     * @param raw 电话层返回体：`{"calls":[...],"nextId":<long>}`。
     *            每行字段：`id/number/date/duration/type/subscriptionId`。
     * @param defaultProfileId 行里拿不到 `subscriptionId` 时使用的兜底 profile（通常 `sim1`）；
     *                         由控制面从 `profiles` 结果维护。
     * @return `{"entries":[...],"hasMore":<bool>,"nextCursor":"<十进制 id>"}`。
     *         没有任何合法行时不写 `nextCursor`（协议字段 omitempty）。
     */
    fun toProtocol(raw: JSONObject, defaultProfileId: String): JSONObject {
        val rows = raw.optJSONArray("calls") ?: JSONArray()
        // 电话层按 limit+1 查询：取满 limit 时把 nextId 置为本页最后一条 `_id`，
        // 没取满则为 0。因此 nextId > 0 就是「还有下一页」的权威判据——
        // 本层不知道控制面请求的 limit 是多少，不能用固定条数去推断。
        val hasMore = raw.optLong("nextId", 0L) > 0L
        // 防御：协议每页最多 200 条，超过的部分直接截断（控制面固定请求 100 条）。
        val pageSize = minOf(rows.length(), MAX_ENTRIES)
        val entries = JSONArray()
        var lastId = 0L
        for (index in 0 until pageSize) {
            val row = rows.optJSONObject(index) ?: continue
            val entry = rowToEntry(row, defaultProfileId) ?: continue
            lastId = row.optLong("id", 0L)
            entries.put(entry)
        }
        // 电话层的 nextId 是本页最后一条（可能是脏行）的 id；这里优先用最后一条**合法**行，
        // 避免脏行把游标推到一个从未被主控看到的 id 上。
        val nextCursor = if (lastId > 0L) lastId else raw.optLong("nextId", 0L)
        return JSONObject().apply {
            put("entries", entries)
            put("hasMore", hasMore)
            // nextCursor 指向本页最后一条合法行的 `_id`：下一页用 `_id < cursor` 续读。
            if (nextCursor > 0L) put("nextCursor", nextCursor.toString())
        }
    }

    /**
     * 单行 → 协议 `CallLogRecord`；任何字段不满足协议约束时返回 null。
     *
     * 注意 `callId`/`profileId`/`number`/`startedAt`/`durationSec` 全部**重新构造**而不是透传
     * 电话层字段：电话层字段名与协议字段名不同，且电话层的 `type` 是 Android 内部编码。
     */
    private fun rowToEntry(row: JSONObject, defaultProfileId: String): JSONObject? {
        val id = row.optLong("id", 0L)
        if (id <= 0L) return null
        val callId = "$CALL_ID_PREFIX$id"
        if (callId.length > 64 || !TOKEN_RE.matches(callId)) return null
        val profileId = profileIdFor(row.optInt("subscriptionId", -1), defaultProfileId)
        // profileId 由真实 subId 拼出，理论上总是合法；仍显式校验，避免畸形 subId 让整页被拒。
        if (!PROFILE_ID_RE.matches(profileId)) return null
        val number = normalizePhoneNumber(row.optString("number"))
        if (number.isNotEmpty() && !PEER_RE.matches(number)) return null
        val startedAt = row.optLong("date", 0L).coerceAtLeast(0L)
        val durationSec = (row.optLong("duration", 0L) / 1000L)
            .coerceIn(0L, MAX_DURATION_SEC.toLong())
            .toInt()
        return JSONObject().apply {
            put("callId", callId)
            put("profileId", profileId)
            // 号码为空时**不写**该字段：协议是 omitempty，空串也合法但会多一个无意义字段。
            if (number.isNotEmpty()) put("number", number)
            put("direction", directionFor(row.optInt("type", 0)))
            put("startedAt", startedAt)
            put("durationSec", durationSec)
        }
    }

    /**
     * Android `CallLog.Calls.TYPE_*` → 协议 direction。
     * 契约冻结的映射：1→incoming、2→outgoing、3→missed、5→rejected、6→rejected，其余 unknown。
     * （4 = VOICEMAIL、7 = BLOCKED 等一律 unknown，不猜测语义。）
     */
    private fun directionFor(type: Int): String = when (type) {
        1 -> "incoming"
        2 -> "outgoing"
        3 -> "missed"
        5, 6 -> "rejected"
        else -> "unknown"
    }

    /**
     * `sim<subscriptionId>`；subId 缺失（-1/0）或超出合法长度时退回控制面的默认 profile。
     *
     * 协议 `profileIDRe` 是 `^[a-z0-9][a-z0-9_-]{0,15}$`（总长 ≤ 16），所以 subId 最多 13 位数字；
     * 真机上 subId 远小于此，这里只是防御畸形数据让整页校验失败。
     */
    private fun profileIdFor(subscriptionId: Int, defaultProfileId: String): String {
        if (subscriptionId > 0) {
            val candidate = "sim$subscriptionId"
            if (PROFILE_ID_RE.matches(candidate)) return candidate
        }
        return defaultProfileId
    }

    /**
     * 与 [HostControlPlane] 的 `normalizePhoneNumber` 同规则：去空白、只保留数字、可选前缀 `+`，
     * 3–20 位数字才认，否则返回空串（调用方不带该字段）。
     * 这里复制一份而不是复用控制面的私有方法，是为了让本转换器不依赖 Android 类、可被单测加载。
     */
    private fun normalizePhoneNumber(raw: String): String {
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return ""
        val plus = trimmed.startsWith("+")
        val digits = trimmed.filter { it.isDigit() }
        if (digits.length < 3 || digits.length > 20) return ""
        return (if (plus) "+" else "") + digits
    }
}
