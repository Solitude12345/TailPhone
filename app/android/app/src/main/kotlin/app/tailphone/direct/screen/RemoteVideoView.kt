package app.tailphone.direct.screen

import android.content.Context
import android.graphics.Color
import android.media.MediaCodec
import android.media.MediaFormat
import android.os.SystemClock
import android.util.Log
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import io.flutter.plugin.platform.PlatformView
import java.nio.ByteBuffer

/**
 * 主控端 H.264 渲染平台视图。
 *
 * 组成：一个 `SurfaceView` + 一个**独立解码线程**。
 *  - 主线程只做三件事：`surfaceCreated/surfaceDestroyed` 生命周期、把 CONFIG/FRAME 塞进有界队列、触摸归一化回调；
 *  - 所有 `MediaCodec` 调用（create/configure/start/dequeue/queue/release/stop/release）都在解码线程上执行，
 *    主线程**永远不做阻塞 dequeue**（否则会卡住 Flutter 的 UI 线程）；
 *  - CONFIG 包（flag=2）解析出 SPS/PPS 后（重新）配置解码器，FRAME(0)/KEY(1) 包 `queueInputBuffer`，
 *    输出 `releaseOutputBuffer(idx, true)` 直接渲染到 SurfaceView；
 *  - 队列满时丢**最旧**的帧并计入 dropped（与 Go 侧「只保留最新帧」的策略一致）。
 *
 * 线程模型：`stateLock` 同时是状态锁与解码线程的等待监视器。持锁期间绝不调用 MediaCodec，
 * 需要等待时用 `stateLock.wait(timeout)`，任何入队/配置/释放请求都会 `notifyAll()` 唤醒解码线程。
 *
 * @param viewId 工厂分配的原生 id；回给 Dart 的 id 是 [publicId]（由 channel 在 `create(viewId)` 时绑定）。
 * @param hintWidth / [hintHeight] 可选的编码尺寸提示（来自 Dart 的 creationParams）。
 *        没有提示时会尝试从 SPS 解析，仍失败才退回 16x16 的安全下限。
 *
 * 视图本身就是 `SurfaceView`（不是再套一层容器）：Flutter 把 `getView()` 返回的 View 直接
 * 放进平台视图槽位并按它派发触摸，如果返回子 View，本类的 `onTouchEvent` 就永远不会被调用。
 */
class RemoteVideoView(
    context: Context,
    val viewId: Int,
    private val sink: RemoteVideoSink,
    hintWidth: Int = 0,
    hintHeight: Int = 0,
) : SurfaceView(context), PlatformView, SurfaceHolder.Callback {

    /**
     * 回给 Dart 的 viewId：**原样回显** Dart 传进来的那个值（Dart 侧目前是 `'tpv-N'` 字符串，
     * 也接受 int）。与 Flutter 工厂分配的 [viewId] 可能不同，所以两者都注册在 channel 里。
     */
    @Volatile
    var publicId: Any = viewId
        private set

    /** 本视图在 channel 注册表里占用的所有 key（Flutter 的 int id + Dart 的 id）。 */
    internal val channelKeys = LinkedHashSet<Any>()

    // ---- 全部由 stateLock 保护 ----
    // 用 java.lang.Object 是为了拿到 wait/notifyAll（kotlin.Any 没有）；抑制平台类映射告警。
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN")
    private val stateLock = Object()
    private var surface: Surface? = null
    private var surfaceReady = false
    private var running = true
    private var released = false
    private var codec: MediaCodec? = null
    private var configured = false
    /**
     * 解码线程正在 `create/configure/start` 一个解码器。
     * `surfaceDestroyed`/`release` 必须等它归零，否则可能把解码器绑到已销毁的 Surface 上。
     */
    private var configuring = false
    private var reconfigureRequested = false
    private var releaseRequested = false
    private var configureFailed = false
    private var pendingCsd0: ByteArray? = null
    private var pendingCsd1: ByteArray? = null
    private var formatWidth = 0
    private var formatHeight = 0
    /** 上一次解码器实际输出尺寸，仅在没有 Dart hint 也解析不出 SPS 时兜底。 */
    private var learnedWidth = 0
    private var learnedHeight = 0
    private val queue = ArrayDeque<Frame>()
    private var decodedFrames = 0L
    private var droppedFrames = 0L

    // ---- 只由解码线程访问 ----
    private var lastStatsAtMs = 0L
    private var lastStatsDecoded = 0L

    @Volatile
    private var lastErrorAtMs = 0L

    private val decodeThread: Thread

    init {
        setBackgroundColor(Color.BLACK)
        formatWidth = if (hintWidth > 0) hintWidth else 0
        formatHeight = if (hintHeight > 0) hintHeight else 0
        holder.addCallback(this)
        decodeThread = Thread({ decodeLoop() }, "tailphone-video-$viewId").apply {
            isDaemon = true
            start()
        }
    }

    /** channel 在 `create(viewId)` 时把 Dart 侧 id 绑到本视图。 */
    internal fun bindPublicId(id: Any) {
        publicId = id
    }

    /**
     * 更新 `MediaFormat` 的尺寸提示（Dart 在 `create` 里带 `width`/`height` 时）。
     * 已经配置过就触发一次重建，让新的提示立刻生效。
     */
    internal fun updateFormatHint(width: Int, height: Int) {
        if (width <= 0 || height <= 0) return
        synchronized(stateLock) {
            formatWidth = width
            formatHeight = height
            if (configured) reconfigureRequested = true
            stateLock.notifyAll()
        }
    }

    // ---------------------------------------------------------------- 对外 API（channel 调用，主线程）

    /**
     * 投递一个视频包。[flag] 取 [H264NalParser.FLAG_CONFIG] / `FLAG_FRAME` / `FLAG_KEY_FRAME` / `FLAG_END`。
     * 本方法只做解析与入队，不会阻塞。
     */
    fun pushFrame(bytes: ByteArray, flag: Int, ptsUs: Long) {
        when (flag) {
            H264NalParser.FLAG_CONFIG -> {
                val settings = H264NalParser.parseConfig(bytes)
                if (settings == null) {
                    reportError(ERROR_INVALID_CONFIG, "CONFIG packet without an H.264 SPS")
                    return
                }
                synchronized(stateLock) {
                    pendingCsd0 = settings.csd0
                    pendingCsd1 = settings.csd1
                    configureFailed = false
                    reconfigureRequested = true
                    stateLock.notifyAll()
                }
            }

            H264NalParser.FLAG_END -> enqueue(
                Frame(ByteArray(0), ptsUs, H264NalParser.CODEC_FLAG_END_OF_STREAM),
            )

            else -> {
                if (bytes.isEmpty()) return
                enqueue(Frame(bytes, ptsUs, H264NalParser.mapFlag(flag)))
            }
        }
    }

    /**
     * 是否已经缓存了可用的 CONFIG（SPS/PPS）。
     *
     * `pushFrame(CONFIG)` 与 Surface 重建之后，[reset] 都靠这份缓存重建解码器；
     * 工厂层在视图注册前补投的 CONFIG 也会走到这里。
     */
    val hasCachedConfig: Boolean
        get() = synchronized(stateLock) { pendingCsd0 != null }

    /**
     * 清空积压并要求重新配置（旋转 / 分辨率变化 / 解码器出错后由 Dart 调用）。
     *
     * 重建用的是**内部缓存的最近一次 CONFIG**（`pendingCsd0/csd1`），所以旋转后不需要等被控端
     * 重发 SPS/PPS 就能重配。重建期间到达的帧只会进入有界队列（`configured=false` 时解码线程
     * 不 `pump`），不会碰到已释放的 codec。
     */
    fun reset() {
        synchronized(stateLock) {
            queue.clear()
            configureFailed = false
            reconfigureRequested = true
            stateLock.notifyAll()
        }
    }

    /** 释放解码器与线程；幂等。同时通知 channel 摘掉本视图。 */
    fun release() {
        val alreadyReleased: Boolean
        synchronized(stateLock) {
            alreadyReleased = released
            released = true
            running = false
            queue.clear()
            stateLock.notifyAll()
        }
        if (alreadyReleased) return
        try {
            holder.removeCallback(this)
        } catch (_: Throwable) {
        }
        try {
            decodeThread.join(RELEASE_WAIT_MS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
        }
        sink.onViewReleased(this)
    }

    // ---------------------------------------------------------------- PlatformView

    override fun getView(): SurfaceView = this

    override fun dispose() {
        release()
    }

    // ---------------------------------------------------------------- SurfaceHolder.Callback

    override fun surfaceCreated(holder: SurfaceHolder) {
        synchronized(stateLock) {
            surface = holder.surface
            surfaceReady = true
            // surface 回来之前收到的 CONFIG 要在这里补配。
            if (pendingCsd0 != null) reconfigureRequested = true
            stateLock.notifyAll()
        }
    }

    override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
        // 视图尺寸变化由 Dart 侧重新布局；解码器不需要因为 Surface 尺寸变化而重建。
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        // surfaceDestroyed 时必须释放解码器，否则会在失效 Surface 上渲染。
        synchronized(stateLock) {
            surfaceReady = false
            surface = null
        }
        releaseCodecAndWait(RELEASE_WAIT_MS)
    }

    // ---------------------------------------------------------------- 触摸

    override fun onTouchEvent(event: MotionEvent): Boolean {
        val action = when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> "down"
            MotionEvent.ACTION_MOVE -> "move"
            MotionEvent.ACTION_UP -> "up"
            MotionEvent.ACTION_CANCEL -> "cancel"
            else -> return false
        }
        val viewWidth = width
        val viewHeight = height
        if (viewWidth <= 0 || viewHeight <= 0) return true
        val point = H264NalParser.normalizeTouch(event.x, event.y, viewWidth, viewHeight)
        sink.sendTouch(publicId, action, point[0].toDouble(), point[1].toDouble())
        return true
    }

    // ---------------------------------------------------------------- 解码线程

    private fun decodeLoop() {
        val info = MediaCodec.BufferInfo()
        synchronized(stateLock) { lastStatsAtMs = SystemClock.uptimeMillis() }
        while (true) {
            var target: MediaCodec? = null
            var needRelease = false
            var needConfigure = false
            synchronized(stateLock) {
                if (!running) {
                    needRelease = true
                } else {
                    needRelease = releaseRequested
                    needConfigure = !needRelease && (reconfigureRequested || (
                        !configured && !configureFailed && codec == null &&
                            pendingCsd0 != null && surfaceReady
                        ))
                    // 在锁内就标记「正在配置」：surfaceDestroyed 的 releaseCodecAndWait
                    // 必须能等到它归零，否则 configure 会与 Surface 销毁赛跑。
                    if (needConfigure) configuring = true
                    if (!needRelease && !needConfigure && configured) target = codec
                }
            }
            if (needRelease) {
                doReleaseCodec()
                if (isStopped()) return
                continue
            }
            if (needConfigure) {
                // 跳过（例如 Surface 还没准备好）时短暂退避，避免空转。
                if (!tryConfigure()) idleWait()
                continue
            }
            if (target == null) {
                idleWait()
                reportStatsIfDue()
                continue
            }
            val worked = pump(target, info)
            reportStatsIfDue()
            if (!worked) idleWait()
        }
    }

    private fun isStopped(): Boolean = synchronized(stateLock) { !running }

    private fun idleWait() {
        synchronized(stateLock) {
            if (!running) return
            try {
                stateLock.wait(IDLE_WAIT_MS)
            } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    /** 一次解码迭代：先排空输出（渲染），再喂一个输入包。返回 true 表示干了活。 */
    private fun pump(codec: MediaCodec, info: MediaCodec.BufferInfo): Boolean {
        var worked = false
        try {
            var outputIndex = codec.dequeueOutputBuffer(info, 0)
            while (outputIndex >= 0) {
                // true = 直接渲染到 configure 传入的 Surface。
                codec.releaseOutputBuffer(outputIndex, true)
                synchronized(stateLock) { decodedFrames++ }
                worked = true
                outputIndex = codec.dequeueOutputBuffer(info, 0)
            }
            if (outputIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                onOutputFormatChanged(codec)
                worked = true
            }
        } catch (error: IllegalStateException) {
            failAndRequestReconfigure(error)
            return worked
        }

        val frame = nextFrame() ?: return worked
        try {
            val inputIndex = codec.dequeueInputBuffer(0)
            if (inputIndex < 0) {
                // 输入缓冲暂时用满：放回队首，下一轮再喂（不计入 dropped）。
                requeueFront(frame)
                return worked
            }
            val buffer = codec.getInputBuffer(inputIndex)
            if (buffer == null) {
                countDropped()
                return worked
            }
            buffer.clear()
            buffer.put(frame.data)
            codec.queueInputBuffer(inputIndex, 0, frame.data.size, frame.ptsUs, frame.codecFlag)
            worked = true
        } catch (error: RuntimeException) {
            countDropped()
            failAndRequestReconfigure(error)
        }
        return worked
    }

    /**
     * 用当前 csd 与 Surface 配置解码器。
     *
     * @return true 表示真的尝试过 create/configure（成功或失败都算）；
     *         false 表示条件不满足而跳过（Surface 不可用 / 还没有 SPS），调用方需要退避重试。
     *
     * 调用方（解码线程）在进入本方法前已经把 `configuring` 置为 true；本方法**任何返回路径**
     * 都会在 `finally` 里清掉它并唤醒 `releaseCodecAndWait`。create/configure/start 是几十毫秒的
     * 阻塞操作，期间主线程可能已经 `surfaceDestroyed`，所以开始前与结束后都必须复查
     * Surface 的身份与有效性：一旦失效就立刻 stop/release，回到未配置状态，绝不留一个绑在
     * 失效 Surface 上的解码器。
     */
    private fun tryConfigure(): Boolean {
        val csd0: ByteArray?
        val csd1: ByteArray?
        val target: Surface?
        synchronized(stateLock) {
            reconfigureRequested = false
            csd0 = pendingCsd0
            csd1 = pendingCsd1
            target = if (surfaceReady && !released && running) surface else null
        }
        if (csd0 == null || target == null || !target.isValid()) {
            finishConfigure()
            return false
        }

        var created: MediaCodec? = null
        try {
            // 旧的 codec 必须先彻底释放，否则 configure 会占用同一路解码器。
            doReleaseCodec()

            val (width, height) = resolveFormatSize(csd0)
            val format = MediaFormat.createVideoFormat(MIME_TYPE, maxOf(width, 16), maxOf(height, 16))
            format.setByteBuffer("csd-0", ByteBuffer.wrap(csd0))
            if (csd1 != null) format.setByteBuffer("csd-1", ByteBuffer.wrap(csd1))
            val decoder = MediaCodec.createDecoderByType(MIME_TYPE)
            created = decoder
            decoder.configure(format, target, null, 0)
            decoder.start()
            var adopted = false
            synchronized(stateLock) {
                // 后置复查：configure 期间 Surface 可能已被销毁/替换，或视图已释放。
                if (surfaceReady && !released && running && surface === target && target.isValid()) {
                    codec = decoder
                    configured = true
                    configureFailed = false
                    adopted = true
                }
            }
            if (adopted) {
                Log.d(TAG, "decoder configured ${maxOf(width, 16)}x${maxOf(height, 16)} csd1=${csd1 != null}")
            } else {
                // 目标 Surface 已失效：立即释放，回到未配置状态，等 surfaceCreated 再配。
                stopAndReleaseQuietly(decoder)
                created = null
                synchronized(stateLock) {
                    codec = null
                    configured = false
                    configureFailed = false
                    if (pendingCsd0 != null && surfaceReady) reconfigureRequested = true
                }
                Log.d(TAG, "decoder configure discarded: surface went away")
            }
        } catch (error: Throwable) {
            stopAndReleaseQuietly(created)
            val surfaceLost: Boolean
            synchronized(stateLock) {
                surfaceLost = !surfaceReady || released || !running || surface !== target
                codec = null
                configured = false
                if (surfaceLost) {
                    // 失败原因是 Surface 被销毁：不算解码器错误，等 Surface 回来重试。
                    configureFailed = false
                    if (pendingCsd0 != null && surfaceReady) reconfigureRequested = true
                } else {
                    configureFailed = true
                }
            }
            if (surfaceLost) {
                Log.d(TAG, "decoder configure aborted: surface went away")
            } else {
                reportError(ERROR_CONFIGURE_FAILED, error.message ?: error.javaClass.simpleName)
            }
        } finally {
            finishConfigure()
        }
        return true
    }

    /** 结束一次 configure 尝试：清 `configuring` 并唤醒可能在等它的 `releaseCodecAndWait`。 */
    private fun finishConfigure() {
        synchronized(stateLock) {
            configuring = false
            stateLock.notifyAll()
        }
    }

    private fun stopAndReleaseQuietly(codec: MediaCodec?) {
        if (codec == null) return
        try {
            codec.stop()
        } catch (_: Throwable) {
        }
        try {
            codec.release()
        } catch (_: Throwable) {
        }
    }

    /**
     * `MediaFormat` 的尺寸提示优先级：Dart hint > SPS 解析 > 兜底默认值。
     * 解码器的真实几何由 SPS/PPS 决定，这里只是给 Surface 一个合理的初始缓冲尺寸。
     */
    private fun resolveFormatSize(csd0: ByteArray): Pair<Int, Int> {
        val hintWidth = synchronized(stateLock) { formatWidth }
        val hintHeight = synchronized(stateLock) { formatHeight }
        if (hintWidth > 0 && hintHeight > 0) return hintWidth to hintHeight
        val fromSps = H264NalParser.parseSpsDimensions(csd0)
        if (fromSps != null) return fromSps[0] to fromSps[1]
        // 学习到的尺寸可能来自旋转前的旧码流，所以排在 SPS 之后。
        val learnedW = synchronized(stateLock) { learnedWidth }
        val learnedH = synchronized(stateLock) { learnedHeight }
        if (learnedW > 0 && learnedH > 0) return learnedW to learnedH
        return DEFAULT_FORMAT_SIZE to DEFAULT_FORMAT_SIZE
    }

    private fun onOutputFormatChanged(codec: MediaCodec) {
        try {
            val format = codec.outputFormat
            val width = format.getInteger("width")
            val height = format.getInteger("height")
            if (width > 0 && height > 0) {
                synchronized(stateLock) {
                    learnedWidth = width
                    learnedHeight = height
                }
            }
            Log.d(TAG, "decoder output format ${width}x$height")
        } catch (_: Throwable) {
        }
    }

    private fun doReleaseCodec() {
        val old = synchronized(stateLock) {
            val current = codec
            codec = null
            configured = false
            current
        }
        if (old != null) {
            try {
                old.stop()
            } catch (_: Throwable) {
            }
            try {
                old.release()
            } catch (_: Throwable) {
            }
        }
        synchronized(stateLock) {
            releaseRequested = false
            stateLock.notifyAll()
        }
    }

    /**
     * 请求解码线程释放 codec，并最多等 [timeoutMs]；由 surfaceDestroyed 调用。
     *
     * 除了等 `releaseRequested` 归零，还必须等 `configuring` 归零：否则在途的
     * `configure` 会把解码器绑到正在销毁的 Surface 上。即使超时返回，[tryConfigure] 的后置
     * 复查也会把那个解码器释放掉，这里的等待只是把窗口压到最小。
     */
    private fun releaseCodecAndWait(timeoutMs: Long) {
        synchronized(stateLock) {
            if (codec == null && !configured && !configuring) return
            releaseRequested = true
            stateLock.notifyAll()
        }
        val deadline = SystemClock.uptimeMillis() + timeoutMs
        synchronized(stateLock) {
            while ((releaseRequested || configuring) && SystemClock.uptimeMillis() < deadline) {
                try {
                    stateLock.wait(20)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return
                }
            }
        }
    }

    private fun failAndRequestReconfigure(error: Throwable) {
        reportError(ERROR_DECODE_FAILED, error.message ?: error.javaClass.simpleName)
        synchronized(stateLock) {
            reconfigureRequested = true
            configureFailed = false
        }
    }

    // ---------------------------------------------------------------- 队列

    private fun enqueue(frame: Frame) {
        synchronized(stateLock) {
            while (queue.size >= MAX_PENDING_FRAMES) {
                queue.removeFirst()
                droppedFrames++
            }
            queue.addLast(frame)
            stateLock.notifyAll()
        }
    }

    private fun nextFrame(): Frame? = synchronized(stateLock) {
        if (queue.isEmpty()) null else queue.removeFirst()
    }

    private fun requeueFront(frame: Frame) {
        synchronized(stateLock) {
            if (queue.size < MAX_PENDING_FRAMES) queue.addFirst(frame)
        }
    }

    private fun countDropped() {
        synchronized(stateLock) { droppedFrames++ }
    }

    // ---------------------------------------------------------------- 统计 / 错误（每秒最多一次）

    private fun reportStatsIfDue() {
        val now = SystemClock.uptimeMillis()
        val elapsed = now - lastStatsAtMs
        if (elapsed < STATS_INTERVAL_MS) return
        val decoded: Long
        val dropped: Long
        val fps: Double
        synchronized(stateLock) {
            decoded = decodedFrames
            dropped = droppedFrames
        }
        fps = (decoded - lastStatsDecoded) * 1000.0 / elapsed
        lastStatsDecoded = decoded
        lastStatsAtMs = now
        sink.sendStats(publicId, decoded.toInt(), dropped.toInt(), fps)
    }

    private fun reportError(code: String, message: String?) {
        val now = SystemClock.uptimeMillis()
        if (now - lastErrorAtMs < ERROR_INTERVAL_MS) return
        lastErrorAtMs = now
        Log.w(TAG, "video error $code: $message")
        sink.sendError(publicId, code, message)
    }

    /** 队列里的一帧（[codecFlag] 已经是 MediaCodec 的 flag）。 */
    private class Frame(val data: ByteArray, val ptsUs: Long, val codecFlag: Int)

    companion object {
        private const val TAG = "TailPhoneRemoteVideo"

        /** 解码器 MIME：H.264。 */
        const val MIME_TYPE = "video/avc"

        /** 队列上限：超出丢最旧帧，保证低延迟。 */
        private const val MAX_PENDING_FRAMES = 8

        /** 空闲时解码线程的等待上限（毫秒）；有新帧/新状态会立即被唤醒。 */
        private const val IDLE_WAIT_MS = 4L

        /** surfaceDestroyed / dispose 等待解码线程收尾的上限。 */
        private const val RELEASE_WAIT_MS = 800L

        private const val STATS_INTERVAL_MS = 1000L
        private const val ERROR_INTERVAL_MS = 1000L

        /** 既没有 hint 也解析不出 SPS 尺寸时的兜底；解码器会按 SPS 自行确定真实几何。 */
        private const val DEFAULT_FORMAT_SIZE = 1920

        const val ERROR_INVALID_CONFIG = "invalid_config"
        const val ERROR_CONFIGURE_FAILED = "decoder_configure_failed"
        const val ERROR_DECODE_FAILED = "decoder_frame_failed"
    }
}

/**
 * 平台视图 → Dart 的回调出口（`onTouch` / `onStats` / `onError`）。
 *
 * 实现方必须自己保证线程安全：触摸在主线程，统计/错误在解码线程。
 */
interface RemoteVideoSink {
    fun sendTouch(viewId: Any, action: String, x: Double, y: Double)

    fun sendStats(viewId: Any, decoded: Int, dropped: Int, fps: Double)

    fun sendError(viewId: Any, code: String, message: String?)

    /** 视图已释放（Flutter `PlatformView.dispose()` 或 channel 的 `dispose(viewId)`）。 */
    fun onViewReleased(view: RemoteVideoView)
}
