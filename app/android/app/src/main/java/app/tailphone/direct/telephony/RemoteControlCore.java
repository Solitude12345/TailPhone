package app.tailphone.direct.telephony;

import android.app.KeyguardManager;
import android.app.UiAutomation;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Point;
import android.graphics.Rect;
import android.os.ParcelFileDescriptor;
import android.os.PowerManager;
import android.os.SystemClock;
import android.util.Base64;
import android.view.Display;
import android.view.InputDevice;
import android.view.KeyEvent;
import android.view.MotionEvent;
import android.view.WindowManager;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.FileInputStream;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;

/**
 * 远程控制内核：在 `:privileged` Instrumentation 进程内用 {@link UiAutomation} 截屏并注入输入。
 *
 * <p>安全边界（与 {@link StkProfileSwitcher} 同一套 shell 身份）：
 * <ul>
 *   <li>只接受 {@link TelephonyCore} 白名单里已经校验过的 op / 字段；本类再校验一次（纵深防御）。</li>
 *   <li>触摸坐标只接受归一化 0..1，由本类换算成像素；按键只接受固定名称白名单，
 *       不接受 keycode 数字、包名或 Intent。</li>
 *   <li>文本注入只接受可打印 ASCII（0x20..0x7E，且不含 {@code %}），并按 {@code input text}
 *       的规则把空格转义成 {@code %s} 后整体单引号包裹，绝不把主控原始字符串直接拼进 shell。</li>
 *   <li>锁屏 / 灭屏时不截帧，只回 {@code {"locked":true}}。</li>
 * </ul>
 *
 * <p>Android 12 的 {@code takeScreenshot()} 返回 HARDWARE bitmap，既不能直接
 * {@code createScaledBitmap} 也不能直接 {@code compress()}，因此每帧都先画进一张
 * ARGB_8888 软件位图，再压缩 JPEG；两张位图都在 finally 中 {@code recycle()}。
 */
public final class RemoteControlCore {
    private static final int DEFAULT_MAX_WIDTH = 540;
    private static final int MIN_MAX_WIDTH = 240;
    private static final int MAX_MAX_WIDTH = 1080;
    private static final int DEFAULT_QUALITY = 65;
    private static final int MIN_QUALITY = 30;
    private static final int MAX_QUALITY = 90;
    private static final int MAX_TEXT_LENGTH = 512;
    private static final String WAKE_LOCK_TAG = "tailphone:remote-control";

    /** shell `screencap` raw 输出的头长度与像素格式常量（Android 12）。 */
    private static final int SCREENSHOT_HEADER_BYTES = 12;
    private static final int SCREENSHOT_FORMAT_RGBA_8888 = 1;
    /** 兜底解析的尺寸上限，避免异常头导致超大分配。 */
    private static final int MAX_SHELL_DIMENSION = 8192;

    /** 允许的触摸动作。 */
    public static final Set<String> TOUCH_ACTIONS =
        Collections.unmodifiableSet(new HashSet<>(Arrays.asList("down", "move", "up", "cancel")));

    /** 允许注入的按键名称 → KeyEvent keycode。 */
    private static final Map<String, Integer> KEY_CODES;
    /** 按键名称白名单（不含 keycode 数字，主控无法指定任意 keycode）。 */
    public static final Set<String> KEY_NAMES;

    static {
        Map<String, Integer> codes = new HashMap<>();
        codes.put("back", KeyEvent.KEYCODE_BACK);
        codes.put("home", KeyEvent.KEYCODE_HOME);
        codes.put("recents", KeyEvent.KEYCODE_APP_SWITCH);
        codes.put("enter", KeyEvent.KEYCODE_ENTER);
        codes.put("del", KeyEvent.KEYCODE_DEL);
        codes.put("volume_up", KeyEvent.KEYCODE_VOLUME_UP);
        codes.put("volume_down", KeyEvent.KEYCODE_VOLUME_DOWN);
        KEY_CODES = Collections.unmodifiableMap(codes);
        KEY_NAMES = Collections.unmodifiableSet(new HashSet<>(codes.keySet()));
    }

    private final ShellPlatform platform;

    private UiAutomation automation;
    private PowerManager.WakeLock wakeLock;
    private volatile boolean active;
    /** 最近一帧是否走了 shell `screencap` 兜底（诊断用）。 */
    private volatile boolean usedShellScreenshot;
    private boolean touching;
    private long downTime;
    private int lastTouchX;
    private int lastTouchY;
    private volatile int displayWidth;
    private volatile int displayHeight;
    private int maxWidth = DEFAULT_MAX_WIDTH;
    private int quality = DEFAULT_QUALITY;
    private volatile String lastError;
    private volatile long frameCount;

    /**
     * H.264 通路：编码器与 loopback 视频服务端。
     *
     * <p>它们**不在**本类的 synchronized 监视器上工作：编码线程只把帧交给
     * {@link RemoteScreenVideoServer#onVideoFrame}，由服务端自己的写线程发出去，
     * 因此不会与 {@link #input}/{@link #end} 抢锁，也不会拖慢输入注入。
     */
    private RemoteScreenEncoder videoEncoder;
    private RemoteScreenVideoServer videoServer;
    /** null 表示当前会话走 JPEG 路径。 */
    private volatile String videoCodec;
    /**
     * 视频通路自己的锁：MediaCodec/VirtualDisplay 的启停（{@code encoder.start()/stop()}、
     * {@code server.start()/stop()}，内部可能有 join）全部在它下面做，**不占**本类的
     * synchronized 监视器，因此 {@link #input}/{@link #frame} 不会被编码器启停阻塞。
     */
    private final Object videoLock = new Object();
    private static final int VIDEO_BITRATE = 8_000_000;
    private static final int VIDEO_FRAME_RATE = 60;

    RemoteControlCore(ShellPlatform platform) {
        this.platform = platform;
    }

    /** 按键名称 → keycode；未知名称返回 null。纯函数，供单元测试使用。 */
    public static Integer keyCodeFor(String name) {
        return name == null ? null : KEY_CODES.get(name);
    }

    /** 归一化 0..1 → 像素：{@code round(value * (extent - 1))}，越界输入按 0/1 夹取。 */
    public static int pixelFromNormalized(double normalized, int extent) {
        if (extent <= 1) return 0;
        double value = normalized;
        if (Double.isNaN(value)) value = 0;
        if (value < 0d) value = 0d;
        if (value > 1d) value = 1d;
        return (int) Math.round(value * (extent - 1));
    }

    /** 文本是否可安全交给 {@code input text}：可打印 ASCII、非空、长度受限、不含 {@code %}。 */
    public static boolean isValidAsciiText(String text) {
        if (text == null || text.isEmpty() || text.length() > MAX_TEXT_LENGTH) return false;
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c < 0x20 || c > 0x7E || c == '%') return false;
        }
        return true;
    }

    /**
     * 把已通过 {@link #isValidAsciiText} 的文本转成 shell 安全的单个参数：
     * 空格 → {@code %s}（{@code input text} 约定），随后整体单引号包裹，内嵌单引号用
     * {@code '\''} 断开转义。
     */
    public static String escapeInputText(String text) {
        StringBuilder escaped = new StringBuilder(text.length() + 8);
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c == ' ') {
                escaped.append("%s");
            } else if (c == '\'') {
                escaped.append("'\\''");
            } else {
                escaped.append(c);
            }
        }
        return "'" + escaped + "'";
    }

    /**
     * 开始 / 复用一次远程控制会话；重复 begin 幂等。
     *
     * <p>不是 {@code synchronized} 方法：会话状态在嵌套的监视器块里更新，H.264 启停
     * （{@link #startVideo()} 内 {@code encoder.stop()} 会 join 编码线程）在监视器**之外**、
     * {@link #videoLock} 下执行，因此不存在「持锁等 join」的路径，输入注入不会被编码器启停阻塞。
     */
    public JSONObject begin(JSONObject args) {
        synchronized (this) {
            Wire.fields(args, "maxWidth", "quality");
            maxWidth = clamp(intArg(args, "maxWidth", maxWidth), MIN_MAX_WIDTH, MAX_MAX_WIDTH);
            quality = clamp(intArg(args, "quality", quality), MIN_QUALITY, MAX_QUALITY);
            if (ShellPlatform.instrumentedContext == null || ShellPlatform.instrumentation == null) {
                return fail("shell_unavailable", "Shell permission adoption required");
            }
            if (isKeyguardLocked()) {
                lastError = "device_locked";
                return fail("device_locked", "设备已锁屏，禁止远程控制");
            }
            if (!isInteractive()) {
                lastError = "screen_off";
                return fail("screen_off", "屏幕已熄灭，禁止远程控制");
            }
            try {
                UiAutomation uia = automation;
                if (uia == null) {
                    uia = ShellPlatform.instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_USE_ACCESSIBILITY);
                    if (uia == null) throw new IllegalStateException("UiAutomation unavailable");
                    uia.adoptShellPermissionIdentity();
                    automation = uia;
                }
                acquireWakeLock();
                refreshDisplaySize();
                active = true;
                lastError = null;
            } catch (Throwable error) {
                lastError = TelephonyCore.error(error);
                active = false;
                return fail("handler_unavailable", lastError);
            }
        }
        // H.264 编码是尽力而为：起不来就退回 JPEG 拉帧路径，不影响会话本身。
        // 启停放在监视器之外（videoLock 内），避免持锁等编码线程 join 拖慢输入注入。
        startVideo();
        synchronized (this) {
            return videoJson();
        }
    }

    /**
     * 启动 H.264 编码器与 loopback 视频服务端；失败时保持 JPEG 路径（不抛异常）。
     *
     * <p>在 {@link #videoLock} 下执行，**不占**本类的 synchronized 监视器；可从监视器内或监视器外调用。
     */
    private void startVideo() {
        synchronized (videoLock) {
            resetVideo();
            startVideoLocked();
        }
    }

    /** 必须持有 {@link #videoLock}；调用前应已 {@link #resetVideo()}。 */
    private void startVideoLocked() {
        try {
            final RemoteScreenVideoServer server = new RemoteScreenVideoServer(new RemoteScreenVideoServer.Listener() {
                @Override
                public void onVideoError(String code, String message) {
                    lastError = code + ": " + message;
                }
            });
            RemoteScreenEncoder encoder = new RemoteScreenEncoder(
                maxWidth, VIDEO_BITRATE, VIDEO_FRAME_RATE, new RemoteScreenEncoder.Listener() {
                    @Override
                    public void onVideoFrame(byte[] data, int flag, long ptsUs) {
                        server.onVideoFrame(data, flag, ptsUs);
                    }

                    @Override
                    public void onVideoError(String code, String message) {
                        lastError = code + ": " + message;
                    }
                });
            if (!encoder.start()) {
                String reason = encoder.lastError();
                closeQuietly(encoder, server);
                lastError = reason == null ? "h264_unavailable" : reason;
                return;
            }
            int port = server.start(encoder.deviceSize(), encoder.videoSize());
            if (port <= 0) {
                lastError = server.lastError() == null ? "video_server_unavailable" : server.lastError();
                closeQuietly(encoder, server);
                return;
            }
            videoEncoder = encoder;
            videoServer = server;
            videoCodec = "h264";
        } catch (Throwable error) {
            lastError = TelephonyCore.error(error);
        }
    }

    /** 启动失败的局部清理：不触碰可能仍然健康的既有 video* 字段。 */
    private static void closeQuietly(RemoteScreenEncoder encoder, RemoteScreenVideoServer server) {
        if (encoder != null) {
            try {
                encoder.stop();
            } catch (Throwable ignored) {
                // 清理失败不覆盖原始错误。
            }
        }
        if (server != null) {
            try {
                server.stop();
            } catch (Throwable ignored) {
                // 同上。
            }
        }
    }

    /**
     * 停掉 H.264 通路；幂等，任何时刻可调用。
     *
     * <p>{@code encoder.stop()} 会 join 编码线程，因此在 {@link #videoLock} 下执行而不占
     * 本类的 synchronized 监视器：调用方可以持锁调用（引用替换很快），但阻塞部分发生在监视器之外。
     */
    private void stopVideo() {
        synchronized (videoLock) {
            resetVideo();
        }
    }

    /** 只做引用替换与关闭调用；必须持有 {@link #videoLock}。 */
    private void resetVideo() {
        videoCodec = null;
        RemoteScreenVideoServer server = videoServer;
        RemoteScreenEncoder encoder = videoEncoder;
        videoServer = null;
        videoEncoder = null;
        if (server != null) {
            try {
                server.stop();
            } catch (Throwable ignored) {
                // 关闭失败不影响会话收尾。
            }
        }
        if (encoder != null) {
            try {
                encoder.stop();
            } catch (Throwable ignored) {
                // 同上。
            }
        }
    }

    /** 请求编码器立刻产一个关键帧；无视频通路时是 no-op。 */
    public synchronized JSONObject keyframe(JSONObject args) {
        RemoteScreenEncoder encoder = videoEncoder;
        if (encoder == null) return json("ok", true, "running", false);
        encoder.requestKeyFrame();
        return json("ok", true, "running", true);
    }

    /** H.264 通路诊断（不含任何隐私内容）。 */
    public synchronized JSONObject videoStatus(JSONObject args) {
        RemoteScreenEncoder encoder = videoEncoder;
        RemoteScreenVideoServer server = videoServer;
        int[] current = encoder == null ? null : encoder.currentDeviceSize();
        return json(
            "ok", true,
            "codec", videoCodec == null ? "jpeg" : videoCodec,
            "running", encoder != null && encoder.isRunning(),
            "encoder", encoder == null ? "" : encoder.codecName(),
            "capture", encoder == null ? "" : encoder.captureMode(),
            "framesEncoded", encoder == null ? 0 : encoder.framesEncoded(),
            "videoWidth", encoder == null ? 0 : intAt(encoder.videoSize(), 0),
            "videoHeight", encoder == null ? 0 : intAt(encoder.videoSize(), 1),
            "deviceWidth", encoder == null ? 0 : intAt(encoder.deviceSize(), 0),
            "deviceHeight", encoder == null ? 0 : intAt(encoder.deviceSize(), 1),
            // 当前（可能已旋转的）屏幕尺寸：与上面两项不同即表示需要重启编码器。
            "currentWidth", current == null ? 0 : intAt(current, 0),
            "currentHeight", current == null ? 0 : intAt(current, 1),
            "port", server == null ? 0 : server.port(),
            "client", server != null && server.hasClient(),
            "packetsSent", server == null ? 0 : server.packetsSent(),
            "bytesSent", server == null ? 0 : server.bytesSent(),
            "droppedFrames", server == null ? 0 : server.droppedFrames(),
            "lastError", lastError == null ? "" : lastError
        );
    }

    /**
     * 屏幕旋转后重建编码器与视频服务端（VirtualDisplay 尺寸固定，必须重建）。
     * 返回新的 videoPort 与新尺寸；H.264 不可用时 codec 回 jpeg、videoPort 为 0。
     */
    public JSONObject videoRestart(JSONObject args) {
        synchronized (this) {
            Wire.fields(args);
        }
        // 启停必须在监视器之外：见 begin() 的说明。
        startVideo();
        synchronized (this) {
            return videoJson();
        }
    }

    /**
     * 视频通路相关的返回字段（begin / videoRestart 共用）。
     *
     * <p>{@code videoToken} 是 loopback 鉴权凭据（十六进制）；Go 侧连接 127.0.0.1:{@code videoPort}
     * 后必须先原样写出这 16 字节，服务端校验通过才会发 16 字节握手。
     */
    private JSONObject videoJson() {
        return json(
            "ok", true,
            "codec", videoCodec == null ? "jpeg" : videoCodec,
            "videoPort", videoServer != null && videoServer.isRunning() ? videoServer.port() : 0,
            "videoToken", videoServer == null || videoServer.token() == null ? "" : videoServer.token(),
            "videoWidth", videoEncoder != null ? intAt(videoEncoder.videoSize(), 0) : 0,
            "videoHeight", videoEncoder != null ? intAt(videoEncoder.videoSize(), 1) : 0,
            "deviceWidth", videoEncoder != null ? intAt(videoEncoder.deviceSize(), 0) : displayWidth,
            "deviceHeight", videoEncoder != null ? intAt(videoEncoder.deviceSize(), 1) : displayHeight
        );
    }

    private static int intAt(int[] values, int index) {
        return values == null || values.length <= index ? 0 : values[index];
    }

    /** 抓一帧 JPEG。锁屏 / 灭屏回 {@code {"locked":true}}；失败回 {@code screenshot_failed}。 */
    public synchronized JSONObject frame(JSONObject args) {
        Wire.fields(args, "maxWidth", "quality");
        int targetWidth = clamp(intArg(args, "maxWidth", maxWidth), MIN_MAX_WIDTH, MAX_MAX_WIDTH);
        int targetQuality = clamp(intArg(args, "quality", quality), MIN_QUALITY, MAX_QUALITY);
        if (!active) return fail("not_active", "远程控制会话未开始");
        if (isKeyguardLocked() || !isInteractive()) return json("locked", true);

        UiAutomation uia = automation;
        if (uia == null) return fail("handler_unavailable", "UiAutomation unavailable");

        Bitmap hardware = null;
        Bitmap software = null;
        try {
            hardware = takeScreenshot(uia);
            if (hardware == null) {
                // 与 STK 先例一致：临时重新 getUiAutomation(FLAG_DONT_USE_ACCESSIBILITY)+adopt 后重试一次。
                uia = reacquireAutomation();
                hardware = takeScreenshot(uia);
            }
            if (hardware == null) {
                // 最后兜底：shell `screencap` 的 raw RGBA 输出（不需要 SurfaceControl 截图权限，
                // 走的是 adoptShellPermissionIdentity 委托的 shell 子进程）。
                hardware = screenshotViaShell(uia);
                if (hardware != null) {
                    usedShellScreenshot = true;
                }
            }
            if (hardware == null) {
                lastError = "screenshot_failed";
                return fail("screenshot_failed", "takeScreenshot returned null");
            }
            int sourceWidth = hardware.getWidth();
            int sourceHeight = hardware.getHeight();
            if (sourceWidth <= 0 || sourceHeight <= 0) {
                lastError = "screenshot_failed";
                return fail("screenshot_failed", "empty screenshot");
            }
            // 截屏尺寸就是当前旋转下的逻辑显示尺寸，用它做归一化→像素换算最可靠。
            displayWidth = sourceWidth;
            displayHeight = sourceHeight;

            int outWidth = sourceWidth;
            int outHeight = sourceHeight;
            if (sourceWidth > targetWidth) {
                outWidth = targetWidth;
                outHeight = Math.max(1, Math.round(sourceHeight * (targetWidth / (float) sourceWidth)));
            }
            software = Bitmap.createBitmap(outWidth, outHeight, Bitmap.Config.ARGB_8888);
            Canvas canvas = new Canvas(software);
            Paint paint = new Paint(Paint.FILTER_BITMAP_FLAG | Paint.DITHER_FLAG);
            canvas.drawBitmap(hardware, null, new Rect(0, 0, outWidth, outHeight), paint);

            ByteArrayOutputStream bytes = new ByteArrayOutputStream(Math.max(16384, outWidth * outHeight / 6));
            if (!software.compress(Bitmap.CompressFormat.JPEG, targetQuality, bytes)) {
                lastError = "screenshot_failed";
                return fail("screenshot_failed", "JPEG compression failed");
            }
            frameCount++;
            lastError = null;
            return json(
                "jpeg", Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP),
                "width", outWidth,
                "height", outHeight,
                "rotation", rotationDegrees(),
                "ts", System.currentTimeMillis()
            );
        } catch (Throwable error) {
            lastError = TelephonyCore.error(error);
            return fail("screenshot_failed", lastError);
        } finally {
            if (software != null) software.recycle();
            if (hardware != null) hardware.recycle();
        }
    }

    /** 注入一次触摸 / 按键 / 文本。 */
    public synchronized JSONObject input(JSONObject args) {
        Wire.fields(args, "kind", "action", "x", "y", "id", "key", "text");
        if (!active) return fail("not_active", "远程控制会话未开始");
        if (isKeyguardLocked() || !isInteractive()) return json("locked", true);
        try {
            String kind = Wire.string(args, "kind");
            if ("touch".equals(kind)) return touch(args);
            if ("key".equals(kind)) return key(args);
            if ("text".equals(kind)) return text(args);
            return fail("invalid_arguments", "Unsupported input kind");
        } catch (Throwable error) {
            lastError = TelephonyCore.error(error);
            return fail("inject_failed", lastError);
        }
    }

    private JSONObject touch(JSONObject args) throws Exception {
        String action = Wire.string(args, "action");
        if (!TOUCH_ACTIONS.contains(action)) return fail("invalid_arguments", "Invalid touch action");
        double nx = unit(args, "x");
        double ny = unit(args, "y");
        int id = intArg(args, "id", 0);
        if (id != 0) return fail("unsupported_pointer", "MVP 只支持 pointer id 0");

        int width = displayWidth > 0 ? displayWidth : 1;
        int height = displayHeight > 0 ? displayHeight : 1;
        int px = pixelFromNormalized(nx, width);
        int py = pixelFromNormalized(ny, height);
        long now = SystemClock.uptimeMillis();
        int motionAction;
        if ("down".equals(action)) {
            if (touching) sendCancel();
            downTime = now;
            touching = true;
            motionAction = MotionEvent.ACTION_DOWN;
        } else if ("move".equals(action)) {
            if (!touching) {
                // 主控丢帧时补一个 DOWN，避免 MOVE 被系统丢弃。
                downTime = now;
                touching = true;
                motionAction = MotionEvent.ACTION_DOWN;
            } else {
                motionAction = MotionEvent.ACTION_MOVE;
            }
        } else if ("up".equals(action)) {
            if (!touching) return json("ok", true, "ignored", true);
            motionAction = MotionEvent.ACTION_UP;
            touching = false;
        } else {
            if (!touching) return json("ok", true, "ignored", true);
            motionAction = MotionEvent.ACTION_CANCEL;
            touching = false;
        }
        lastTouchX = px;
        lastTouchY = py;
        injectMotion(motionAction, px, py, now);
        return json("ok", true, "action", action, "x", px, "y", py);
    }

    private JSONObject key(JSONObject args) throws Exception {
        String name = Wire.string(args, "key");
        Integer code = keyCodeFor(name);
        if (code == null) return fail("invalid_arguments", "Unsupported key");
        injectKey(KeyEvent.ACTION_DOWN, code);
        injectKey(KeyEvent.ACTION_UP, code);
        return json("ok", true, "key", name);
    }

    private JSONObject text(JSONObject args) throws Exception {
        String value = Wire.string(args, "text");
        if (!isValidAsciiText(value)) {
            return fail("text_unsupported", "仅支持可打印 ASCII（0x20..0x7E，不含 %）");
        }
        UiAutomation uia = automation;
        if (uia == null) return fail("handler_unavailable", "UiAutomation unavailable");
        String command = "input text " + escapeInputText(value);
        try {
            drainShell(uia, command);
        } catch (Throwable first) {
            lastError = TelephonyCore.error(first);
            try {
                drainShell(reacquireAutomation(), command);
            } catch (Throwable second) {
                lastError = TelephonyCore.error(second);
                return fail("inject_failed", lastError);
            }
        }
        return json("ok", true, "length", value.length());
    }

    /** 结束会话；幂等。视频启停由 {@link #reset()} 在监视器之外完成。 */
    public JSONObject end(JSONObject args) {
        Wire.fields(args);
        reset();
        return json("active", false);
    }

    /**
     * 释放 wake lock、补 ACTION_CANCEL、清引用。由 {@code remote_end}、{@code TelephonyCore.disconnect()}
     * 与 {@code stopAudio()} 调用；重复调用幂等。
     *
     * <p>这里**不**调用 {@code dropShellPermissionIdentity()}：我们复用的一直是 HostInstrumentation
     * 建立的 baseline（FLAG_DONT_USE_ACCESSIBILITY）实例，drop 会把整个特权进程的 shell 身份一起丢掉。
     *
     * <p>不是 {@code synchronized} 方法：状态清理在嵌套的监视器块里完成，随后 H.264 通路的
     * 启停（{@code encoder.stop()} 会 join 编码线程）在监视器**之外**执行，避免持锁等 join。
     */
    public void reset() {
        synchronized (this) {
            active = false;
            sendCancel();
            releaseWakeLock();
            automation = null;
        }
        // 监视器之外：stopVideo() 内部 encoder.stop() 会 join 编码线程。
        stopVideo();
    }

    /** 诊断 JSON（不含画面/输入内容）。 */
    public synchronized JSONObject status() {
        return json(
            "active", active,
            "locked", isKeyguardLocked(),
            "interactive", isInteractive(),
            "mode", "uiautomation",
            "lastError", lastError,
            "frames", frameCount,
            "shellScreenshot", usedShellScreenshot,
            "videoCodec", videoCodec == null ? "jpeg" : videoCodec,
            "videoFrames", videoEncoder == null ? 0 : videoEncoder.framesEncoded(),
            "videoPort", videoServer == null ? 0 : videoServer.port(),
            "touching", touching,
            "width", displayWidth,
            "height", displayHeight,
            "maxWidth", maxWidth,
            "quality", quality
        );
    }

    // ------------------------------------------------------------------ internals

    private interface Injector {
        void inject(UiAutomation automation);
    }

    private void injectMotion(int action, int x, int y, long eventTime) {
        final long down = downTime;
        injectWithRetry(uia -> {
            MotionEvent event = MotionEvent.obtain(down, eventTime, action, x, y, 0);
            try {
                event.setSource(InputDevice.SOURCE_TOUCHSCREEN);
                uia.injectInputEvent(event, false);
            } finally {
                event.recycle();
            }
        });
    }

    private void injectKey(int action, int keyCode) {
        injectWithRetry(uia -> {
            long now = SystemClock.uptimeMillis();
            // KeyEvent 没有公开的 recycle()（InputEvent.recycle 是 hidden API），且不走对象池，无需回收。
            KeyEvent event = new KeyEvent(now, now, action, keyCode, 0);
            event.setSource(InputDevice.SOURCE_KEYBOARD);
            uia.injectInputEvent(event, false);
        });
    }

    /**
     * 注入失败（IllegalStateException 等）时，按 STK 先例临时
     * {@code getUiAutomation(FLAG_DONT_USE_ACCESSIBILITY)} + adopt 后重试一次；
     * 再失败就把异常抛给上层（上层会返回错误码并停会话）。
     */
    private void injectWithRetry(Injector injector) {
        UiAutomation uia = automation;
        if (uia == null) throw new IllegalStateException("UiAutomation unavailable");
        try {
            injector.inject(uia);
            return;
        } catch (Throwable first) {
            lastError = TelephonyCore.error(first);
        }
        injector.inject(reacquireAutomation());
    }

    private void sendCancel() {
        if (!touching) return;
        touching = false;
        try {
            injectMotion(MotionEvent.ACTION_CANCEL, lastTouchX, lastTouchY, SystemClock.uptimeMillis());
        } catch (Throwable error) {
            lastError = TelephonyCore.error(error);
        }
    }

    private UiAutomation reacquireAutomation() {
        if (ShellPlatform.instrumentation == null) throw new IllegalStateException("Privileged Instrumentation unavailable");
        UiAutomation uia = ShellPlatform.instrumentation.getUiAutomation(UiAutomation.FLAG_DONT_USE_ACCESSIBILITY);
        if (uia == null) throw new IllegalStateException("UiAutomation unavailable");
        uia.adoptShellPermissionIdentity();
        automation = uia;
        return uia;
    }

    private static Bitmap takeScreenshot(UiAutomation uia) {
        try {
            return uia.takeScreenshot();
        } catch (Throwable ignored) {
            return null;
        }
    }

    /**
     * {@code UiAutomation.takeScreenshot()} 不可用时的兜底：执行 shell {@code screencap}，
     * 解析其 raw 输出（12 字节小端头：width、height、format=1 RGBA_8888，随后逐像素
     * R,G,B,A 字节）并转成 ARGB_8888 Bitmap。
     *
     * <p>与 {@link #drainShell} 走同一条 {@code executeShellCommand} 通道：子进程以本应用
     * UID 运行，但系统按 shell 委托放行（与 STK 切卡同一套机制）。任何解析异常都返回
     * {@code null}，由调用方继续按截图失败处理，不会抛到上层。
     */
    private static Bitmap screenshotViaShell(UiAutomation uia) {
        if (uia == null) return null;
        try (ParcelFileDescriptor descriptor = uia.executeShellCommand("screencap")) {
            if (descriptor == null) return null;
            try (FileInputStream input = new FileInputStream(descriptor.getFileDescriptor())) {
                byte[] header = readExact(input, SCREENSHOT_HEADER_BYTES);
                if (header == null) return null;
                int width = readIntLe(header, 0);
                int height = readIntLe(header, 4);
                int format = readIntLe(header, 8);
                if (width <= 0 || height <= 0 || width > MAX_SHELL_DIMENSION || height > MAX_SHELL_DIMENSION) {
                    return null;
                }
                // 只支持 RGBA_8888（format=1）；其它像素格式不做猜测。
                if (format != SCREENSHOT_FORMAT_RGBA_8888) return null;
                byte[] rgba = readExact(input, width * height * 4);
                if (rgba == null) return null;
                int[] argb = screencapRgbaToArgb(rgba, width, height);
                return Bitmap.createBitmap(argb, width, height, Bitmap.Config.ARGB_8888);
            }
        } catch (Throwable ignored) {
            return null;
        }
    }

    /**
     * shell `screencap` raw 像素（逐像素 R,G,B,A 字节）→ Android ARGB_8888 int 数组。
     * 单独抽出来是为了能对通道顺序做 JVM 单测（这里最容易出现红蓝互换的错误）。
     */
    static int[] screencapRgbaToArgb(byte[] rgba, int width, int height) {
        int[] argb = new int[width * height];
        for (int i = 0; i < argb.length; i++) {
            int offset = i * 4;
            int r = rgba[offset] & 0xFF;
            int g = rgba[offset + 1] & 0xFF;
            int b = rgba[offset + 2] & 0xFF;
            int a = rgba[offset + 3] & 0xFF;
            argb[i] = (a << 24) | (r << 16) | (g << 8) | b;
        }
        return argb;
    }

    /** 读满 {@code length} 字节；不足（EOF）返回 null。 */
    static byte[] readExact(java.io.InputStream input, int length) throws Exception {
        byte[] buffer = new byte[length];
        return readInto(input, buffer) ? buffer : null;
    }

    /** 把 {@code buffer} 填满；不足返回 false。 */
    static boolean readInto(java.io.InputStream input, byte[] buffer) throws Exception {
        int offset = 0;
        while (offset < buffer.length) {
            int read = input.read(buffer, offset, buffer.length - offset);
            if (read <= 0) return false;
            offset += read;
        }
        return true;
    }

    static int readIntLe(byte[] buffer, int offset) {
        return (buffer[offset] & 0xFF)
            | ((buffer[offset + 1] & 0xFF) << 8)
            | ((buffer[offset + 2] & 0xFF) << 16)
            | ((buffer[offset + 3] & 0xFF) << 24);
    }

    private static void drainShell(UiAutomation uia, String command) throws Exception {
        try (ParcelFileDescriptor descriptor = uia.executeShellCommand(command)) {
            if (descriptor == null) return;
            try (FileInputStream input = new FileInputStream(descriptor.getFileDescriptor())) {
                byte[] buffer = new byte[256];
                while (input.read(buffer) > 0) {
                    // drain
                }
            }
        }
    }

    private void acquireWakeLock() {
        try {
            PowerManager.WakeLock existing = wakeLock;
            if (existing != null && existing.isHeld()) return;
            PowerManager manager = platform.context.getSystemService(PowerManager.class);
            if (manager == null) return;
            @SuppressWarnings("deprecation")
            PowerManager.WakeLock lock = manager.newWakeLock(PowerManager.SCREEN_DIM_WAKE_LOCK, WAKE_LOCK_TAG);
            lock.setReferenceCounted(false);
            lock.acquire();
            wakeLock = lock;
        } catch (Throwable error) {
            lastError = TelephonyCore.error(error);
        }
    }

    private void releaseWakeLock() {
        PowerManager.WakeLock lock = wakeLock;
        wakeLock = null;
        if (lock == null) return;
        try {
            if (lock.isHeld()) lock.release();
        } catch (Throwable ignored) {
            // 进程退出/权限变化时系统已代释放。
        }
    }

    private void refreshDisplaySize() {
        try {
            WindowManager manager = platform.context.getSystemService(WindowManager.class);
            Display display = manager == null ? null : manager.getDefaultDisplay();
            if (display == null) return;
            Point size = new Point();
            display.getSize(size);
            if (size.x > 0 && size.y > 0) {
                displayWidth = size.x;
                displayHeight = size.y;
            }
        } catch (Throwable ignored) {
            // 下一帧的 takeScreenshot 尺寸会覆盖这里。
        }
    }

    private int rotationDegrees() {
        try {
            WindowManager manager = platform.context.getSystemService(WindowManager.class);
            Display display = manager == null ? null : manager.getDefaultDisplay();
            if (display == null) return 0;
            switch (display.getRotation()) {
                case android.view.Surface.ROTATION_90: return 90;
                case android.view.Surface.ROTATION_180: return 180;
                case android.view.Surface.ROTATION_270: return 270;
                default: return 0;
            }
        } catch (Throwable ignored) {
            return 0;
        }
    }

    private boolean isKeyguardLocked() {
        try {
            KeyguardManager manager = platform.context.getSystemService(KeyguardManager.class);
            return manager != null && manager.isKeyguardLocked();
        } catch (Throwable ignored) {
            return false;
        }
    }

    private boolean isInteractive() {
        try {
            PowerManager manager = platform.context.getSystemService(PowerManager.class);
            return manager == null || manager.isInteractive();
        } catch (Throwable ignored) {
            return true;
        }
    }

    private static int intArg(JSONObject args, String key, int fallback) {
        if (!args.has(key) || args.isNull(key)) return fallback;
        Object raw = args.opt(key);
        if (!(raw instanceof Number)) throw new IllegalArgumentException("Invalid " + key);
        return ((Number) raw).intValue();
    }

    private static double unit(JSONObject args, String key) {
        Object raw = args.opt(key);
        if (!(raw instanceof Number)) throw new IllegalArgumentException(key + " must be a number");
        double value = ((Number) raw).doubleValue();
        if (Double.isNaN(value) || value < 0d || value > 1d) throw new IllegalArgumentException("Invalid " + key);
        return value;
    }

    private static int clamp(int value, int min, int max) {
        return value < min ? min : (value > max ? max : value);
    }

    private static JSONObject json(Object... pairs) {
        return TelephonyCore.json(pairs);
    }

    private static JSONObject fail(String code, String message) {
        return TelephonyCore.json("error", code, "message", message);
    }
}
