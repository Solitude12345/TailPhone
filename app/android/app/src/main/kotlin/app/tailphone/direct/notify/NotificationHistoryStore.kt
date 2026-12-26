package app.tailphone.direct.notify

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * 主控通知历史（仅内部标识，不保存号码/正文/验证码）。
 *
 * 为什么需要它：
 *  - 旧实现每次进程启动都会 `NotificationManager.cancelAll()`，把用户还没点掉的
 *    新短信/未接来电提醒全部清掉；之后重新同步短信历史也不会再生成通知，
 *    于是通知栏永远只剩一条「主控运行中」。
 *  - 这里把主控的隐私提醒（新短信、未接来电）记在应用私有 SharedPreferences 中，
 *    进程重启 / 被系统清理后由 [restoreClientHistory] 重新放回通知栏。用户主动划掉、
 *    点击已自动取消的通知、切换角色时则由删除回调或 prune 移除对应记录。
 *  - 短信水位线（每个 host 已通知到的最大 `sms-<dbId>`）用于在离线/重启期间错过的
 *    新短信重新同步时补发通知；首次运行的基线只记录，不把旧收件箱一次性全部弹出来。
 *
 * 所有方法都是同步的，调用方可能来自 Flutter 通道线程或后台事件泵。
 */
object NotificationHistoryStore {
    private const val TAG = "TailPhoneNotifyHistory"
    private const val PREFS = "tailphone_notification_history"
    private const val KEY_ENTRIES = "entries_v1"
    private const val KEY_WATERMARK_PREFIX = "sms_watermark_"
    private const val MAX_ENTRIES = 60

    const val KIND_SMS = "sms"
    const val KIND_MISSED_CALL = "missed_call"

    data class Entry(
        val kind: String,
        val hostId: String,
        val eventId: String,
        val postedAt: Long,
    )

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    @Synchronized
    fun entries(context: Context): List<Entry> {
        val raw = prefs(context).getString(KEY_ENTRIES, null) ?: return emptyList()
        val array = runCatching { JSONArray(raw) }.getOrNull() ?: return emptyList()
        val out = ArrayList<Entry>(array.length())
        for (index in 0 until array.length()) {
            val item = array.optJSONObject(index) ?: continue
            val kind = item.optString("kind")
            val hostId = item.optString("hostId")
            val eventId = item.optString("eventId")
            val postedAt = item.optLong("postedAt", 0L)
            if (kind.isEmpty() || hostId.isEmpty() || eventId.isEmpty()) continue
            out.add(Entry(kind, hostId, eventId, postedAt.coerceAtLeast(0L)))
        }
        return out
    }

    private fun save(context: Context, items: List<Entry>) {
        val array = JSONArray()
        for (entry in items.takeLast(MAX_ENTRIES)) {
            array.put(
                JSONObject().apply {
                    put("kind", entry.kind)
                    put("hostId", entry.hostId)
                    put("eventId", entry.eventId)
                    put("postedAt", entry.postedAt)
                },
            )
        }
        prefs(context).edit().putString(KEY_ENTRIES, array.toString()).apply()
    }

    /** 记录一条仍在通知栏里的提醒。重复记录保留最早的时间。 */
    @Synchronized
    fun record(context: Context, kind: String, hostId: String, eventId: String, postedAt: Long) {
        val current = entries(context).toMutableList()
        val existing = current.firstOrNull { it.kind == kind && it.hostId == hostId && it.eventId == eventId }
        if (existing != null) return
        current.add(Entry(kind, hostId, eventId, postedAt.coerceAtLeast(0L)))
        save(context, current)
        Log.i(TAG, "record kind=$kind entries=${current.size}")
    }

    @Synchronized
    fun remove(context: Context, kind: String, hostId: String, eventId: String) {
        val current = entries(context)
        val next = current.filterNot { it.kind == kind && it.hostId == hostId && it.eventId == eventId }
        if (next.size != current.size) save(context, next)
        if (next.size != current.size) Log.i(TAG, "remove kind=$kind entries=${next.size}")
    }

    @Synchronized
    fun clear(context: Context) {
        prefs(context).edit().remove(KEY_ENTRIES).apply()
        Log.i(TAG, "clear history")
    }

    // ---------------------------------------------------------- 短信通知水位线

    @Synchronized
    fun smsWatermark(context: Context, hostId: String): Long =
        prefs(context).getLong(KEY_WATERMARK_PREFIX + hostId, -1L)

    @Synchronized
    fun setSmsWatermark(context: Context, hostId: String, value: Long) {
        prefs(context).edit().putLong(KEY_WATERMARK_PREFIX + hostId, value).apply()
    }

    /** `sms-<dbId>` → 数字 id；测试短信等非数字 id 返回 null。 */
    fun numericSmsId(smsId: String): Long? =
        if (smsId.startsWith("sms-")) smsId.substring(4).toLongOrNull() else null

    // ------------------------------------------------------- 与通知栏对账 / 恢复

    private fun activeKeys(context: Context): Set<String> {
        val nm = context.getSystemService(android.app.NotificationManager::class.java) ?: return emptySet()
        return try {
            nm.activeNotifications.mapTo(HashSet()) { "${it.tag}\u0000${it.id}" }
        } catch (_: Throwable) {
            emptySet()
        }
    }

    private fun keyFor(entry: Entry): String = when (entry.kind) {
        KIND_SMS -> "${CallNotificationIdentity.smsTag(entry.hostId, entry.eventId)}\u0000${
            CallNotificationIdentity.smsNotificationId(entry.hostId, entry.eventId)
        }"
        KIND_MISSED_CALL -> "${CallNotificationIdentity.missedTag(entry.hostId, entry.eventId)}\u0000${
            CallNotificationIdentity.missedNotificationId(entry.hostId, entry.eventId)
        }"
        else -> ""
    }

    /**
     * 回到前台时调用：清掉通知栏里已经不存在的历史记录。
     *
     * 点击短信通知会自动取消（autoCancel）；此时 store 里的记录还没有删除回调，
     * 打开 App 后这里就能把已经不在通知栏的条目剔除，避免下次进程重启又“复活”。
     * 进程刚启动时不要调用此方法（恢复之前 activeNotifications 里还没有这些通知）。
     */
    @Synchronized
    fun pruneMissing(context: Context) {
        val current = entries(context)
        if (current.isEmpty()) return
        // 通知权限被关闭时，通知栏里本来就没有我们的提醒；此时不能据此把历史记录删光，
        // 否则用户重新授予权限后就再也恢复不出旧提醒。等权限恢复、通知真正恢复后再对账。
        val nm = context.getSystemService(android.app.NotificationManager::class.java) ?: return
        val postGranted = Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        if (!postGranted) return
        val enabled = try {
            nm.areNotificationsEnabled()
        } catch (_: Throwable) {
            false
        }
        if (!enabled) return
        val active = activeKeys(context)
        val kept = current.filter { keyFor(it) in active }
        if (kept.size != current.size) save(context, kept)
        if (kept.size != current.size) Log.i(TAG, "prune kept=${kept.size} removed=${current.size - kept.size}")
    }

    /**
     * 进程启动且角色仍为主控时：把上次仍留在通知栏的隐私提醒恢复回去。
     * 每一条都独立 try/catch，一条恢复失败不影响其余通知。
     */
    @Synchronized
    fun restoreClientHistory(context: Context) {
        val app = context.applicationContext
        val current = entries(app)
        Log.i(TAG, "restore begin entries=${current.size}")
        if (current.isEmpty()) return
        for (entry in current) {
            try {
                when (entry.kind) {
                    KIND_SMS -> IncomingSmsNotificationManager.restoreSms(
                        app,
                        entry.hostId,
                        entry.eventId,
                        entry.postedAt,
                    )
                    KIND_MISSED_CALL -> CallNotificationManager.restoreMissedCall(
                        app,
                        entry.hostId,
                        entry.eventId,
                        entry.postedAt,
                    )
                }
                Log.i(TAG, "restore ok kind=${entry.kind}")
            } catch (error: Throwable) {
                // 只记录类名，避免把内部标识写进日志正文。
                Log.w(TAG, "restore ${entry.kind} failed: ${error.javaClass.simpleName}")
            }
        }
    }
}
