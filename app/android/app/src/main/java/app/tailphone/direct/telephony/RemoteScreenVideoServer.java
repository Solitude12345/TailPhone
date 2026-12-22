package app.tailphone.direct.telephony;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayDeque;
import java.util.concurrent.atomic.AtomicLong;

/**
 * 特权进程内的 loopback 视频服务端。
 *
 * <p>只监听 {@code 127.0.0.1}：默认 {@code 17007}，被占用时依次尝试 {@code 17008/17009/17010}，
 * 实际端口由 {@link #start} 返回并需要经 {@code remote_begin} 的 {@code videoPort} 字段告知应用进程。
 * 同一时刻只服务**一个**客户端；客户端断开后可以再接受下一个（主控重连），{@link #stop()} 结束监听。
 *
 * <p>字节布局（全部大端）：
 * <pre>
 *   token   16B : 客户端连接后**先发**的 16 字节随机凭据（见 {@link #token()}）
 *   握手 16B : [deviceWidth:4][deviceHeight:4][videoWidth:4][videoHeight:4]
 *   视频包   : [size:4 = 10 + N][type:1 = 1][flag:1][ptsUs:8][data:N]
 * </pre>
 * 单包上限 {@link #MAX_PACKET_BYTES}（4 MiB），超限即断开该客户端。
 *
 * <p>鉴权：{@link #start} 时生成 16 字节随机 token（{@link #token()} 返回十六进制），
 * accept 之后先读 16 字节凭据（{@link #TOKEN_READ_TIMEOUT_MS} 超时），不匹配或超时立即关闭，
 * 不发送握手、不计为已连接。loopback 端口因此不再对本机任意应用开放。
 *
 * <p>接线方式（由 HostInstrumentation / RemoteControlCore 侧完成）：
 * <pre>
 *   RemoteScreenEncoder encoder = new RemoteScreenEncoder(maxWidth, bitrate, fps,
 *       new RemoteScreenEncoder.Listener() {
 *           public void onVideoFrame(byte[] data, int flag, long ptsUs) { server.onVideoFrame(data, flag, ptsUs); }
 *           public void onVideoError(String code, String message) { ... }
 *       });
 *   RemoteScreenVideoServer server = new RemoteScreenVideoServer(listener);
 *   encoder.start();
 *   int port = server.start(encoder.deviceSize(), encoder.videoSize());
 * </pre>
 *
 * <p>CONFIG（SPS/PPS）补发策略：服务端缓存最近一次 CONFIG，新客户端通过鉴权后先补发一次，
 * 并且**在每一个 KEY_FRAME 之前再补发一次**——主控端的平台视图可能比首个 CONFIG 晚建好
 * （包被静默丢弃），重发几十字节即可保证任何时刻接入或重建的解码器都能立刻配置成功。
 * 同时通过 {@link Listener#onClientConnected()} 通知接线方，可在此调用
 * {@code encoder.requestKeyFrame()} 让客户端尽快拿到关键帧。
 */
public final class RemoteScreenVideoServer {

    /** 服务端事件回调；默认空实现，接线方按需覆盖。 */
    public interface Listener {
        /** 服务端错误（绑定失败 / 客户端 IO 失败 / 包超限）。 */
        default void onVideoError(String code, String message) {
        }

        /** 一个客户端已完成握手并进入推流状态。 */
        default void onClientConnected() {
        }

        /** 客户端断开（或包超限被断开）。 */
        default void onClientDisconnected() {
        }
    }

    /** 默认端口。 */
    public static final int DEFAULT_PORT = 17007;
    /** 端口回退上限：17007 → 17010。 */
    public static final int MAX_PORT = 17010;
    /** 握手长度（4 个大端 int32）。 */
    public static final int HANDSHAKE_BYTES = 16;
    /** loopback 鉴权 token 长度（16 字节随机）。 */
    public static final int TOKEN_BYTES = 16;
    /** 读客户端 token 的超时：超时即关闭，不计为已连接。 */
    public static final int TOKEN_READ_TIMEOUT_MS = 2_000;
    /** 视频包内层头长度：type(1) + flag(1) + ptsUs(8)。 */
    public static final int VIDEO_HEADER_BYTES = 10;
    /** 视频包前缀长度：size(4) + 内层头(10)。 */
    public static final int PACKET_PREFIX_BYTES = 4 + VIDEO_HEADER_BYTES;
    /** 单包上限 4 MiB；超限即断开。 */
    public static final int MAX_PACKET_BYTES = 4 * 1024 * 1024;
    /** 协议类型码：VIDEO。 */
    public static final int TYPE_VIDEO = 1;

    private static final String LOOPBACK_HOST = "127.0.0.1";
    private static final char[] HEX_DIGITS = "0123456789abcdef".toCharArray();
    private static final int MAX_QUEUE = 8;
    private static final long WRITE_POLL_MS = 200L;
    private static final long ACCEPT_RETRY_MS = 200L;
    private static final long JOIN_TIMEOUT_MS = 2_000L;
    /** 空闲时用一次带超时的 read 探测客户端是否已断开（FIN/EOF）。 */
    private static final int IDLE_READ_TIMEOUT_MS = 200;

    private final int preferredPort;
    private final Listener listener;
    private final Object queueLock = new Object();
    private final ArrayDeque<Frame> queue = new ArrayDeque<>();
    private final AtomicLong packetsSent = new AtomicLong();
    private final AtomicLong bytesSent = new AtomicLong();
    private final AtomicLong droppedFrames = new AtomicLong();

    private volatile boolean running;
    private volatile String lastError;
    private volatile Socket client;
    /** 最近一次 CONFIG 的原始 Annex-B 数据（SPS/PPS）与 pts，供新客户端与每个 KEY_FRAME 前补发。 */
    private volatile byte[] cachedConfigData;
    private volatile long cachedConfigPtsUs;
    /** 当前会话的 loopback 鉴权 token（16 字节随机），由 {@link #start} 生成。 */
    private byte[] token;
    private final SecureRandom tokenRandom = new SecureRandom();

    private ServerSocket serverSocket;
    private Thread acceptThread;
    private int boundPort;
    private int deviceWidth;
    private int deviceHeight;
    private int videoWidth;
    private int videoHeight;

    public RemoteScreenVideoServer(Listener listener) {
        this(DEFAULT_PORT, listener);
    }

    public RemoteScreenVideoServer(int preferredPort, Listener listener) {
        this.preferredPort = preferredPort > 0 && preferredPort <= 65535 ? preferredPort : DEFAULT_PORT;
        this.listener = listener;
    }

    /**
     * 绑定 loopback 端口并开始接受一个客户端。
     *
     * @param deviceSize {@code {deviceWidth, deviceHeight}}（握手字段 1/2）
     * @param videoSize  {@code {videoWidth, videoHeight}}（握手字段 3/4）
     * @return 实际绑定端口；失败返回 -1（原因见 {@link #lastError()}）
     */
    public int start(int[] deviceSize, int[] videoSize) {
        String error = null;
        synchronized (this) {
            if (running) return boundPort;
            lastError = null;
            token = newToken();
            deviceWidth = value(deviceSize, 0);
            deviceHeight = value(deviceSize, 1);
            videoWidth = value(videoSize, 0);
            videoHeight = value(videoSize, 1);
            try {
                serverSocket = bind();
                boundPort = serverSocket.getLocalPort();
                running = true;
                acceptThread = new Thread(this::acceptLoop, "tailphone-video-server");
                acceptThread.setDaemon(true);
                acceptThread.start();
                return boundPort;
            } catch (Throwable failure) {
                error = describe(failure);
                running = false;
                acceptThread = null;
                closeQuietly(serverSocket);
                serverSocket = null;
                boundPort = 0;
            }
        }
        report("bind_failed", error);
        return -1;
    }

    /** 关闭监听与当前客户端；幂等，可从任意线程调用。 */
    public void stop() {
        Thread thread;
        ServerSocket server;
        Socket socket;
        synchronized (this) {
            if (!running && acceptThread == null && serverSocket == null && client == null) return;
            running = false;
            thread = acceptThread;
            acceptThread = null;
            server = serverSocket;
            serverSocket = null;
            socket = client;
            client = null;
        }
        // 先关 socket 让阻塞中的 accept()/write() 抛错退出，再 join（join 在监视器之外）。
        closeQuietly(server);
        closeQuietly(socket);
        synchronized (queueLock) {
            queue.clear();
            queueLock.notifyAll();
        }
        if (thread != null && thread != Thread.currentThread()) {
            thread.interrupt();
            try {
                thread.join(JOIN_TIMEOUT_MS);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
        }
    }

    /**
     * 编码线程回调用：把一帧写入发送队列。
     *
     * <p>无客户端时直接丢弃（只缓存 CONFIG 供新客户端与每个关键帧前补发）；队列满时丢最旧的一帧。
     * 超过 {@link #MAX_PACKET_BYTES} 的包会断开当前客户端。未知 flag（{@code < 0}）直接忽略。
     */
    public void onVideoFrame(byte[] data, int flag, long ptsUs) {
        if (data == null || data.length == 0) return;
        if (flag < 0) return; // 未知/不可映射的 flag：丢弃，绝不当作 CONFIG。
        if (data.length + VIDEO_HEADER_BYTES > MAX_PACKET_BYTES) {
            report("packet_too_large", "Video packet " + data.length + " bytes exceeds limit");
            closeQuietly(client);
            return;
        }
        if (flag == RemoteScreenEncoder.FLAG_CONFIG) {
            // 只缓存原始数据：补发时按现场重编码，与 pts 无关。
            cachedConfigData = data.clone();
            cachedConfigPtsUs = ptsUs;
        }
        if (!running || client == null) return;
        synchronized (queueLock) {
            if (queue.size() >= MAX_QUEUE) {
                queue.pollFirst();
                droppedFrames.incrementAndGet();
            }
            queue.addLast(new Frame(data, flag, ptsUs));
            queueLock.notifyAll();
        }
    }

    /** 实际绑定端口；未启动时为 0。 */
    public int port() {
        return boundPort;
    }

    /**
     * 当前会话的 loopback 鉴权 token（十六进制，32 字符）；未启动时为 {@code null}。
     *
     * <p>客户端连接后必须先原样写出这 16 字节，服务端校验通过才会发送 16 字节握手。
     */
    public String token() {
        synchronized (this) {
            return token == null ? null : toHex(token);
        }
    }

    /** 是否正在监听。 */
    public boolean isRunning() {
        return running;
    }

    /** 当前是否有已握手的客户端。 */
    public boolean hasClient() {
        return client != null;
    }

    /** 最近一次失败原因 {@code code: message}；成功后为 null。 */
    public String lastError() {
        return lastError;
    }

    /** 已写出的包数（含补发的 CONFIG，诊断用）。 */
    public long packetsSent() {
        return packetsSent.get();
    }

    /** 已写出的字节数（诊断用）。 */
    public long bytesSent() {
        return bytesSent.get();
    }

    /** 因队列满被丢弃的帧数（诊断用）。 */
    public long droppedFrames() {
        return droppedFrames.get();
    }

    // ------------------------------------------------------------------ 纯逻辑（可单测）

    /** 16 字节握手：4 个大端 int32。 */
    public static byte[] encodeHandshake(int deviceWidth, int deviceHeight, int videoWidth, int videoHeight) {
        ByteBuffer buffer = ByteBuffer.allocate(HANDSHAKE_BYTES).order(ByteOrder.BIG_ENDIAN);
        buffer.putInt(deviceWidth);
        buffer.putInt(deviceHeight);
        buffer.putInt(videoWidth);
        buffer.putInt(videoHeight);
        return buffer.array();
    }

    /** 视频包：{@code [size:4 = 10+N][type:1 = 1][flag:1][ptsUs:8][data:N]}，全大端。 */
    public static byte[] encodePacket(byte[] data, int flag, long ptsUs) {
        int length = data == null ? 0 : data.length;
        ByteBuffer buffer = ByteBuffer.allocate(PACKET_PREFIX_BYTES + length).order(ByteOrder.BIG_ENDIAN);
        buffer.putInt(VIDEO_HEADER_BYTES + length);
        buffer.put((byte) TYPE_VIDEO);
        buffer.put((byte) flag);
        buffer.putLong(ptsUs);
        if (length > 0) buffer.put(data);
        return buffer.array();
    }

    /** 16 字节 → 32 个小写十六进制字符；{@code null} 返回 {@code null}。 */
    public static String toHex(byte[] bytes) {
        if (bytes == null) return null;
        char[] hex = new char[bytes.length * 2];
        for (int i = 0; i < bytes.length; i++) {
            int value = bytes[i] & 0xFF;
            hex[i * 2] = HEX_DIGITS[value >>> 4];
            hex[i * 2 + 1] = HEX_DIGITS[value & 0x0F];
        }
        return new String(hex);
    }

    // ------------------------------------------------------------------ 内部

    private ServerSocket bind() throws IOException {
        IOException last = null;
        int lastCandidate = Math.max(preferredPort, MAX_PORT);
        for (int candidate = preferredPort; candidate <= lastCandidate; candidate++) {
            try {
                ServerSocket socket = new ServerSocket();
                socket.setReuseAddress(true);
                socket.bind(new InetSocketAddress(LOOPBACK_HOST, candidate), 1);
                return socket;
            } catch (IOException failure) {
                last = failure;
            }
        }
        throw last != null ? last : new IOException("No loopback port available");
    }

    private void acceptLoop() {
        while (true) {
            ServerSocket server;
            synchronized (this) {
                if (!running) return;
                server = serverSocket;
            }
            if (server == null) return;
            Socket socket;
            try {
                socket = server.accept();
            } catch (IOException failure) {
                if (!running) return;
                report("accept_failed", describe(failure));
                sleepQuietly(ACCEPT_RETRY_MS);
                continue;
            }
            boolean announced = false;
            try {
                socket.setTcpNoDelay(true);
                socket.setSoTimeout(IDLE_READ_TIMEOUT_MS);
                InputStream input = socket.getInputStream();
                OutputStream output = socket.getOutputStream();
                // 鉴权优先：先读 16 字节 token，不匹配/超时直接关闭（不发握手、不计为已连接）。
                if (!authenticate(socket, input)) {
                    continue;
                }
                socket.setSoTimeout(IDLE_READ_TIMEOUT_MS);
                output.write(encodeHandshake(deviceWidth, deviceHeight, videoWidth, videoHeight));
                output.flush();
                client = socket;
                announced = true;
                notifyConnected();
                writeLoop(socket, input, output);
            } catch (Throwable failure) {
                if (running) report("client_failed", describe(failure));
            } finally {
                synchronized (this) {
                    if (client == socket) client = null;
                }
                closeQuietly(socket);
                if (announced) notifyDisconnected();
            }
        }
    }

    private void writeLoop(Socket socket, InputStream input, OutputStream output)
            throws IOException, InterruptedException {
        // 新客户端先补发最近一次 CONFIG（SPS/PPS），避免解码器缺 csd。
        // configSent 随后控制「每个 KEY_FRAME 之前再补发一次」。
        byte[] config = cachedConfigData;
        long configPtsUs = cachedConfigPtsUs;
        boolean configSent = config != null;
        if (configSent) {
            byte[] packet = encodePacket(config, RemoteScreenEncoder.FLAG_CONFIG, configPtsUs);
            output.write(packet);
            output.flush();
            packetsSent.incrementAndGet();
            bytesSent.addAndGet(packet.length);
        }
        while (running && client == socket) {
            Frame frame = poll(WRITE_POLL_MS);
            if (frame == null) {
                // 空闲时探测对端：主控断开（FIN）或 RST 必须立刻释放，否则重连会被挡在 accept 之外。
                if (isClientGone(input)) return;
                continue;
            }
            byte[] packet = encodePacket(frame.data, frame.flag, frame.ptsUs);
            if (frame.flag == RemoteScreenEncoder.FLAG_KEY_FRAME && !configSent) {
                // 关键帧之前补发缓存的 CONFIG：新接入或重建的解码器必须能立刻拿到 csd。
                byte[] pending = cachedConfigData;
                if (pending != null) {
                    byte[] configPacket = encodePacket(pending, RemoteScreenEncoder.FLAG_CONFIG, cachedConfigPtsUs);
                    output.write(configPacket);
                    output.flush();
                    packetsSent.incrementAndGet();
                    bytesSent.addAndGet(configPacket.length);
                    configSent = true;
                }
            }
            output.write(packet);
            output.flush();
            if (frame.flag == RemoteScreenEncoder.FLAG_CONFIG) configSent = true;
            packetsSent.incrementAndGet();
            bytesSent.addAndGet(packet.length);
        }
    }

    /**
     * 读 16 字节 token 并做定时安全比较。
     *
     * <p>通过则返回 true（socket 超时由调用方重置）；不匹配、超时、EOF 或任何 IO 错误都返回
     * false，由调用方关闭连接。
     */
    private boolean authenticate(Socket socket, InputStream input) {
        byte[] expected;
        synchronized (this) {
            expected = token;
        }
        if (expected == null) return false;
        byte[] actual = new byte[TOKEN_BYTES];
        try {
            socket.setSoTimeout(TOKEN_READ_TIMEOUT_MS);
            int read = 0;
            while (read < TOKEN_BYTES) {
                int count = input.read(actual, read, TOKEN_BYTES - read);
                if (count < 0) return false;
                read += count;
            }
        } catch (IOException invalid) {
            return false;
        }
        return MessageDigest.isEqual(expected, actual);
    }

    /** 生成 16 字节随机 token。 */
    private byte[] newToken() {
        byte[] generated = new byte[TOKEN_BYTES];
        tokenRandom.nextBytes(generated);
        return generated;
    }

    /** 读探测：EOF/IO 错误 = 已断开；读超时 = 仍然连接；意外收到字节则丢弃并视为连接。 */
    private static boolean isClientGone(InputStream input) {
        try {
            return input.read() < 0;
        } catch (SocketTimeoutException stillConnected) {
            return false;
        } catch (IOException gone) {
            return true;
        }
    }

    private Frame poll(long timeoutMs) throws InterruptedException {
        synchronized (queueLock) {
            Frame frame = queue.pollFirst();
            if (frame != null) return frame;
            queueLock.wait(timeoutMs);
            return queue.pollFirst();
        }
    }

    private void report(String code, String message) {
        lastError = code + ": " + message;
        Listener target = listener;
        if (target == null) return;
        try {
            target.onVideoError(code, message);
        } catch (Throwable ignored) {
        }
    }

    private void notifyConnected() {
        Listener target = listener;
        if (target == null) return;
        try {
            target.onClientConnected();
        } catch (Throwable ignored) {
        }
    }

    private void notifyDisconnected() {
        Listener target = listener;
        if (target == null) return;
        try {
            target.onClientDisconnected();
        } catch (Throwable ignored) {
        }
    }

    private static int value(int[] values, int index) {
        return values != null && index < values.length ? values[index] : 0;
    }

    private static void closeQuietly(ServerSocket socket) {
        if (socket == null) return;
        try {
            socket.close();
        } catch (Throwable ignored) {
        }
    }

    private static void closeQuietly(Socket socket) {
        if (socket == null) return;
        try {
            socket.close();
        } catch (Throwable ignored) {
        }
    }

    private static void sleepQuietly(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
        }
    }

    private static String describe(Throwable error) {
        if (error == null) return "unknown";
        Throwable root = error;
        while (root.getCause() != null && root.getCause() != root) root = root.getCause();
        String message = root.getMessage();
        return root.getClass().getSimpleName() + (message == null || message.isEmpty() ? "" : ": " + message);
    }

    private static final class Frame {
        final byte[] data;
        final int flag;
        final long ptsUs;

        Frame(byte[] data, int flag, long ptsUs) {
            this.data = data;
            this.flag = flag;
            this.ptsUs = ptsUs;
        }
    }
}
