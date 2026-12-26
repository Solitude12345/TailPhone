package app.tailphone.direct.telephony;

import android.content.Context;
import android.graphics.Point;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.hardware.display.VirtualDisplay;
import android.media.MediaCodec;
import android.media.MediaCodecInfo;
import android.media.MediaCodecList;
import android.media.MediaFormat;
import android.os.Build;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Looper;
import android.view.Display;
import android.view.Surface;
import android.view.WindowManager;

import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 被控端（特权 {@code :privileged} instrumentation 进程）的 H.264 屏幕编码器。
 *
 * <p>数据流：
 * <pre>
 *   VirtualDisplay ← MediaCodec.createInputSurface()
 *        └ 编码输出 → {@link Listener#onVideoFrame}(Annex-B, flag, ptsUs)
 * </pre>
 *
 * <p>约束与实现要点：
 * <ul>
 *   <li>采集按三级回退依次尝试：
 *       ① 反射 {@code DisplayManager.createVirtualDisplay(String,int,int,int,Surface)}（@hide 静态）
 *       ② {@code SurfaceControl.createDisplay/openTransaction/setDisplaySurface/setDisplayProjection/
 *          setDisplayLayerStack/closeTransaction}（@hide 静态）
 *       ③ 公开 {@code DisplayManager.createVirtualDisplay(name,w,h,dpi,surface,FLAG_AUTO_MIRROR)}。</li>
 *   <li>编码器：{@code video/avc} + {@code COLOR_FormatSurface}，低延迟三件套
 *       {@code max-bframes=0} / {@code KEY_LATENCY=1} / {@code KEY_LOW_LATENCY=1}，
 *       并跳过名字含 {@code v4l2} 的编码器（configure/start 成功但永不产帧）。</li>
 *   <li>{@code createInputSurface()} 之前必须让当前线程有 Looper（Android 框架的
 *       {@code Workarounds} 类也这么做）：否则抛
 *       "Can't create handler inside thread that has not called Looper.prepare()"。</li>
 *   <li>flag 判定：{@code END(4) > KEY_FRAME(1) > 0=FRAME > CODEC_CONFIG(2)=CONFIG}；
 *       其余未知 flag（如 {@code BUFFER_FLAG_PARTIAL_FRAME}）返回 {@link #FLAG_IGNORE}(-1) 被丢弃，
 *       绝不冒充 CONFIG。CONFIG 直接透传，内容就是 SPS/PPS Annex-B。</li>
 *   <li>部分编码器不产 {@code BUFFER_FLAG_CODEC_CONFIG} buffer，只在
 *       {@code INFO_OUTPUT_FORMAT_CHANGED} 的 outputFormat 里暴露 {@code csd-0/csd-1}；
 *       编码线程会在该事件上合成 CONFIG 并透传（否则客户端永远拿不到 csd → 黑屏）。</li>
 *   <li>{@link #start()} / {@link #stop()} 幂等；错误统一落到 {@link #lastError()} 并回调
 *       {@link Listener#onVideoError}；监听回调都在监视器之外触发，避免接线方在回调里调用
 *       {@code stop()} 造成自锁。</li>
 * </ul>
 *
 * <p>MediaCodec / VirtualDisplay 的行为随设备与系统版本差异较大，编码帧率与延迟由设备
 * 硬件编码器和系统虚拟显示实现决定。
 */
public final class RemoteScreenEncoder {

    /** 编码输出回调；实现方需保证不阻塞（编码线程直接调用）。 */
    public interface Listener {
        /**
         * 一帧编码输出（Annex-B H.264）。
         *
         * @param flag {@link #FLAG_FRAME} / {@link #FLAG_KEY_FRAME} / {@link #FLAG_CONFIG} / {@link #FLAG_END}
         * @param ptsUs 编码器给出的 presentationTimeUs
         */
        void onVideoFrame(byte[] data, int flag, long ptsUs);

        /** 致命错误（编码线程已退出）；code 是稳定错误码，message 是原因。 */
        void onVideoError(String code, String message);
    }

    /** 普通帧（bufferInfo.flags == 0）。 */
    public static final int FLAG_FRAME = 0;
    /** 关键帧（BUFFER_FLAG_KEY_FRAME）。 */
    public static final int FLAG_KEY_FRAME = 1;
    /** 编解码器配置（SPS/PPS，Annex-B，直接透传）。 */
    public static final int FLAG_CONFIG = 2;
    /** 流结束（BUFFER_FLAG_END_OF_STREAM）。 */
    public static final int FLAG_END = 4;
    /** 无法映射的 MediaCodec 输出 flag：整帧丢弃，不通知监听方。 */
    public static final int FLAG_IGNORE = -1;

    private static final String MIME_TYPE = "video/avc";
    private static final String DISPLAY_NAME = "tailphone-h264";
    /** configure/start 成功但永不产帧的编码器标记。 */
    private static final String UNRELIABLE_ENCODER_MARKER = "v4l2";
    private static final String[] SOFTWARE_ENCODER_FALLBACKS = {
        "c2.android.avc.encoder",
        "OMX.google.h264.encoder",
    };

    /** 首帧等待 1s；之后 100ms（屏幕静止时不要杀掉编码器）。 */
    private static final long FIRST_FRAME_TIMEOUT_US = 1_000_000L;
    private static final long FRAME_TIMEOUT_US = 100_000L;
    /** 首帧前连续 TRY_AGAIN 次数上限，超过即判定"编码器不产帧"。 */
    private static final int MAX_EMPTY_POLLS = 6;
    private static final int DEFAULT_FRAME_RATE = 60;
    private static final int DEFAULT_BITRATE = 4_000_000;
    private static final int DEFAULT_DENSITY_DPI = 160;
    private static final int MIN_VIDEO_EDGE = 8;
    private static final int I_FRAME_INTERVAL_SECONDS = 1;
    private static final long REPEAT_PREVIOUS_FRAME_AFTER_US = 100_000L;
    private static final long JOIN_TIMEOUT_MS = 2_000L;

    private final int maxWidth;
    private final int bitrate;
    private final int frameRate;
    private final Listener listener;

    private final AtomicBoolean keyFrameRequested = new AtomicBoolean(false);
    private final AtomicLong framesEncoded = new AtomicLong();

    /** 所有状态迁移与资源释放都在这个监视器下进行。 */
    private volatile boolean running;
    private volatile String lastError;
    private volatile String captureMode = "none";
    private volatile int deviceWidth;
    private volatile int deviceHeight;
    private volatile int videoWidth;
    private volatile int videoHeight;
    private volatile String codecName = "";

    private MediaCodec codec;
    private Surface inputSurface;
    private VirtualDisplay virtualDisplay;
    private IBinder displayToken;
    private Thread encodeThread;
    /** 最近一次已透传的 csd（SPS/PPS），用于避免 {@code INFO_OUTPUT_FORMAT_CHANGED} 重复上报。 */
    private volatile byte[] sentCsd;

    public RemoteScreenEncoder(int maxWidth, int bitrate, int frameRate, Listener listener) {
        this.maxWidth = maxWidth;
        this.bitrate = bitrate > 0 ? bitrate : DEFAULT_BITRATE;
        this.frameRate = frameRate > 0 ? frameRate : DEFAULT_FRAME_RATE;
        this.listener = listener;
    }

    /**
     * 建立虚拟显示 + 配置 MediaCodec 并启动编码线程。
     *
     * <p>幂等：已成功运行时直接返回 true。失败返回 false，原因见 {@link #lastError()}，
     * 同时回调 {@link Listener#onVideoError}。
     */
    public boolean start() {
        String errorCode = null;
        String errorMessage = null;
        synchronized (this) {
            if (running) return true;
            lastError = null;
            captureMode = "none";
            sentCsd = null;
            try {
                applyHiddenApiExemptions();
                DisplaySnapshot display = readDisplayInfo();
                deviceWidth = display.width;
                deviceHeight = display.height;
                int[] video = computeVideoSize(deviceWidth, deviceHeight, maxWidth);
                videoWidth = video[0];
                videoHeight = video[1];

                List<String> candidates = listEncoderCandidates();
                if (candidates.isEmpty()) throw new IllegalStateException("No H.264 encoder available");

                Throwable lastFailure = null;
                for (String candidate : candidates) {
                    // 部分 OEM 编码器（例如 OPPO 的 qcom.encoder.avc / c2.qti.avc.encoder）
                    // 会直接拒绝 KEY_LOW_LATENCY / KEY_LATENCY，configure 返回 -22。
                    // 先尝试全量低延迟参数，失败后逐级退回兼容参数，避免远程控制完全没有画面。
                    for (int formatLevel = 2; formatLevel >= 0; formatLevel--) {
                        MediaCodec created = null;
                        Surface surface = null;
                        try {
                            created = MediaCodec.createByCodecName(candidate);
                            String actual = created.getName();
                            if (isUnreliableEncoder(actual)) {
                                // 创建后再校验一次：某些设备 createByCodecName 会解析到别名。
                                created.release();
                                break;
                            }
                            MediaFormat format = buildFormat(formatLevel);
                            created.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE);
                            prepareLooper();
                            surface = created.createInputSurface();
                            startCapture(surface, display);
                            created.start();

                            codec = created;
                            inputSurface = surface;
                            codecName = actual;
                            running = true;
                            encodeThread = new Thread(this::encodeLoop, "tailphone-h264-encoder");
                            encodeThread.setDaemon(true);
                            encodeThread.start();
                            return true;
                        } catch (Throwable failure) {
                            lastFailure = unwrap(failure);
                            closeCodec(created);
                            if (surface != null) {
                                try {
                                    surface.release();
                                } catch (Throwable ignored) {
                                }
                            }
                            releaseCapture();
                            codec = null;
                            inputSurface = null;
                        }
                    }
                }
                throw new IllegalStateException(
                    "No usable H.264 encoder (" + describe(lastFailure) + ")", lastFailure);
            } catch (Throwable failure) {
                running = false;
                errorCode = "encoder_unavailable";
                errorMessage = describe(unwrap(failure));
                lastError = errorCode + ": " + errorMessage;
            }
        }
        if (errorCode != null) notifyError(errorCode, errorMessage);
        return false;
    }

    /**
     * 请求编码器立刻产出一个关键帧。
     *
     * <p>优先在当前线程直接 {@code setParameters}（低延迟），失败则置位标志由编码线程下一轮补发；
     * 未运行时是空操作。
     */
    public void requestKeyFrame() {
        MediaCodec active;
        synchronized (this) {
            if (!running) return;
            active = codec;
            keyFrameRequested.set(true);
        }
        if (active == null) return;
        try {
            Bundle parameters = new Bundle();
            parameters.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
            active.setParameters(parameters);
            keyFrameRequested.set(false);
        } catch (Throwable ignored) {
            // 保留 keyFrameRequested，编码线程下一轮重试。
        }
    }

    /** 关闭编码器与虚拟显示；幂等，可从任意线程调用（不与自己 join）。 */
    public void stop() {
        Thread thread;
        synchronized (this) {
            if (!running && encodeThread == null && codec == null && inputSurface == null
                    && displayToken == null && virtualDisplay == null) {
                return;
            }
            running = false;
            thread = encodeThread;
            encodeThread = null;
            releaseResourcesLocked();
        }
        // 关键：join 必须在监视器之外，编码线程的错误路径可能还需要该监视器。
        if (thread != null && thread != Thread.currentThread()) {
            thread.interrupt();
            try {
                thread.join(JOIN_TIMEOUT_MS);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
        }
    }

    /** 当前编码分辨率 {@code {width, height}}；未启动时是 {@code {0, 0}}。 */
    public int[] videoSize() {
        return new int[]{videoWidth, videoHeight};
    }

    /** 当前设备逻辑分辨率 {@code {width, height}}（已含旋转）；未启动时是 {@code {0, 0}}。 */
    public int[] deviceSize() {
        return new int[]{deviceWidth, deviceHeight};
    }

    /**
     * 重新读取**当前**设备逻辑尺寸（含旋转）。旋转后它与 {@link #deviceSize()} 不一致，
     * 上层据此重启编码器（VirtualDisplay 的尺寸是建立时固定的，旋转后必须重建）。
     * 读取失败返回 {@code {0,0}}。
     */
    public int[] currentDeviceSize() {
        DisplaySnapshot snapshot = readDisplayInfo();
        if (snapshot == null || snapshot.width <= 0 || snapshot.height <= 0) return new int[]{0, 0};
        return new int[]{snapshot.width, snapshot.height};
    }

    /** 最近一次失败原因 {@code code: message}；成功后为 null。 */
    public String lastError() {
        return lastError;
    }

    /** 是否正在编码。 */
    public boolean isRunning() {
        return running;
    }

    /** 实际使用的编码器名字（诊断用）。 */
    public String codecName() {
        return codecName;
    }

    /** 采集方式：{@code display_manager} / {@code surface_control} / {@code auto_mirror} / {@code none}。 */
    public String captureMode() {
        return captureMode;
    }

    /** 已成功编码并回调的帧数（诊断用）。 */
    public long framesEncoded() {
        return framesEncoded.get();
    }

    // ------------------------------------------------------------------ 纯逻辑（可单测）

    /** 四舍五入到 8 的倍数（{@code (value + 4) & ~7}，与参考实现一致）。 */
    public static int round8(int value) {
        return (value + 4) & ~7;
    }

    /**
     * 设备分辨率 → 编码分辨率：长边缩到 {@code maxWidth}，再 {@code round8}，最小 8。
     * {@code maxWidth <= 0} 表示保持设备原生分辨率（仅 round8）。
     */
    public static int[] computeVideoSize(int deviceWidth, int deviceHeight, int maxWidth) {
        int width = deviceWidth;
        int height = deviceHeight;
        if (maxWidth > 0) {
            if (width >= height) {
                if (width > maxWidth) {
                    height = (int) ((long) height * maxWidth / width);
                    width = maxWidth;
                }
            } else if (height > maxWidth) {
                width = (int) ((long) width * maxWidth / height);
                height = maxWidth;
            }
        }
        width = round8(width);
        height = round8(height);
        if (width < MIN_VIDEO_EDGE) width = MIN_VIDEO_EDGE;
        if (height < MIN_VIDEO_EDGE) height = MIN_VIDEO_EDGE;
        return new int[]{width, height};
    }

    /**
     * MediaCodec 输出 flag → 协议 flag：
     * {@code END(4) > KEY_FRAME(1) > 0=FRAME > CODEC_CONFIG(2)=CONFIG}；其余返回
     * {@link #FLAG_IGNORE}（-1）表示丢弃，避免把 {@code BUFFER_FLAG_PARTIAL_FRAME} 之类的
     * 未知 flag 误判成 SPS/PPS 交给解码器。
     */
    public static int flagFor(int bufferFlags) {
        if ((bufferFlags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) return FLAG_END;
        if ((bufferFlags & MediaCodec.BUFFER_FLAG_KEY_FRAME) != 0) return FLAG_KEY_FRAME;
        if (bufferFlags == 0) return FLAG_FRAME;
        if ((bufferFlags & MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) return FLAG_CONFIG;
        return FLAG_IGNORE;
    }

    /**
     * 把 outputFormat 的 {@code csd-0}/{@code csd-1} 按 Annex-B 顺序拼成 CONFIG 数据；
     * 两个都没有时返回 {@code null}。纯函数，供单元测试使用。
     */
    public static byte[] configFromFormat(MediaFormat format) {
        if (format == null) return null;
        ByteBuffer csd0 = byteBufferAt(format, "csd-0");
        ByteBuffer csd1 = byteBufferAt(format, "csd-1");
        if (csd0 == null && csd1 == null) return null;
        int length = (csd0 == null ? 0 : csd0.remaining()) + (csd1 == null ? 0 : csd1.remaining());
        if (length <= 0) return null;
        byte[] data = new byte[length];
        int offset = 0;
        if (csd0 != null) {
            csd0.get(data, offset, csd0.remaining());
            offset += csd0.remaining();
        }
        if (csd1 != null) {
            csd1.get(data, offset, csd1.remaining());
        }
        return data;
    }

    private static ByteBuffer byteBufferAt(MediaFormat format, String key) {
        try {
            return format.getByteBuffer(key);
        } catch (Throwable ignored) {
            return null;
        }
    }

    // ------------------------------------------------------------------ 编码线程

    private void encodeLoop() {
        MediaCodec active;
        synchronized (this) {
            active = codec;
        }
        if (active == null) return;
        MediaCodec.BufferInfo bufferInfo = new MediaCodec.BufferInfo();
        boolean gotFrame = false;
        int emptyPolls = 0;
        try {
            while (running && codec == active) {
                long timeoutUs = gotFrame ? FRAME_TIMEOUT_US : FIRST_FRAME_TIMEOUT_US;
                int index;
                try {
                    index = active.dequeueOutputBuffer(bufferInfo, timeoutUs);
                } catch (IllegalStateException stopped) {
                    if (!running || codec != active) return; // stop() 抢走了 codec
                    throw stopped;
                }
                if (index == MediaCodec.INFO_TRY_AGAIN_LATER) {
                    if (!gotFrame && ++emptyPolls > MAX_EMPTY_POLLS) {
                        handleFatal("no_frames", "Encoder produced no frames");
                        return;
                    }
                    continue;
                }
                emptyPolls = 0;
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    // 只从 getOutputFormat() 暴露 csd 的编码器：在此合成 CONFIG 发出去，
                    // 否则客户端永远拿不到 SPS/PPS（与首个 CONFIG 被丢弃同一种黑屏）。
                    maybeNotifyConfigChange(active);
                    continue;
                }
                boolean endOfStream = (bufferInfo.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0;
                try {
                    if (keyFrameRequested.getAndSet(false)) {
                        Bundle parameters = new Bundle();
                        parameters.putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0);
                        active.setParameters(parameters);
                    }
                    if (index >= 0 && bufferInfo.size > 0) {
                        ByteBuffer output = active.getOutputBuffer(index);
                        if (output != null) {
                            output.position(bufferInfo.offset);
                            output.limit(bufferInfo.offset + bufferInfo.size);
                            byte[] data = new byte[bufferInfo.size];
                            output.get(data);
                            gotFrame = true;
                            framesEncoded.incrementAndGet();
                            int flag = flagFor(bufferInfo.flags);
                            // 未知 flag（FLAG_IGNORE）丢弃整帧，不通知监听方。
                            if (flag != FLAG_IGNORE) {
                                notifyFrame(data, flag, bufferInfo.presentationTimeUs);
                            }
                        }
                    }
                } finally {
                    if (index >= 0) {
                        try {
                            active.releaseOutputBuffer(index, false);
                        } catch (Throwable ignored) {
                        }
                    }
                }
                if (endOfStream) {
                    handleFatal("encoder_eof", "Encoder signalled end of stream");
                    return;
                }
            }
        } catch (Throwable failure) {
            if (running && codec == active) {
                handleFatal("encode_failed", describe(unwrap(failure)));
            }
        }
    }

    /** 编码线程的错误出口：释放资源并回调（回调在监视器之外）。 */
    private void handleFatal(String code, String message) {
        synchronized (this) {
            if (!running && codec == null) return;
            running = false;
            lastError = code + ": " + message;
            releaseResourcesLocked();
        }
        notifyError(code, message);
    }

    /**
     * {@code INFO_OUTPUT_FORMAT_CHANGED}：从新 outputFormat 取 csd-0/csd-1 作为 CONFIG 透传。
     *
     * <p>只在内容与上一次不同时才上报，避免同一份 SPS/PPS 反复触发主控端重配置。
     */
    private void maybeNotifyConfigChange(MediaCodec active) {
        byte[] config;
        try {
            config = configFromFormat(active.getOutputFormat());
        } catch (Throwable ignored) {
            return;
        }
        if (config == null || config.length == 0) return;
        byte[] previous = sentCsd;
        if (previous != null && java.util.Arrays.equals(previous, config)) return;
        sentCsd = config;
        notifyFrame(config, FLAG_CONFIG, 0L);
    }

    /** 必须在持有监视器时调用；释放顺序：codec → surface → display。 */
    private void releaseResourcesLocked() {
        MediaCodec active = codec;
        codec = null;
        sentCsd = null;
        Surface surface = inputSurface;
        inputSurface = null;
        if (active != null) {
            try {
                active.stop();
            } catch (Throwable ignored) {
            }
            try {
                active.release();
            } catch (Throwable ignored) {
            }
        }
        if (surface != null) {
            try {
                surface.release();
            } catch (Throwable ignored) {
            }
        }
        releaseCapture();
    }

    private void notifyFrame(byte[] data, int flag, long ptsUs) {
        Listener target = listener;
        if (target == null) return;
        try {
            target.onVideoFrame(data, flag, ptsUs);
        } catch (Throwable ignored) {
            // 监听方异常不能杀掉编码线程。
        }
    }

    private void notifyError(String code, String message) {
        Listener target = listener;
        if (target == null) return;
        try {
            target.onVideoError(code, message);
        } catch (Throwable ignored) {
        }
    }

    // ------------------------------------------------------------------ 采集

    /** 三级回退建虚拟显示；失败抛出最后一个异常。 */
    private void startCapture(Surface surface, DisplaySnapshot display) throws Exception {
        releaseCapture();
        Rect deviceRect = new Rect(0, 0, deviceWidth, deviceHeight);
        Rect videoRect = new Rect(0, 0, videoWidth, videoHeight);

        Exception level1;
        try {
            Method method = DisplayManager.class.getMethod(
                "createVirtualDisplay", String.class, int.class, int.class, int.class, Surface.class);
            Object created = method.invoke(null, DISPLAY_NAME, videoWidth, videoHeight, 0, surface);
            if (!(created instanceof VirtualDisplay)) {
                throw new IllegalStateException("createVirtualDisplay returned " + created);
            }
            virtualDisplay = (VirtualDisplay) created;
            captureMode = "display_manager";
            return;
        } catch (Throwable failure) {
            level1 = asException(failure);
        }

        Exception level2;
        try {
            Class<?> surfaceControl = Class.forName("android.view.SurfaceControl");
            // Android 12(preview) 起 shell 身份不能再建 secure display。
            boolean secure = Build.VERSION.SDK_INT < Build.VERSION_CODES.R
                || (Build.VERSION.SDK_INT == Build.VERSION_CODES.R && !"S".equals(Build.VERSION.CODENAME));
            IBinder token = (IBinder) surfaceControl
                .getMethod("createDisplay", String.class, boolean.class)
                .invoke(null, DISPLAY_NAME, secure);
            if (token == null) throw new IllegalStateException("createDisplay returned null");
            surfaceControl.getMethod("openTransaction").invoke(null);
            try {
                surfaceControl.getMethod("setDisplaySurface", IBinder.class, Surface.class)
                    .invoke(null, token, surface);
                surfaceControl.getMethod("setDisplayProjection", IBinder.class, int.class, Rect.class, Rect.class)
                    .invoke(null, token, 0, deviceRect, videoRect);
                surfaceControl.getMethod("setDisplayLayerStack", IBinder.class, int.class)
                    .invoke(null, token, display.layerStack);
            } finally {
                try {
                    surfaceControl.getMethod("closeTransaction").invoke(null);
                } catch (Throwable ignored) {
                }
            }
            displayToken = token;
            captureMode = "surface_control";
            return;
        } catch (Throwable failure) {
            level2 = asException(failure);
        }

        Context context = ShellPlatform.instrumentedContext;
        if (context == null) {
            throw new IllegalStateException("No capture path available (no instrumented context): "
                + describe(level1) + " / " + describe(level2));
        }
        DisplayManager manager = (DisplayManager) context.getSystemService(Context.DISPLAY_SERVICE);
        if (manager == null) throw new IllegalStateException("DisplayManager unavailable");
        int densityDpi = display.densityDpi > 0 ? display.densityDpi : DEFAULT_DENSITY_DPI;
        try {
            virtualDisplay = manager.createVirtualDisplay(DISPLAY_NAME, videoWidth, videoHeight, densityDpi,
                surface, DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR);
        } catch (Throwable mirrorFailure) {
            try {
                virtualDisplay = manager.createVirtualDisplay(DISPLAY_NAME, videoWidth, videoHeight, densityDpi,
                    surface, DisplayManager.VIRTUAL_DISPLAY_FLAG_PUBLIC
                        | DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR);
            } catch (Throwable publicFailure) {
                throw new IllegalStateException("All capture paths failed: "
                    + describe(level1) + " / " + describe(level2) + " / " + describe(unwrap(publicFailure)));
            }
        }
        if (virtualDisplay == null) throw new IllegalStateException("AUTO_MIRROR returned null");
        captureMode = "auto_mirror";
    }

    /** 释放虚拟显示（SurfaceControl token 与 VirtualDisplay 互斥存在）。 */
    private void releaseCapture() {
        IBinder token = displayToken;
        displayToken = null;
        if (token != null) {
            try {
                Class.forName("android.view.SurfaceControl")
                    .getMethod("destroyDisplay", IBinder.class)
                    .invoke(null, token);
            } catch (Throwable ignored) {
            }
        }
        VirtualDisplay display = virtualDisplay;
        virtualDisplay = null;
        if (display != null) {
            try {
                display.release();
            } catch (Throwable ignored) {
            }
        }
    }

    /** 设备逻辑尺寸 / 层栈 / DPI：隐藏 IDisplayManager 优先，公开 WindowManager 兜底。 */
    private static DisplaySnapshot readDisplayInfo() {
        try {
            Object binder = Class.forName("android.os.ServiceManager")
                .getMethod("getService", String.class)
                .invoke(null, "display");
            if (binder instanceof IBinder) {
                Object manager = Class.forName("android.hardware.display.IDisplayManager$Stub")
                    .getMethod("asInterface", IBinder.class)
                    .invoke(null, binder);
                Object info = manager.getClass().getMethod("getDisplayInfo", int.class).invoke(manager, 0);
                if (info != null) {
                    Class<?> type = info.getClass();
                    DisplaySnapshot snapshot = new DisplaySnapshot();
                    // logicalWidth/logicalHeight 已含旋转。
                    snapshot.width = intField(type, info, "logicalWidth", 0);
                    snapshot.height = intField(type, info, "logicalHeight", 0);
                    snapshot.layerStack = intField(type, info, "layerStack", 0);
                    snapshot.densityDpi = intField(type, info, "logicalDensityDpi", DEFAULT_DENSITY_DPI);
                    if (snapshot.width > 0 && snapshot.height > 0) return snapshot;
                }
            }
        } catch (Throwable ignored) {
        }
        Context context = ShellPlatform.instrumentedContext;
        if (context != null) {
            try {
                WindowManager windowManager = context.getSystemService(WindowManager.class);
                Display display = windowManager == null ? null : windowManager.getDefaultDisplay();
                if (display != null) {
                    Point size = new Point();
                    display.getSize(size);
                    if (size.x > 0 && size.y > 0) {
                        DisplaySnapshot snapshot = new DisplaySnapshot();
                        snapshot.width = size.x;
                        snapshot.height = size.y;
                        snapshot.densityDpi = context.getResources().getDisplayMetrics().densityDpi;
                        return snapshot;
                    }
                }
            } catch (Throwable ignored) {
            }
        }
        throw new IllegalStateException("Display size unavailable");
    }

    private static int intField(Class<?> type, Object target, String name, int fallback) {
        try {
            return type.getDeclaredField(name).getInt(target);
        } catch (Throwable ignored) {
            return fallback;
        }
    }

    private static final class DisplaySnapshot {
        int width;
        int height;
        int layerStack;
        int densityDpi = DEFAULT_DENSITY_DPI;
    }

    // ------------------------------------------------------------------ 编码器

    /**
     * formatLevel: 2=低延迟全量参数；1=去掉低延迟提示但保留帧率/优先级提示；0=仅基础 H.264 参数。
     */
    private MediaFormat buildFormat(int formatLevel) {
        MediaFormat format = new MediaFormat();
        format.setString(MediaFormat.KEY_MIME, MIME_TYPE);
        format.setInteger(MediaFormat.KEY_BIT_RATE, bitrate);
        format.setInteger(MediaFormat.KEY_FRAME_RATE, frameRate);
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface);
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, I_FRAME_INTERVAL_SECONDS);
        if (formatLevel >= 1) {
            // 低延迟核心：无 B 帧。
            format.setInteger("max-bframes", 0);
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                format.setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED);
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                format.setInteger(MediaFormat.KEY_PRIORITY, 0);
                format.setInteger(MediaFormat.KEY_OPERATING_RATE, frameRate);
            }
            format.setLong(MediaFormat.KEY_REPEAT_PREVIOUS_FRAME_AFTER, REPEAT_PREVIOUS_FRAME_AFTER_US);
        }
        if (formatLevel >= 2) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                format.setInteger(MediaFormat.KEY_LATENCY, 1);
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1);
            }
        }
        format.setInteger(MediaFormat.KEY_WIDTH, videoWidth);
        format.setInteger(MediaFormat.KEY_HEIGHT, videoHeight);
        return format;
    }

    /** 候选顺序：硬件 → 软件 → 软件兜底名字；已剔除 v4l2。 */
    private static List<String> listEncoderCandidates() {
        List<String> hardware = new ArrayList<>();
        List<String> software = new ArrayList<>();
        MediaCodecInfo[] codecs = new MediaCodecList(MediaCodecList.REGULAR_CODECS).getCodecInfos();
        for (MediaCodecInfo info : codecs) {
            if (info == null || !info.isEncoder() || !supportsMime(info, MIME_TYPE)) continue;
            String name = info.getName();
            if (isUnreliableEncoder(name)) continue;
            (isSoftwareEncoder(info, name) ? software : hardware).add(name);
        }
        List<String> candidates = new ArrayList<>(hardware);
        candidates.addAll(software);
        for (String fallback : SOFTWARE_ENCODER_FALLBACKS) {
            if (!candidates.contains(fallback)) candidates.add(fallback);
        }
        return candidates;
    }

    private static boolean supportsMime(MediaCodecInfo info, String mime) {
        String[] types = info.getSupportedTypes();
        if (types == null) return false;
        for (String type : types) {
            if (mime.equalsIgnoreCase(type)) return true;
        }
        return false;
    }

    /** configure/start 成功但永不产帧的编码器。 */
    static boolean isUnreliableEncoder(String name) {
        return name != null && name.toLowerCase().contains(UNRELIABLE_ENCODER_MARKER);
    }

    private static boolean isSoftwareEncoder(MediaCodecInfo info, String name) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                return info.isSoftwareOnly();
            } catch (Throwable ignored) {
            }
        }
        String lower = name.toLowerCase();
        return lower.contains("android") || lower.contains("google") || lower.contains(".sw.");
    }

    /**
     * {@code createInputSurface()} 之前给当前线程准备 Looper。
     *
     * <p>特权进程的主 Looper 通常已由 ActivityThread 建好，此时 {@code prepareMainLooper()}
     * 会抛 "The main Looper has already been prepared."，退化为 {@code Looper.prepare()}。
     */
    private static void prepareLooper() {
        if (Looper.myLooper() != null) return;
        try {
            Looper.prepareMainLooper();
        } catch (Throwable mainAlreadyPrepared) {
            try {
                Looper.prepare();
            } catch (Throwable ignored) {
                // 已有 Looper（竞态）时忽略。
            }
        }
    }

    /**
     * 补充隐藏 API 豁免（{@code Landroid/view/} / {@code Landroid/hardware/}），
     * 供 {@link #startCapture} 的 ①② 级回退使用；失败不影响公开路径 ③。
     */
    private static void applyHiddenApiExemptions() {
        try {
            org.lsposed.hiddenapibypass.HiddenApiBypass.addHiddenApiExemptions(
                "Landroid/view/", "Landroid/hardware/", "Landroid/os/", "Landroid/app/", "Lcom/android/internal/");
        } catch (Throwable ignored) {
        }
    }

    private static void closeCodec(MediaCodec codec) {
        if (codec == null) return;
        try {
            codec.stop();
        } catch (Throwable ignored) {
        }
        try {
            codec.release();
        } catch (Throwable ignored) {
        }
    }

    private static Throwable unwrap(Throwable error) {
        Throwable current = error;
        while (current instanceof InvocationTargetException && current.getCause() != null) {
            current = current.getCause();
        }
        return current;
    }

    private static Exception asException(Throwable error) {
        Throwable current = unwrap(error);
        return current instanceof Exception ? (Exception) current : new IllegalStateException(current);
    }

    private static String describe(Throwable error) {
        if (error == null) return "unknown";
        Throwable root = error;
        while (root.getCause() != null && root.getCause() != root) root = root.getCause();
        String message = root.getMessage();
        return root.getClass().getSimpleName() + (message == null || message.isEmpty() ? "" : ": " + message);
    }
}
