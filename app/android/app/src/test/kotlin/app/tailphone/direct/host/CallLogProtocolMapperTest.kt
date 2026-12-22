package app.tailphone.direct.host

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [CallLogProtocolMapper] 的 JVM 单测（无 Android 依赖，`gradlew :app:testDebugUnitTest` 可直接跑）。
 *
 * 覆盖契约 §2.4 里最容易出错、代价最大的两件事：
 *  1. Android `CallLog.Calls.TYPE_*` → 协议 direction 的映射必须逐值正确；
 *  2. 任何不满足 Go 侧 `CallLogData.validate` 的行都必须被**丢弃**而不是透传
 *     （Go 是整页校验，一行脏数据会让主控拿不到整页通话记录）。
 */
class CallLogProtocolMapperTest {

    private val defaultProfile = "sim1"

    /** 构造一行电话层 `call_log` 结果；字段名与 TelephonyCore/PublicApiTelephonyBackend 一致。 */
    private fun row(
        id: Long = 1L,
        number: String = "+8613800138000",
        date: Long = 1_700_000_000_000L,
        duration: Long = 12_000L,
        type: Int = 1,
        subscriptionId: Int = 1,
    ): JSONObject = JSONObject()
        .put("id", id)
        .put("number", number)
        .put("date", date)
        .put("duration", duration)
        .put("type", type)
        .put("subscriptionId", subscriptionId)

    private fun page(vararg rows: JSONObject, nextId: Long = 0L): JSONObject = JSONObject()
        .put("calls", JSONArray().apply { rows.forEach { put(it) } })
        .put("nextId", nextId)

    /** `JSONObject.remove` 返回被移除的值，这里包一层以便在 `page(...)` 里直接链式使用。 */
    private fun without(row: JSONObject, key: String): JSONObject {
        row.remove(key)
        return row
    }

    private fun map(raw: JSONObject, defaultProfileId: String = defaultProfile): JSONObject =
        CallLogProtocolMapper.toProtocol(raw, defaultProfileId)

    private fun entries(mapped: JSONObject): JSONArray = mapped.getJSONArray("entries")

    // ------------------------------------------------------------ 类型映射

    @Test
    fun `android call types map to protocol directions`() {
        val raw = page(
            row(id = 1L, type = 1),
            row(id = 2L, type = 2),
            row(id = 3L, type = 3),
            row(id = 4L, type = 5),
            row(id = 5L, type = 6),
            // 4 = VOICEMAIL、7 = BLOCKED、0/8/负数都是未知语义 → unknown
            row(id = 6L, type = 4),
            row(id = 7L, type = 7),
            row(id = 8L, type = 0),
            row(id = 9L, type = 8),
            row(id = 10L, type = -1),
        )

        val out = entries(map(raw))

        assertEquals(10, out.length())
        val expected = listOf(
            "incoming", "outgoing", "missed", "rejected", "rejected",
            "unknown", "unknown", "unknown", "unknown", "unknown",
        )
        for ((index, direction) in expected.withIndex()) {
            assertEquals("row $index", direction, out.getJSONObject(index).getString("direction"))
        }
    }

    @Test
    fun `call id and profile id follow the frozen encoding`() {
        val out = entries(map(page(row(id = 42L, subscriptionId = 3), row(id = 43L, subscriptionId = -1))))

        assertEquals("cl42", out.getJSONObject(0).getString("callId"))
        assertEquals("sim3", out.getJSONObject(0).getString("profileId"))
        assertEquals("cl43", out.getJSONObject(1).getString("callId"))
        // subId 缺失（-1/0）时退回控制面维护的默认 profile。
        assertEquals(defaultProfile, out.getJSONObject(1).getString("profileId"))
    }

    // ------------------------------------------------------------ 非法行跳过

    @Test
    fun `rows violating the protocol are dropped`() {
        val raw = page(
            // 合法基线
            row(id = 100L),
            // id <= 0：无法构造稳定的 callId
            row(id = 0L),
            row(id = -5L),
            // 号码过短（清洗后只剩 2 位数字）→ 清洗为空，行本身仍合法（不带 number 字段）
            row(id = 101L, number = "12"),
            // 号码带字母：normalizePhoneNumber 只保留数字，清洗后为空 → 仍然合法（不带 number 字段）
            row(id = 102L, number = "abc"),
            // 号码数字位过长（>20）→ 清洗为空 → 仍然合法
            row(id = 103L, number = "123456789012345678901"),
            // date 缺失
            without(row(id = 105L), "date"),
            // duration 缺失
            without(row(id = 106L), "duration"),
            // number 缺失
            without(row(id = 107L), "number"),
        )

        val out = entries(map(raw))

        assertEquals(7, out.length())
        val expectedCallIds = listOf("cl100", "cl101", "cl102", "cl103", "cl105", "cl106", "cl107")
        assertEquals(
            expectedCallIds,
            expectedCallIds.indices.map { out.getJSONObject(it).getString("callId") },
        )
        // 清洗后为空的号码一律不写 number 字段（协议 omitempty）。
        assertFalse(out.getJSONObject(1).has("number"))
        assertFalse(out.getJSONObject(2).has("number"))
        assertFalse(out.getJSONObject(3).has("number"))
        assertFalse(out.getJSONObject(6).has("number"))
        // date 缺失按 0 处理；duration 缺失按 0 秒处理。
        assertEquals(0L, out.getJSONObject(4).getLong("startedAt"))
        assertEquals(0, out.getJSONObject(5).getInt("durationSec"))
        // 被丢弃的脏行不会出现在响应里。
        assertFalse(out.toString().contains("\"cl0\""))
        assertFalse(out.toString().contains("cl-5"))
    }

    @Test
    fun `every emitted entry satisfies the go side constraints`() {
        val out = entries(
            map(
                page(
                    row(id = 1L, type = 1),
                    row(id = 2L, type = 2),
                    row(id = 3L, type = 3),
                    row(id = 4L, type = 5),
                    row(id = 5L, type = 6),
                    row(id = 6L, type = 4),
                ),
            ),
        )

        val directions = setOf("incoming", "outgoing", "missed", "rejected", "unknown")
        // tokenText：字母/数字/._- 且非空；协议上限 64。
        val tokenRe = Regex("^[A-Za-z0-9._-]{1,64}$")
        // profileIDRe：^[a-z0-9][a-z0-9_-]{0,15}$
        val profileRe = Regex("^[a-z0-9][a-z0-9_-]{0,15}$")
        // smsPeerRe：^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$
        val peerRe = Regex("^[A-Za-z0-9+][A-Za-z0-9 ._+-]{1,31}$")

        for (index in 0 until out.length()) {
            val entry = out.getJSONObject(index)
            assertTrue("callId $index", tokenRe.matches(entry.getString("callId")))
            assertTrue("profileId $index", profileRe.matches(entry.getString("profileId")))
            assertTrue("direction $index", entry.getString("direction") in directions)
            assertTrue("startedAt $index", entry.getLong("startedAt") >= 0L)
            val duration = entry.getInt("durationSec")
            assertTrue("durationSec $index", duration in 0..86_400)
            if (entry.has("number")) {
                assertTrue("number $index", peerRe.matches(entry.getString("number")))
            }
        }
    }

    // ------------------------------------------------------------ 分页

    @Test
    fun `nextCursor points at the last valid row of the page`() {
        // 没取满 limit：电话层 nextId = 0（没有下一页）。
        val mapped = map(page(row(id = 900L), row(id = 800L), row(id = 700L)))

        assertEquals("700", mapped.getString("nextCursor"))
        assertFalse(mapped.getBoolean("hasMore"))
    }

    @Test
    fun `nextCursor skips a trailing invalid row`() {
        // 最后一条是脏行：游标必须退到前一条合法行，否则下一页会永久跳过 700 之后的数据。
        val mapped = map(page(row(id = 900L), row(id = 800L), row(id = 0L), nextId = 0L))

        assertEquals("800", mapped.getString("nextCursor"))
        assertEquals(2, entries(mapped).length())
    }

    @Test
    fun `hasMore follows the phone layer nextId probe`() {
        // 电话层按 limit+1 查询：取满 limit 时 nextId = 本页最后一条 id；控制面请求 limit=100，
        // 因此 101 行 + nextId>0 表示还有下一页。
        val rows = (1..101).map { row(id = (200 - it).toLong()) }.toTypedArray()
        val mapped = map(page(*rows, nextId = 100L))

        assertTrue(mapped.getBoolean("hasMore"))
        // 每页上限 200；本页实际回 101 条（电话层已按 limit+1 取数）。
        assertEquals(101, entries(mapped).length())
        // 游标取本页最后一条合法行（id=99），而不是电话层的探测行 id。
        assertEquals("99", mapped.getString("nextCursor"))
    }

    @Test
    fun `more than two hundred rows are truncated to the protocol cap`() {
        val rows = (1..205).map { row(id = (300 - it).toLong()) }.toTypedArray()
        val mapped = map(page(*rows, nextId = 96L))

        assertEquals(200, entries(mapped).length())
        assertTrue(mapped.getBoolean("hasMore"))
    }

    @Test
    fun `empty result has no cursor and no entries`() {
        val mapped = map(page())

        assertEquals(0, entries(mapped).length())
        assertFalse(mapped.getBoolean("hasMore"))
        assertFalse(mapped.has("nextCursor"))
    }

    // ------------------------------------------------------------ 时长与时间

    @Test
    fun `duration seconds are truncated and clamped`() {
        val out = entries(
            map(
                page(
                    row(id = 1L, duration = 0L),
                    row(id = 2L, duration = 999L),
                    row(id = 3L, duration = 12_999L),
                    row(id = 4L, duration = 86_400_999L),
                    row(id = 5L, duration = -5_000L),
                ),
            ),
        )

        assertEquals(0, out.getJSONObject(0).getInt("durationSec"))
        assertEquals(0, out.getJSONObject(1).getInt("durationSec"))
        assertEquals(12, out.getJSONObject(2).getInt("durationSec"))
        assertEquals(86_400, out.getJSONObject(3).getInt("durationSec"))
        // 负数夹到 0，绝不能把负 duration 透传给协议（durationSec must be 0..86400）。
        assertEquals(0, out.getJSONObject(4).getInt("durationSec"))
    }

    @Test
    fun `negative timestamps are clamped to zero`() {
        val out = entries(map(page(row(id = 1L, date = -1L))))

        assertEquals(0L, out.getJSONObject(0).getLong("startedAt"))
    }

    @Test
    fun `numbers are normalized to digits with an optional plus`() {
        val out = entries(
            map(
                page(
                    row(id = 1L, number = " +86 138-0013-8000 "),
                    row(id = 2L, number = "13800138000"),
                ),
            ),
        )

        assertEquals("+8613800138000", out.getJSONObject(0).getString("number"))
        assertEquals("13800138000", out.getJSONObject(1).getString("number"))
    }

    @Test
    fun `missing calls array yields an empty page instead of throwing`() {
        val mapped = map(JSONObject())

        assertEquals(0, entries(mapped).length())
        assertFalse(mapped.getBoolean("hasMore"))
        assertFalse(mapped.has("nextCursor"))
    }

    @Test
    fun `rows without a subscription fall back to the default profile`() {
        val out = entries(map(page(row(id = 1L, subscriptionId = -1), row(id = 2L, subscriptionId = 0))))

        assertEquals(2, out.length())
        assertEquals(defaultProfile, out.getJSONObject(0).getString("profileId"))
        assertEquals(defaultProfile, out.getJSONObject(1).getString("profileId"))
    }

    @Test
    fun `an invalid default profile drops rows instead of emitting a bad profileId`() {
        // 控制面还没拿到 profiles 时 defaultProfileId 可能是空串；此时不能把空 profileId
        // 透传给 Go（profileIDRe 会拒掉整页），只能丢弃这些行。
        val out = entries(map(page(row(id = 1L, subscriptionId = -1)), defaultProfileId = ""))

        assertEquals(0, out.length())
    }
}
