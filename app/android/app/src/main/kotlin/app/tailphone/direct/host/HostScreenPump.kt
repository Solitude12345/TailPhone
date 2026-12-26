package app.tailphone.direct.host

import android.app.KeyguardManager
import android.content.Context
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import app.tailphone.direct.service.HostService
import app.tailphone.gomobile.Gomobile
import org.json.JSONObject

/**
 * 被控端屏幕泵：把 Go 主机 :8444 远程控制会话的输入拉下来、把 JPEG 帧推上去。
 *
 * 实现要点：
 *  - 独立 daemon 线程，轮询周期 ~15ms（**不能**复用 300ms 的 drain 线程，那样触摸会明显卡顿）；
 *  - 帧率由 [FRAME_INTERVAL_MS] 限制（约 5fps）；输入每条单独注入，单条失败只记日志，不影响会话；
 *  - 会话状态（active/locked）由 Go 侧 `hostScreenPoll` 给出；锁屏时本地每 [LOCK_RECHECK_MS]
 *    用 KeyguardManager/PowerManager 复查，设备恢复后主动 `hostScreenSetLocked(false)`；
 *  - 连续截帧失败达到 [MAX_FRAME_FAILURES] 次，或 poll/注入出现硬错误 → `hostScreenStop("handler_unavailable")`
 *    并停止线程，绝不无限刷错误日志；
 *  - [start]/[stop] 幂等；[stop] 会 `hostScreenStop(handle, "host_stopped")`。
 */
class HostScreenPump(
    private val context: Context,
    private val listenerHandle: () -> String?,
    private val telephony: () -> TelephonyBridgeController?,
) {
    @Volatile
    private var running = false
    private var generation = 0L
    private var thread: Thread? = null

    private var handlerReady = false
    private var lastBeginAt = 0L
    private var lastFrameAt = 0L
    private var lastLockCheckAt = 0L
    private var lastLockedReported: Boolean? = null
    /** 上一次 remote_begin 失败的错误码/异常类型；用于抑制每秒重试的重复日志。 */
    private var lastBeginErrorCode: String? = null
    /** 连续「不会自己好」的 remote_begin 失败次数；达到上限就结束会话给主控明确原因。 */
    private var consecutiveBeginFailures = 0
    /** H.264 视频通道是否已附着（附着后不再拉 JPEG 帧）。 */
    private var videoAttached = false
    private var lastVideoCheckAt = 0L
    private var consecutiveFrameFailures = 0
    private var lastWarningAt = 0L
    private var clientName: String? = null

    @Synchronized
    fun start() {
        if (running) return
        if (listenerHandle() == null) return
        running = true
        handlerReady = false
        lastBeginAt = 0L
        lastFrameAt = 0L
        lastLockCheckAt = 0L
        lastLockedReported = null
        lastBeginErrorCode = null
        consecutiveBeginFailures = 0
        consecutiveFrameFailures = 0
        val current = ++generation
        thread = Thread({ loop(current) }, "tailphone-host-screen").also {
            it.isDaemon = true
            it.start()
        }
    }

    @Synchronized
    fun stop() {
        if (!running && thread == null) {
            // 即使从未 start 过也要保证 Go 侧不残留会话标记。
            shutdown("host_stopped")
            return
        }
        running = false
        generation++
        thread?.interrupt()
        thread = null
        shutdown("host_stopped")
    }

    private fun loop(current: Long) {
        val initialHandle = listenerHandle() ?: return
        runCatching { Gomobile.hostScreenSetReady(initialHandle, true) }
        // stop()/stopFromLoop() 负责收尾；循环退出后不再重复通知 Go。
        while (running && generation == current) {
            val handle = listenerHandle()
            if (handle == null) break
            val raw = try {
                Gomobile.hostScreenPoll(handle, POLL_LIMIT)
            } catch (error: Throwable) {
                warn("hostScreenPoll failed: ${error.javaClass.simpleName}: ${error.message}")
                stopFromLoop("handler_unavailable")
                return
            }
            val poll = runCatching { JSONObject(raw) }.getOrNull()
            if (poll == null) {
                stopFromLoop("handler_unavailable")
                return
            }
            val now = SystemClock.elapsedRealtime()
            val active = poll.optBoolean("active", false)
            val locked = poll.optBoolean("locked", false)
            clientName = poll.optString("clientName").takeIf { it.isNotBlank() }
                ?: poll.optString("clientId").takeIf { it.isNotBlank() }
                ?: clientName

            if (!handleInputs(poll)) return

            // 主控请求关键帧（H.264 模式下用于卡帧恢复）。
            if (poll.optBoolean("keyframe", false)) requestKeyFrame()

            // 旋转看门狗：VirtualDisplay 尺寸建立时固定，旋转后必须重建编码器。
            if (videoAttached && active && now - lastVideoCheckAt >= VIDEO_CHECK_INTERVAL_MS) {
                lastVideoCheckAt = now
                if (!checkVideoRotation(handle)) return
            }

            // 视频通道中途失效（被控端 loopback 断开/包超限）：立刻退回 JPEG 拉帧，
            // 否则主控端会一直对着黑屏。Go 侧同时会给主控端发 codec=jpeg 让它回退。
            if (videoAttached && poll.optBoolean("videoFailed", false)) {
                warn("video channel failed; falling back to JPEG frames")
                detachVideo(handle)
            }

            // 会话开始/结束：begin 只在 active 时尝试，失败按 1s 退避重试（例如通话中）。
            if (active) {
                if (!handlerReady && now - lastBeginAt >= BEGIN_RETRY_MS) {
                    lastBeginAt = now
                    handlerReady = beginSession(handle)
                }
            } else if (handlerReady) {
                endSession()
            }

            // 锁屏状态上报：Go 侧 locked 会回显我们上次设置的值，本地复查负责“恢复”。
            if (lastLockedReported != locked) {
                lastLockedReported = locked
                setLocked(handle, locked)
            }
            if (now - lastLockCheckAt >= LOCK_RECHECK_MS) {
                lastLockCheckAt = now
                val localLocked = isLocalLocked()
                if (localLocked && lastLockedReported != true) {
                    lastLockedReported = true
                    setLocked(handle, true)
                } else if (!localLocked && lastLockedReported == true) {
                    lastLockedReported = false
                    setLocked(handle, false)
                }
            }

            // 截帧：active 且未锁屏，且距上次 >= 200ms。
            // H.264 模式下画面由被控端编码器直接经 loopback 视频通道送出，不再拉 JPEG。
            if (!videoAttached && active && handlerReady && !locked && now - lastFrameAt >= FRAME_INTERVAL_MS) {
                lastFrameAt = now
                if (!publishFrame(handle)) return
            }

            try {
                Thread.sleep(POLL_INTERVAL_MS)
            } catch (_: InterruptedException) {
                return
            }
        }
    }

    /** 处理一条 poll 里的上行输入；返回 false 表示要停止泵。 */
    private fun handleInputs(poll: JSONObject): Boolean {
        val inputs = poll.optJSONArray("inputs") ?: return true
        for (index in 0 until inputs.length()) {
            val item = inputs.optJSONObject(index) ?: continue
            when (item.optString("t")) {
                "stop" -> {
                    stopFromLoop("client_stop")
                    return false
                }
                "touch" -> sendInput(
                    mapOf(
                        "kind" to "touch",
                        "action" to item.optString("action"),
                        "x" to item.optDouble("x", 0.0),
                        "y" to item.optDouble("y", 0.0),
                        "id" to item.optInt("id", 0),
                    ),
                )
                "key" -> sendInput(mapOf("kind" to "key", "key" to item.optString("key")))
                "text" -> sendInput(mapOf("kind" to "text", "text" to item.optString("text")))
                else -> warn("unknown remote input type")
            }
        }
        return true
    }

    private fun sendInput(args: Map<String, Any?>) {
        val tele = telephony() ?: return
        try {
            val result = tele.request("remote_input", args)
            val code = result.optString("error")
            if (code.isNotEmpty()) warn("remote_input rejected: $code")
        } catch (error: Throwable) {
            warn("remote_input failed: ${error.javaClass.simpleName}: ${error.message}")
        }
    }

    private fun beginSession(handle: String): Boolean {
        val tele = telephony() ?: return false
        return try {
            val result = tele.request(
                "remote_begin",
                mapOf("maxWidth" to DEFAULT_MAX_WIDTH, "quality" to DEFAULT_QUALITY),
            )
            // RemoteControlCore.begin 成功时返回 {ok:true, codec, videoPort, videoToken...}；
            // 失败时返回 {error, message}。旧逻辑误判了 "active" 字段，导致每个会话都
            // 被当成 deferred，编码器已启动但控制端永远收不到视频元数据。
            val begun = (result.optBoolean("ok", false) || result.optBoolean("active", false)) &&
                result.optString("error").isEmpty()
            if (begun) {
                consecutiveBeginFailures = 0
                attachVideo(handle, result)
                if (clientName.isNullOrBlank()) clientName = resolveClientName(handle)
                HostService.updateRemoteControl(active = true, clientName = clientName)
                true
            } else {
                val code = result.optString("error").ifEmpty { "remote_begin_failed" }
                // 通话中/锁屏：明确上报锁定，等下一轮重试。
                if (code == "device_locked" || code == "screen_off") {
                    consecutiveBeginFailures = 0
                    if (lastLockedReported != true) {
                        lastLockedReported = true
                        setLocked(handle, true)
                    }
                } else {
                    // 每秒重试一次；只在错误码变化时打日志，避免公开 API 模式等
                    // 长期失败场景刷屏。
                    if (lastBeginErrorCode != code) {
                        lastBeginErrorCode = code
                        warn("remote_begin deferred: $code")
                    }
                    if (isPermanentBeginFailure(code) && ++consecutiveBeginFailures >= MAX_BEGIN_FAILURES) {
                        // 特权桥/屏幕采集不可用这类「不会自己好」的失败：连续几次仍失败就
                        // 主动结束会话，让主控立刻收到可执行的 bye(handler_unavailable)，
                        // 而不是对着「等待首帧」干等到超时。用户完成激活后可重新进入。
                        warn("remote_begin giving up after $consecutiveBeginFailures failures: $code")
                        stopFromLoop("handler_unavailable")
                        return false
                    }
                }
                false
            }
        } catch (error: Throwable) {
            val signature = error.javaClass.simpleName
            if (lastBeginErrorCode != signature) {
                lastBeginErrorCode = signature
                warn("remote_begin failed: $signature: ${error.message}")
            }
            // 公开 API 模式会在能力校验阶段直接抛错，同样属于不会自己好的失败。
            if (++consecutiveBeginFailures >= MAX_BEGIN_FAILURES) {
                warn("remote_begin giving up after $consecutiveBeginFailures failures: $signature")
                stopFromLoop("handler_unavailable")
                return false
            }
            false
        }
    }

    /** 这些错误码不会因为等待而恢复：需要用户先完成 ADB/root 激活或切换特权模式。 */
    private fun isPermanentBeginFailure(code: String): Boolean =
        code == "handler_unavailable" || code == "shell_unavailable"

    /**
     * 被控端报告 H.264 可用时，把 Go 的视频通道接到特权进程的 loopback 视频服务端。
     * 失败不致命：退回 JPEG 拉帧路径（videoAttached 保持 false）。
     */
    private fun attachVideo(handle: String, begin: JSONObject) {
        val port = begin.optInt("videoPort", 0)
        val codec = begin.optString("codec")
        val token = begin.optString("videoToken")
        if (codec != "h264" || port <= 0 || token.isBlank()) {
            videoAttached = false
            return
        }
        // gobind 对「只返回 error」的函数生成 void + throws，所以用 isSuccess 判定。
        // attach 内部会同步 dial + 校验 token + 读握手，失败即回退 JPEG。
        val ok = runCatching { Gomobile.hostScreenAttachVideo(handle, port.toLong(), token) }
            .onFailure { warn("hostScreenAttachVideo failed: ${it.javaClass.simpleName}: ${it.message}") }
            .isSuccess
        videoAttached = ok
        if (ok) {
            info(
                "h264 video attached port=$port ${begin.optInt("videoWidth")}x${begin.optInt("videoHeight")}" +
                    " device=${begin.optInt("deviceWidth")}x${begin.optInt("deviceHeight")}",
            )
        } else {
            warn("h264 video unavailable; falling back to JPEG frames")
        }
    }

    private fun detachVideo(handle: String) {
        if (!videoAttached) return
        videoAttached = false
        runCatching { Gomobile.hostScreenDetachVideo(handle) }
            .onFailure { warn("hostScreenDetachVideo failed: ${it.javaClass.simpleName}: ${it.message}") }
    }

    /** 请求编码器立刻产一个关键帧；未附着视频时是 no-op。 */
    private fun requestKeyFrame() {
        if (!videoAttached) return
        val tele = telephony() ?: return
        runCatching { tele.request("remote_keyframe", emptyMap<String, Any?>()) }
            .onFailure { warn("remote_keyframe failed: ${it.javaClass.simpleName}: ${it.message}") }
    }

    /**
     * 每秒对比一次「当前屏幕尺寸」与「编码器建立时的尺寸」。不一致说明设备旋转了，
     * 而 VirtualDisplay 的尺寸是建立时固定的，必须重建编码器并让 Go 重新附着。
     * 返回 false 表示要停止泵（会话已失效）。
     */
    private fun checkVideoRotation(handle: String): Boolean {
        val tele = telephony() ?: return true
        val status = try {
            tele.request("remote_video_status", emptyMap<String, Any?>())
        } catch (error: Throwable) {
            warn("remote_video_status failed: ${error.javaClass.simpleName}: ${error.message}")
            return true
        }
        val currentW = status.optInt("currentWidth", 0)
        val currentH = status.optInt("currentHeight", 0)
        val encoderW = status.optInt("deviceWidth", 0)
        val encoderH = status.optInt("deviceHeight", 0)
        if (currentW <= 0 || currentH <= 0) return true
        if (currentW == encoderW && currentH == encoderH) return true
        info("screen rotated $encoderW x $encoderH -> $currentW x $currentH; restarting h264 encoder")
        detachVideo(handle)
        val restarted = try {
            tele.request("remote_video_restart", emptyMap<String, Any?>())
        } catch (error: Throwable) {
            warn("remote_video_restart failed: ${error.javaClass.simpleName}: ${error.message}")
            return true
        }
        if (restarted.optString("codec") != "h264") {
            warn("h264 unavailable after rotation; continuing without video")
            return true
        }
        attachVideo(handle, restarted)
        return true
    }

    private fun endSession() {
        handlerReady = false
        listenerHandle()?.let { detachVideo(it) }
        videoAttached = false
        runCatching { telephony()?.request("remote_end", emptyMap()) }
        HostService.updateRemoteControl(active = false, clientName = null)
    }

    /** poll 不回主控名称，从 hostScreenStatus 的 clientId 兜底取一次（仅在会话开始时调用）。 */
    private fun resolveClientName(handle: String): String? = runCatching {
        val raw = Gomobile.hostScreenStatus(handle)
        if (raw.isBlank()) null else JSONObject(raw).optString("clientId").takeIf { it.isNotBlank() }
    }.getOrNull()

    /** 抓一帧并推给 Go；返回 false 表示要停止泵。 */
    private fun publishFrame(handle: String): Boolean {
        val tele = telephony() ?: return true
        val frame = try {
            tele.request(
                "remote_frame",
                mapOf("maxWidth" to DEFAULT_MAX_WIDTH, "quality" to DEFAULT_QUALITY),
            )
        } catch (error: Throwable) {
            warn("remote_frame failed: ${error.javaClass.simpleName}: ${error.message}")
            consecutiveFrameFailures++
            if (consecutiveFrameFailures >= MAX_FRAME_FAILURES) {
                stopFromLoop("handler_unavailable")
                return false
            }
            return true
        }
        if (frame.optBoolean("locked", false)) {
            // 锁屏时不截帧属于正常路径，不计失败。
            consecutiveFrameFailures = 0
            return true
        }
        val jpeg = frame.optString("jpeg")
        if (jpeg.isEmpty()) {
            consecutiveFrameFailures++
            if (consecutiveFrameFailures >= MAX_FRAME_FAILURES) {
                warn("remote frame unavailable: ${frame.optString("error", "screenshot_failed")}")
                stopFromLoop("handler_unavailable")
                return false
            }
            return true
        }
        consecutiveFrameFailures = 0
        return try {
            Gomobile.hostScreenPublishFrame(
                handle,
                jpeg,
                frame.optLong("width", 0L),
                frame.optLong("height", 0L),
                frame.optLong("rotation", 0L),
                frame.optLong("ts", System.currentTimeMillis()),
            )
            true
        } catch (error: Throwable) {
            warn("hostScreenPublishFrame failed: ${error.javaClass.simpleName}: ${error.message}")
            stopFromLoop("handler_unavailable")
            false
        }
    }

    private fun setLocked(handle: String, locked: Boolean) {
        runCatching { Gomobile.hostScreenSetLocked(handle, locked) }
            .onFailure { warn("hostScreenSetLocked failed: ${it.javaClass.simpleName}") }
    }

    /** 从泵线程内部停止：通知 Go 并释放会话，然后让 while 循环退出。 */
    private fun stopFromLoop(reason: String) {
        running = false
        generation++
        shutdown(reason)
    }

    /** 通知 Go 会话结束并清本地状态；调用方负责线程生命周期。 */
    private fun shutdown(reason: String) {
        // 先收掉 H.264 通路并显式结束特权进程会话：通知栏「停止远程控制」、client_stop
        // 与 host_stopped 都走这里，不这么做的话特权进程里的编码器、VirtualDisplay 与
        // 17007 监听会继续跑（既耗电也一直在采集屏幕）。
        listenerHandle()?.let { handle ->
            detachVideo(handle)
            runCatching { telephony()?.request("remote_end", emptyMap<String, Any?>()) }
        }
        videoAttached = false
        handlerReady = false
        lastLockedReported = null
        consecutiveFrameFailures = 0
        val handle = listenerHandle()
        if (handle != null) {
            runCatching { Gomobile.hostScreenSetReady(handle, false) }
            runCatching { Gomobile.hostScreenStop(handle, reason) }
        }
        HostService.updateRemoteControl(active = false, clientName = null)
    }

    private fun isLocalLocked(): Boolean = try {
        val keyguard = context.getSystemService(KeyguardManager::class.java)
        val power = context.getSystemService(PowerManager::class.java)
        val locked = keyguard?.isKeyguardLocked() == true
        val interactive = power?.isInteractive() != false
        locked || !interactive
    } catch (_: Throwable) {
        false
    }

    private fun warn(message: String) {
        val now = SystemClock.elapsedRealtime()
        if (now - lastWarningAt < WARNING_INTERVAL_MS) return
        lastWarningAt = now
        Log.w(TAG, message)
    }

    private fun info(message: String) {
        Log.i(TAG, message)
    }

    companion object {
        private const val TAG = "TailPhoneScreen"
        private const val POLL_INTERVAL_MS = 15L
        private const val POLL_LIMIT = 64L
        private const val FRAME_INTERVAL_MS = 200L
        private const val BEGIN_RETRY_MS = 1000L
        /** 旋转看门狗间隔：每秒比一次屏幕尺寸。 */
        private const val VIDEO_CHECK_INTERVAL_MS = 1000L
    /** 「不会自己好」的 remote_begin 失败重试上限（约 3 秒）；超过就结束会话给主控明确原因。 */
    private const val MAX_BEGIN_FAILURES = 3
    private const val LOCK_RECHECK_MS = 150L
        private const val MAX_FRAME_FAILURES = 8
        private const val WARNING_INTERVAL_MS = 10_000L
        private const val DEFAULT_MAX_WIDTH = 540L
        private const val DEFAULT_QUALITY = 65L
    }
}
