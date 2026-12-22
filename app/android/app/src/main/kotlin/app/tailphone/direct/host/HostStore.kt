package app.tailphone.direct.host

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper

/**
 * 普通进程内的最小权威请求日志（SQLite，应用私有目录，不参与备份）。
 *
 * attempts 表记录：requestId、操作名、参数摘要（SHA-256）、脱敏摘要、状态、脱敏结果、时间。
 * TelephonyCore 的 AttemptJournal 回调（markAttemptOnce）与未来的 Host 控制会话共用此表：
 *  - 新 requestId 先落 pending，再调用系统 API；
 *  - 相同 requestId + 相同参数返回 DUPLICATE，不重复执行；
 *  - 相同 requestId + 不同参数返回 CONFLICT，拒绝并保留旧摘要。
 * 这里不保存完整号码、短信正文、验证码或令牌明文。
 */
class HostStore private constructor(context: Context) :
    SQLiteOpenHelper(context.applicationContext, DB_NAME, null, DB_VERSION) {

    override fun onCreate(db: SQLiteDatabase) {
        db.execSQL(
            """
            CREATE TABLE attempts (
                request_id TEXT PRIMARY KEY NOT NULL,
                op TEXT NOT NULL,
                args_digest TEXT NOT NULL,
                summary TEXT NOT NULL,
                status TEXT NOT NULL,
                result_summary TEXT,
                created_at INTEGER NOT NULL,
                updated_at INTEGER NOT NULL
            )
            """.trimIndent(),
        )
        db.execSQL("CREATE INDEX idx_attempts_status ON attempts(status)")
    }

    override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
        // v1：暂无迁移。
    }

    @Synchronized
    fun begin(requestId: String, op: String, args: Map<String, Any?>): AttemptDecision {
        requireRequestId(requestId)
        val digest = AttemptPolicy.digest(op, args)
        val db = writableDatabase
        val existing = db.query(
            "attempts", arrayOf("args_digest"), "request_id=?", arrayOf(requestId), null, null, null,
        ).use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        val decision = AttemptPolicy.decide(existing, digest)
        if (decision == AttemptDecision.NEW) {
            val now = System.currentTimeMillis()
            val values = ContentValues().apply {
                put("request_id", requestId)
                put("op", op)
                put("args_digest", digest)
                put("summary", AttemptPolicy.summarize(op, args))
                put("status", AttemptPolicy.STATUS_PENDING)
                putNull("result_summary")
                put("created_at", now)
                put("updated_at", now)
            }
            db.insertWithOnConflict("attempts", null, values, SQLiteDatabase.CONFLICT_ABORT)
        }
        return decision
    }

    @Synchronized
    fun finish(requestId: String, status: String, result: Map<String, Any?>? = null): Boolean {
        requireRequestId(requestId)
        val values = ContentValues().apply {
            put("status", status)
            put("result_summary", AttemptPolicy.summarizeResult(result))
            put("updated_at", System.currentTimeMillis())
        }
        return writableDatabase.update("attempts", values, "request_id=?", arrayOf(requestId)) > 0
    }

    /**
     * 对应 IHostEvents.markAttempt(id)：在副作用发生前原子占位。
     * 返回 true 表示首次占位成功；false 表示重复（调用方必须拒绝执行）。
     */
    @Synchronized
    fun markAttemptOnce(requestId: String?): Boolean {
        if (requestId == null || !REQUEST_ID_PATTERN.matches(requestId)) {
            throw IllegalArgumentException("Invalid operation id")
        }
        val now = System.currentTimeMillis()
        val args = emptyMap<String, Any?>()
        val values = ContentValues().apply {
            put("request_id", requestId)
            put("op", "telephony_attempt")
            put("args_digest", AttemptPolicy.digest("telephony_attempt", args))
            put("summary", "telephony_attempt")
            put("status", AttemptPolicy.STATUS_PENDING)
            put("result_summary", null as String?)
            put("created_at", now)
            put("updated_at", now)
        }
        return writableDatabase.insertWithOnConflict("attempts", null, values, SQLiteDatabase.CONFLICT_IGNORE) != -1L
    }

    private fun requireRequestId(requestId: String) {
        require(REQUEST_ID_PATTERN.matches(requestId)) { "Invalid requestId" }
    }

    companion object {
        private const val DB_NAME = "tailphone_host.db"
        private const val DB_VERSION = 1
        private val REQUEST_ID_PATTERN = Regex("^[A-Za-z0-9-]{1,100}$")

        @Volatile
        private var instance: HostStore? = null

        @JvmStatic
        fun get(context: Context): HostStore {
            val existing = instance
            if (existing != null) return existing
            return synchronized(this) {
                instance ?: HostStore(context.applicationContext).also { instance = it }
            }
        }
    }
}
