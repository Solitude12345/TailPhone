package app.tailphone.direct.notify

import android.os.SystemClock
import java.security.SecureRandom
import java.util.Base64

/**
 * 一次性 answer grant 存储（进程内，短 TTL，绑定 hostId/callId/sessionId）。
 *
 * 这是「通知内接听免验证」防绕过机制的核心：只有
 * [CallNotificationManager.handleAction] 在**校验通过的 ANSWER** 之后才会签发，
 * [app.tailphone.direct.MainActivity] 也只认带有效 grant 的 Intent；外部应用伪造
 * `ACTION_OPEN_CALL + callAction=answer` 因为没有 grant 而一律按普通入口处理。
 *
 * 抽成独立类是为了让这段安全关键逻辑能跑 JVM 单测：时钟与 token 生成器都可注入，
 * 测试不依赖 Android 的 SystemClock/SecureRandom。
 *
 * 语义：
 *  - `consume` 无论匹配与否都让 token 一次性失效（不允许爆破/重放）；
 *  - 过期的 grant 在每次操作时惰性清理；
 *  - 超过上限时淘汰最旧的 grant，避免 map 无界增长。
 */
class AnswerGrantStore(
    private val ttlMillis: Long = DEFAULT_TTL_MILLIS,
    private val maxGrants: Int = DEFAULT_MAX_GRANTS,
    private val clock: () -> Long = { SystemClock.elapsedRealtime() },
    private val tokenFactory: () -> String = ::randomToken,
) {
    private data class Grant(
        val hostId: String,
        val callId: String,
        val sessionId: String?,
        val expiresAt: Long,
    )

    private val grants = LinkedHashMap<String, Grant>()

    /** 签发一枚新 grant，返回不可猜测的 token。 */
    @Synchronized
    fun issue(hostId: String, callId: String, sessionId: String?): String {
        val now = clock()
        purgeExpiredLocked(now)
        val token = tokenFactory()
        while (grants.size >= maxGrants) {
            val oldest = grants.keys.firstOrNull() ?: break
            grants.remove(oldest)
        }
        grants[token] = Grant(hostId, callId, sessionId, now + ttlMillis)
        return token
    }

    /** 校验并消费 grant；token 一次性失效，任何不匹配都返回 false。 */
    @Synchronized
    fun consume(token: String?, hostId: String, callId: String, sessionId: String?): Boolean {
        if (token.isNullOrBlank()) return false
        purgeExpiredLocked(clock())
        val grant = grants.remove(token) ?: return false
        return grant.hostId == hostId && grant.callId == callId && grant.sessionId == sessionId
    }

    /** 作废某一通电话的所有 grant（来电被 stop、被新会话覆盖、拒接、通话结束时调用）。 */
    @Synchronized
    fun revoke(hostId: String, callId: String) {
        if (grants.isEmpty()) return
        val iterator = grants.entries.iterator()
        while (iterator.hasNext()) {
            val grant = iterator.next().value
            if (grant.hostId == hostId && grant.callId == callId) iterator.remove()
        }
    }

    @Synchronized
    fun clear() {
        grants.clear()
    }

    private fun purgeExpiredLocked(now: Long) {
        if (grants.isEmpty()) return
        val iterator = grants.entries.iterator()
        while (iterator.hasNext()) {
            if (iterator.next().value.expiresAt <= now) iterator.remove()
        }
    }

    companion object {
        const val DEFAULT_TTL_MILLIS: Long = 10_000L
        const val DEFAULT_MAX_GRANTS: Int = 32

        /** 18 字节随机 → 24 字符 base64url（不可猜测，不含业务信息）。 */
        private fun randomToken(): String {
            val bytes = ByteArray(18)
            SecureRandom().nextBytes(bytes)
            return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        }
    }
}
