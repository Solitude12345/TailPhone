package app.tailphone.direct.screen

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * viewId 在整条链路上是**不透明标识**：Dart 目前用 `'tpv-N'` 字符串，也兼容 int。
 * 统一归一化，避免 `Long`/`Double`/`Int` 造成同一 id 查不到（StandardMessageCodec 会把 Dart int
 * 解成 Integer 或 Long）。
 */
internal fun normalizeRemoteVideoId(raw: Any?): Any? = when (raw) {
    is String -> raw.ifEmpty { null }
    is Number -> raw.toInt()
    else -> null
}

/**
 * 主控端 H.264 平台视图工厂 + 单一 [MethodChannel] 分发器。
 *
 * 为什么需要一个分发器：MethodChannel 的 handler 是**按通道名**注册的，
 * 如果每个 `RemoteVideoView` 各自 `setMethodCallHandler`，多视图时会互相覆盖。
 * 所以这里只注册一次 handler，再用 viewId 路由到具体视图。
 *
 * Dart 侧约定（与 `app/lib/client/remote_video_surface.dart` 对齐）：
 *  - `create({viewId, width?, height?})`：声明/绑定一个视图；
 *  - `dispose({viewId})` / `reset({viewId})`；
 *  - `pushFrame({viewId, bytes, flag, ptsUs})`；
 *  - 上面每个方法也接受位置参数写法（List 或裸值）；
 *  - Kotlin → Dart 统一用 Map：`onTouch({viewId, action, x, y})`、
 *    `onStats({viewId, decoded, dropped, fps})`、`onError({viewId, code, message})`，
 *    其中 `viewId` 原样回显 Dart 传入的值。
 */
class RemoteVideoChannel(messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler, RemoteVideoSink {

    private val channel = MethodChannel(messenger, CHANNEL_NAME).also {
        it.setMethodCallHandler(this)
    }
    private val mainHandler = Handler(Looper.getMainLooper())

    /** key = 该视图注册过的任意 id（Flutter 的 int id 与 Dart 的 id 都指向同一个视图）。只在主线程读写。 */
    private val views = LinkedHashMap<Any, RemoteVideoView>()

    /** 已经声明但还没对应到任何视图的 Dart id（`create` 早于工厂 `create` 时）。 */
    private val pendingIds = LinkedHashSet<Any>()

    /**
     * 每个 viewId 最近一次的 CONFIG(SPS/PPS) 包。
     *
     * CONFIG 在一个编码器生命周期里通常只发一次，而平台视图要等下一个 Flutter vsync 才建立，
     * 所以首个 CONFIG **几乎必然**早于视图注册。对未注册的 viewId 直接丢包会让解码器
     * 永远拿不到 csd → 永久黑屏，因此丢包前先缓存，`attach` 时立即补投。
     */
    private val configCache = H264NalParser.VideoConfigCache()

    // ---------------------------------------------------------------- 注册 / 摘除

    fun attach(view: RemoteVideoView, dartId: Any?) {
        register(view, view.viewId)
        if (dartId != null && dartId != view.viewId) {
            view.bindPublicId(dartId)
            register(view, dartId)
        }
        // 工厂 id / creationParams 里的 Dart id 都算已经声明过。
        pendingIds.remove(view.viewId)
        if (dartId != null) pendingIds.remove(dartId)
        val rebound = rebindPending()
        replayCachedConfig(view)
        if (rebound != null && rebound !== view) replayCachedConfig(rebound)
    }

    /**
     * 视图刚注册：把「视图建好之前」到达并被缓存的 CONFIG 立即补投给该视图。
     * 补投用的是原始 CONFIG 包（含 PPS），视图内部会解析成 csd-0/csd-1 并触发 configure。
     * 视图自己已经有 CONFIG 时跳过，避免多做一次解码器重建。
     */
    private fun replayCachedConfig(view: RemoteVideoView) {
        if (view.hasCachedConfig) return
        val bytes = view.channelKeys.firstNotNullOfOrNull { configCache.get(it) } ?: return
        Log.d(TAG, "replaying cached CONFIG for view ${view.publicId}")
        view.pushFrame(bytes, H264NalParser.FLAG_CONFIG, 0L)
    }

    override fun onViewReleased(view: RemoteVideoView) {
        view.channelKeys.forEach { views.remove(it) }
        view.channelKeys.clear()
        pendingIds.remove(view.publicId)
    }

    private fun register(view: RemoteVideoView, key: Any) {
        views[key] = view
        view.channelKeys.add(key)
    }

    /**
     * 把悬空的 Dart id 绑到唯一一个「还没有 Dart id」的视图上。
     * 覆盖「Dart 用自己的 id、creationParams 又没带 viewId」的情况；多个视图时不做猜测。
     *
     * @return 真的绑定了的那个视图（调用方需要给它补投 CONFIG），没绑返回 null。
     */
    private fun rebindPending(): RemoteVideoView? {
        if (pendingIds.size != 1) return null
        val free = views.values.distinct().filter { view ->
            view.publicId == view.viewId && view.channelKeys.size <= 1
        }
        if (free.size != 1) return null
        val view = free[0]
        val dartId = pendingIds.first()
        view.bindPublicId(dartId)
        register(view, dartId)
        pendingIds.clear()
        return view
    }

    // ---------------------------------------------------------------- MethodCallHandler（主线程）

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            METHOD_CREATE -> {
                handleCreate(call)
                result.success(true)
            }

            METHOD_DISPOSE -> {
                handleDispose(call)
                result.success(true)
            }

            METHOD_PUSH_FRAME -> result.success(handlePushFrame(call))

            METHOD_RESET -> {
                viewArg(call)?.let { views[it]?.reset() }
                result.success(true)
            }

            else -> result.notImplemented()
        }
    }

    private fun handleCreate(call: MethodCall) {
        val dartId = viewArg(call) ?: return
        val width = intArg(call, KEY_WIDTH, 1) ?: 0
        val height = intArg(call, KEY_HEIGHT, 2) ?: 0

        val existing = views[dartId]
        if (existing != null) {
            existing.bindPublicId(dartId)
            existing.updateFormatHint(width, height)
            pendingIds.remove(dartId)
            return
        }
        // 视图还没被工厂创建：先记下来，工厂 attach 时再绑定。
        pendingIds.add(dartId)
        rebindPending()?.let { replayCachedConfig(it) }
    }

    private fun handleDispose(call: MethodCall) {
        val dartId = viewArg(call) ?: return
        pendingIds.remove(dartId)
        // release() 会回调 onViewReleased，把注册表一起摘干净。
        views[dartId]?.release()
    }

    private fun handlePushFrame(call: MethodCall): Boolean {
        val dartId = viewArg(call) ?: return false
        val bytes = rawArg(call, KEY_BYTES, 1) as? ByteArray ?: return false
        val flag = intArg(call, KEY_FLAG, 2) ?: H264NalParser.FLAG_FRAME
        val ptsUs = longArg(call, KEY_PTS_US, 3) ?: 0L
        val isConfig = flag == H264NalParser.FLAG_CONFIG
        if (isConfig) {
            // 视图可能还没建好（AndroidView 要等下一个 vsync）：先按 viewId 缓存，
            // attach 时补投，避免唯一的 CONFIG 被静默丢弃导致永久黑屏。
            configCache.put(dartId, bytes)
        }
        val view = views[dartId]
        if (view != null) {
            view.pushFrame(bytes, flag, ptsUs)
            return true
        }
        // 视图未注册：只有可解析的 CONFIG 有缓存价值，其余帧照旧丢弃。
        return isConfig && configCache.contains(dartId)
    }

    // ---------------------------------------------------------------- 参数解析（Map 与位置参数都接受）

    private fun viewArg(call: MethodCall): Any? = normalizeRemoteVideoId(rawArg(call, KEY_VIEW_ID, 0))

    private fun rawArg(call: MethodCall, key: String, position: Int): Any? {
        val args = call.arguments
        (args as? Map<*, *>)?.let { return it[key] }
        (args as? List<*>)?.let { return it.getOrNull(position) }
        return args
    }

    private fun intArg(call: MethodCall, key: String, position: Int): Int? =
        (rawArg(call, key, position) as? Number)?.toInt()

    private fun longArg(call: MethodCall, key: String, position: Int): Long? =
        (rawArg(call, key, position) as? Number)?.toLong()

    // ---------------------------------------------------------------- RemoteVideoSink（任意线程）

    override fun sendTouch(viewId: Any, action: String, x: Double, y: Double) {
        invokeOnMain(
            METHOD_ON_TOUCH,
            linkedMapOf<String, Any?>(
                KEY_VIEW_ID to viewId,
                KEY_ACTION to action,
                KEY_X to x,
                KEY_Y to y,
            ),
        )
    }

    override fun sendStats(viewId: Any, decoded: Int, dropped: Int, fps: Double) {
        invokeOnMain(
            METHOD_ON_STATS,
            linkedMapOf<String, Any?>(
                KEY_VIEW_ID to viewId,
                KEY_DECODED to decoded,
                KEY_DROPPED to dropped,
                KEY_FPS to fps,
            ),
        )
    }

    override fun sendError(viewId: Any, code: String, message: String?) {
        invokeOnMain(
            METHOD_ON_ERROR,
            linkedMapOf<String, Any?>(
                KEY_VIEW_ID to viewId,
                KEY_CODE to code,
                KEY_MESSAGE to message,
            ),
        )
    }

    private fun invokeOnMain(method: String, arguments: Any?) {
        if (Looper.myLooper() === Looper.getMainLooper()) {
            dispatch(method, arguments)
            return
        }
        mainHandler.post { dispatch(method, arguments) }
    }

    private fun dispatch(method: String, arguments: Any?) {
        try {
            channel.invokeMethod(method, arguments)
        } catch (error: Throwable) {
            Log.w(TAG, "invoke $method failed: ${error.javaClass.simpleName}")
        }
    }

    companion object {
        private const val TAG = "TailPhoneRemoteVideo"

        /** 与 Dart 侧约定的视频通道名。 */
        const val CHANNEL_NAME = "app.tailphone.direct/video"

        const val METHOD_CREATE = "create"
        const val METHOD_DISPOSE = "dispose"
        const val METHOD_PUSH_FRAME = "pushFrame"
        const val METHOD_RESET = "reset"

        const val METHOD_ON_TOUCH = "onTouch"
        const val METHOD_ON_STATS = "onStats"
        const val METHOD_ON_ERROR = "onError"

        const val KEY_VIEW_ID = "viewId"
        const val KEY_WIDTH = "width"
        const val KEY_HEIGHT = "height"
        const val KEY_BYTES = "bytes"
        const val KEY_FLAG = "flag"
        const val KEY_PTS_US = "ptsUs"
        const val KEY_ACTION = "action"
        const val KEY_X = "x"
        const val KEY_Y = "y"
        const val KEY_DECODED = "decoded"
        const val KEY_DROPPED = "dropped"
        const val KEY_FPS = "fps"
        const val KEY_CODE = "code"
        const val KEY_MESSAGE = "message"
    }
}

/**
 * 平台视图工厂：viewType = [VIEW_TYPE]。
 *
 * 注册方式（MainActivity 只加一行 [register]）：
 * ```
 * flutterEngine.platformViewsController.registry.registerViewFactory(VIEW_TYPE, factory)
 * ```
 * Dart 侧 `AndroidView(viewType: VIEW_TYPE, creationParams: {'viewId': ...})` 即可。
 */
class RemoteVideoViewFactory private constructor(
    private val channel: RemoteVideoChannel,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        // Dart 用 creationParams 把自己的 viewId 与（可选的）尺寸提示带过来。
        val dartId = normalizeRemoteVideoId(params?.get(RemoteVideoChannel.KEY_VIEW_ID))
        val width = (params?.get(RemoteVideoChannel.KEY_WIDTH) as? Number)?.toInt() ?: 0
        val height = (params?.get(RemoteVideoChannel.KEY_HEIGHT) as? Number)?.toInt() ?: 0
        val view = RemoteVideoView(context, viewId, channel, width, height)
        channel.attach(view, dartId)
        return view
    }

    companion object {
        private const val TAG = "TailPhoneRemoteVideo"

        /** 与 Dart 侧约定的平台视图 viewType。 */
        const val VIEW_TYPE = "app.tailphone.direct/remote_video"

        /**
         * 在 [FlutterEngine] 上注册平台视图与视频 MethodChannel。
         * 重复注册只会记一条日志（注册表按 viewType 去重）。
         */
        fun register(engine: FlutterEngine) {
            val channel = RemoteVideoChannel(engine.dartExecutor.binaryMessenger)
            val registered = engine.platformViewsController.registry.registerViewFactory(
                VIEW_TYPE,
                RemoteVideoViewFactory(channel),
            )
            if (!registered) {
                Log.w(TAG, "viewType $VIEW_TYPE already registered; keeping the first factory")
            }
        }
    }
}
