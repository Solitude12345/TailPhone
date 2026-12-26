import 'dart:async';
import 'dart:convert';
import 'dart:io' show CompressionOptions, WebSocket;

import 'package:flutter/foundation.dart';

/// 远程控制会话状态机。
enum RemoteControlState { idle, connecting, streaming, locked, closed, error }

/// 屏幕画面的编码方式。
///
/// 老被控端的 `meta` 不带 `codec` 字段，按 [jpeg] 回退。
enum RemoteVideoCodec {
  jpeg('jpeg'),
  h264('h264');

  const RemoteVideoCodec(this.wire);

  /// 协议里的取值。
  final String wire;

  /// 把协议字段映射成枚举；未知/缺失一律回退 [jpeg]。
  static RemoteVideoCodec fromWire(Object? raw) {
    final text = raw is String ? raw.trim().toLowerCase() : '';
    return text == h264.wire ? h264 : jpeg;
  }
}

/// WS 二进制视频包（`type=1` 的帧，内容 = loopback 包去掉 4 字节 size）。
///
/// [flag] 取值见 [kVideoFlagFrame] 等；[ptsUs] 是编码器给出的微秒级时间戳。
@immutable
class RemoteVideoPacket {
  const RemoteVideoPacket({
    required this.flag,
    required this.ptsUs,
    required this.data,
  });

  final int flag;
  final int ptsUs;
  final Uint8List data;

  bool get isConfig => flag == kVideoFlagConfig;
}

/// 一帧被控端屏幕（TPF1 头 + JPEG 负载）。
///
/// 尺寸完全由帧头自描述，主控不假设被控端分辨率；[rotationDeg] 是相对设备自然
/// 方向的旋转角，用于把触摸坐标还原到被控端的坐标系。
@immutable
class RemoteFrame {
  const RemoteFrame({
    required this.jpeg,
    required this.width,
    required this.height,
    required this.rotationDeg,
    required this.seq,
    required this.tsMs,
    this.codec = 1,
    this.flags = 0,
  });

  final Uint8List jpeg;
  final int width;
  final int height;
  final int rotationDeg;
  final int seq;
  final int tsMs;
  final int codec;
  final int flags;

  /// 界面显示用的宽高比；非法尺寸回退 3:4，避免除零与 NaN 布局。
  double get aspectRatio {
    if (width <= 0 || height <= 0) return 3 / 4;
    return width / height;
  }
}

/// 被控端下发的 `meta` 文本帧。
@immutable
class RemoteMeta {
  const RemoteMeta({
    required this.version,
    required this.session,
    required this.width,
    required this.height,
    required this.rotation,
    required this.locked,
    required this.maxFps,
    this.codec = RemoteVideoCodec.jpeg,
    this.videoWidth = 0,
    this.videoHeight = 0,
    this.deviceWidth = 0,
    this.deviceHeight = 0,
    this.bitrate = 0,
  });

  final int version;
  final String session;
  final int width;
  final int height;
  final int rotation;
  final bool locked;
  final int maxFps;

  /// 画面编码方式；被控端不带 `codec` 时是 [RemoteVideoCodec.jpeg]。
  final RemoteVideoCodec codec;

  /// 编码器输出（H.264 码流）的像素尺寸；JPEG 路径为 0。
  final int videoWidth;
  final int videoHeight;

  /// 被控设备自然方向的像素尺寸；JPEG 路径为 0。
  final int deviceWidth;
  final int deviceHeight;

  /// 目标码率（bps）；未知为 0。
  final int bitrate;

  /// 是否走 H.264 平台视图通路。
  bool get isH264 => codec == RemoteVideoCodec.h264;
}

/// `requestRemoteTicket` 的结果。失败时 [ok] 为 false 且 [message] 可读。
@immutable
class RemoteTicketResult {
  const RemoteTicketResult({
    required this.ok,
    this.ticket = '',
    this.port = 0,
    this.path = '',
    this.expiresAtMs = 0,
    this.code,
    this.message,
  });

  const RemoteTicketResult.failure(String code, String message)
      : this._(ok: false, code: code, message: message);

  const RemoteTicketResult._({
    required this.ok,
    this.ticket = '',
    this.port = 0,
    this.path = '',
    this.expiresAtMs = 0,
    this.code,
    this.message,
  });

  final bool ok;
  final String ticket;
  final int port;
  final String path;
  final int expiresAtMs;
  final String? code;
  final String? message;
}

/// 会话回调集合；全部可选，方便测试只订阅关心的事件。
class RemoteControlCallbacks {
  const RemoteControlCallbacks({
    this.onFrame,
    this.onMeta,
    this.onVideoPacket,
    this.onVideoCodecChanged,
    this.onLockedChanged,
    this.onClosed,
    this.onStateChanged,
    this.onStall,
  });

  final void Function(RemoteFrame frame)? onFrame;
  final void Function(RemoteMeta meta)? onMeta;

  /// H.264 二进制视频包（`type=1`）；与 [onFrame] 互斥（同一会话只走一条通路）。
  final void Function(RemoteVideoPacket packet)? onVideoPacket;

  /// 被控端中途切换编解码器（`{"t":"video","codec":"jpeg","reason":"…"}`）。
  ///
  /// H.264 通道失效时 Go 会发这个文本帧，主控端据此切回 JPEG 通路，
  /// 否则会永久停在黑屏上。
  final void Function(RemoteVideoCodec codec, String? reason)? onVideoCodecChanged;
  final void Function(bool locked)? onLockedChanged;
  final void Function(String reason, String? message)? onClosed;
  final void Function(RemoteControlState state)? onStateChanged;
  final void Function(String message)? onStall;
}

/// 屏幕通道的最小 socket 抽象。
///
/// 抽出接口是为了把会话逻辑与具体 socket 实现分开：`dart:io` 的 WebSocket
/// 在 Web 环境不可用，而会话逻辑本身不依赖平台。
abstract class RemoteSocket {
  void listen({
    required void Function(dynamic data) onData,
    void Function(Object error)? onError,
    void Function()? onDone,
  });

  void sendText(String text);

  Future<void> close();
}

/// 建立屏幕通道。默认实现走 `dart:io` 的 [WebSocket.connect]。
typedef RemoteSocketFactory = Future<RemoteSocket> Function({
  required String host,
  required int port,
  required String path,
  required String ticket,
});

/// 屏幕通道子协议（与 Go 侧约定）。
const String kRemoteScreenProtocol = 'tailphone.screen.v1';

/// 二进制帧魔数（大端 TPF1）。
const List<int> kRemoteFrameMagic = <int>[0x54, 0x50, 0x46, 0x31];

/// 二进制帧固定头长度。
const int kRemoteFrameHeaderBytes = 24;

/// WS 二进制视频帧的类型字节（`type=1`）。
const int kRemoteVideoPacketType = 1;

/// WS 二进制视频帧的固定头长度：type(1) + flag(1) + ptsUs(8)。
const int kRemoteVideoHeaderBytes = 10;

/// 单个视频包上限（与 loopback 侧一致：4 MiB 包上限去掉 4 字节 size 后为 4 MiB - 4）。
const int kRemoteVideoMaxBytes = 4 * 1024 * 1024 - 4;

/// 视频包 flag：普通帧。
const int kVideoFlagFrame = 0;

/// 视频包 flag：SPS/PPS 配置（Annex-B：`00 00 00 01 SPS 00 00 00 01 PPS`）。
const int kVideoFlagConfig = 2;

/// `dart:io` 实现：header 带 Bearer ticket、子协议固定、关闭压缩。
Future<RemoteSocket> connectRemoteSocket({
  required String host,
  required int port,
  required String path,
  required String ticket,
}) async {
  final uri = Uri(scheme: 'ws', host: host, port: port, path: path);
  final socket = await WebSocket.connect(
    uri.toString(),
    headers: <String, dynamic>{'Authorization': 'Bearer $ticket'},
    protocols: const <String>[kRemoteScreenProtocol],
    compression: CompressionOptions.compressionOff,
  );
  return _IoRemoteSocket(socket);
}

class _IoRemoteSocket implements RemoteSocket {
  _IoRemoteSocket(this._socket);

  final WebSocket _socket;

  @override
  void listen({
    required void Function(dynamic data) onData,
    void Function(Object error)? onError,
    void Function()? onDone,
  }) {
    _socket.listen(onData, onError: onError, onDone: onDone, cancelOnError: false);
  }

  @override
  void sendText(String text) => _socket.add(text);

  @override
  Future<void> close() => _socket.close();
}

/// 远程控制会话：TPF1 帧解析、上行输入、心跳与生命周期清理。
///
/// 只负责协议与状态；界面/坐标映射在 `client/remote_control_page.dart`。
///
/// 声明为抽象 interface 是为了让调用方（界面）只依赖协议本身，而不必建立真实
/// WebSocket；真实实现由工厂构造器 [_RemoteControlSession] 提供。
abstract interface class RemoteControlSession {
  factory RemoteControlSession({
    RemoteSocketFactory socketFactory,
    RemoteControlCallbacks callbacks,
    Duration pingInterval,
    Duration firstFrameTimeout,
    Duration stallAfter,
    Duration connectTimeout,
  }) = _RemoteControlSession;

  RemoteControlState get state;

  bool get locked;

  bool get stopped;

  int get lastSeq;

  bool get hasFrame;

  /// 当前画面编码方式（由 meta / `{"t":"video"}` 文本帧驱动）。
  RemoteVideoCodec get codec;

  Future<void> start({
    required String host,
    required int port,
    required String path,
    required String ticket,
  });

  void sendTouch(
    String action, {
    int id,
    required double x,
    required double y,
    double pressure,
  });

  void sendKey(String key);

  void sendText(String text);

  /// 请求被控端立刻编一个关键帧（H.264 卡帧/丢包恢复用）。JPEG 路径上是空操作。
  void sendKeyframe();

  Future<void> stop();
}

class _RemoteControlSession implements RemoteControlSession {
  _RemoteControlSession({
    RemoteSocketFactory socketFactory = connectRemoteSocket,
    this.callbacks = const RemoteControlCallbacks(),
    this.pingInterval = const Duration(seconds: 3),
    this.firstFrameTimeout = const Duration(seconds: 12),
    this.stallAfter = const Duration(seconds: 3),
    this.connectTimeout = const Duration(seconds: 12),
    // ignore: prefer_initializing_formals
  })  : _socketFactory = socketFactory,
        _state = RemoteControlState.idle;

  final RemoteSocketFactory _socketFactory;
  final RemoteControlCallbacks callbacks;

  /// 心跳间隔；每 [pingInterval] 发一次 `{"t":"ping"}`。
  final Duration pingInterval;

  /// 首帧超时：连接成功后这么久没有任何帧就判失败。
  final Duration firstFrameTimeout;

  /// 卡帧阈值：这么久没有新帧且未锁屏就提示一次。
  final Duration stallAfter;

  /// 建连超时。
  final Duration connectTimeout;

  RemoteSocket? _socket;
  RemoteControlState _state;
  bool _stopped = false;
  bool _stopping = false;
  bool _lockStateKnown = false;
  bool _locked = false;
  bool _stallReported = false;
  RemoteVideoCodec _codec = RemoteVideoCodec.jpeg;
  int _lastFrameAtMs = 0;
  int _lastSeq = -1;
  Timer? _pingTimer;
  Timer? _firstFrameTimer;
  Timer? _stallTimer;

  @override
  RemoteControlState get state => _state;

  @override
  bool get locked => _locked;

  @override
  bool get stopped => _stopped;

  @override
  int get lastSeq => _lastSeq;

  /// 是否已收到过至少一帧（用于界面区分「连接中」与「等待首帧」）。
  @override
  bool get hasFrame => _lastSeq >= 0;

  @override
  RemoteVideoCodec get codec => _codec;

  void _setState(RemoteControlState next) {
    if (_state == next) return;
    _state = next;
    callbacks.onStateChanged?.call(next);
  }

  /// 建立屏幕通道并开始心跳。失败抛 [RemoteControlException]。
  @override
  Future<void> start({
    required String host,
    required int port,
    required String path,
    required String ticket,
  }) async {
    if (_stopped) throw const RemoteControlException('session_closed', '会话已结束，请重新进入远程控制。');
    _setState(RemoteControlState.connecting);
    RemoteSocket socket;
    try {
      socket = await _socketFactory(
        host: host,
        port: port,
        path: path,
        ticket: ticket,
      ).timeout(connectTimeout);
    } on TimeoutException {
      _setState(RemoteControlState.error);
      throw const RemoteControlException('connect_timeout', '连接被控手机屏幕通道超时。');
    } catch (error) {
      _setState(RemoteControlState.error);
      final text = error.toString();
      // Android 的明文策略会拦 dart:io 的 ws://（"Insecure HTTP is not allowed by
      // platform"）。应用已通过 network_security_config 允许明文（Tailnet 内部），
      // 这里仍给出可诊断的提示，避免只看到一个 StateError。
      if (text.contains('Insecure HTTP') || text.contains('cleartext')) {
        throw const RemoteControlException(
          'cleartext_blocked',
          '系统禁止明文网络连接，无法建立被控端屏幕通道。',
        );
      }
      // dart:io 的 WebSocket 升级失败不会带 HTTP 状态码，只能按错误类型区分：
      // 被控端未监听（连接被拒）、Tailnet 不通（无路由/超时）、升级被拒（票据或权限）。
      if (text.contains('Connection refused')) {
        throw const RemoteControlException(
          'screen_port_closed',
          '被控端没有监听屏幕端口：可能被控端版本过旧、未开启托管，或屏幕通道启动失败。',
        );
      }
      if (text.contains('Network is unreachable') || text.contains('No route to host')) {
        throw const RemoteControlException(
          'tailnet_unreachable',
          '无法通过 Tailnet 到达被控端：请确认系统 Tailnet 已连通，且放行了被控端的 8444 端口。',
        );
      }
      if (text.contains('not upgraded to websocket') || text.contains('HandshakeException')) {
        throw const RemoteControlException(
          'handshake_rejected',
          '被控端拒绝了屏幕通道：票据可能已失效、远程控制权限被撤销，或已有其他主控在控制。',
        );
      }
      throw RemoteControlException('connect_failed', '无法连接被控手机屏幕通道：$error');
    }
    if (_stopped) {
      try {
        await socket.close();
      } catch (_) {}
      return;
    }
    _socket = socket;
    socket.listen(
      onData: _onData,
      onError: (Object error) => _onClosed('socket_error', '$error'),
      onDone: () => _onClosed('eof', null),
    );
    _setState(RemoteControlState.streaming);
    _pingTimer = Timer.periodic(pingInterval, (_) => _sendPing());
    _firstFrameTimer = Timer(firstFrameTimeout, () {
      if (_stopped || hasFrame) return;
      _onClosed('first_frame_timeout', null);
    });
  }

  /// 发送一次触摸事件；x/y 归一化到 0..1（越界会被 clamp）。
  @override
  void sendTouch(
    String action, {
    int id = 0,
    required double x,
    required double y,
    double pressure = 1.0,
  }) {
    _sendJson(<String, Object?>{
      't': 'touch',
      'action': action,
      'id': id,
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
      'pressure': pressure,
    });
  }

  /// 发送系统按键：back / home / recents / enter / del / volume_up / volume_down。
  @override
  void sendKey(String key) {
    _sendJson(<String, Object?>{'t': 'key', 'key': key});
  }

  /// 发送文本输入（MVP 只保证 ASCII）。
  @override
  void sendText(String text) {
    if (text.isEmpty) return;
    _sendJson(<String, Object?>{'t': 'text', 'text': text});
  }

  /// 请求关键帧：被控端收到后调 `RemoteControlCore.requestKeyFrame()`。
  @override
  void sendKeyframe() {
    _sendJson(<String, Object?>{'t': 'keyframe'});
  }

  /// 结束会话：先尽力发 `stop`，再关 socket 并取消所有定时器。幂等。
  @override
  Future<void> stop() async {
    if (_stopping || _stopped) return;
    _stopping = true;
    _stopped = true;
    _cancelTimers();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        socket.sendText(jsonEncode(<String, Object?>{'t': 'stop'}));
      } catch (_) {}
      try {
        await socket.close();
      } catch (_) {}
    }
    _setState(RemoteControlState.closed);
    callbacks.onClosed?.call('local_stop', null);
  }

  void _cancelTimers() {
    _pingTimer?.cancel();
    _pingTimer = null;
    _firstFrameTimer?.cancel();
    _firstFrameTimer = null;
    _stallTimer?.cancel();
    _stallTimer = null;
  }

  void _sendPing() {
    _sendJson(<String, Object?>{'t': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch});
    _checkStall();
  }

  void _sendJson(Map<String, Object?> payload) {
    final socket = _socket;
    if (socket == null || _stopped) return;
    try {
      socket.sendText(jsonEncode(payload));
    } catch (_) {
      // 发送失败由 onDone/onError 收敛到关闭路径，这里不额外抛。
    }
  }

  void _onData(dynamic data) {
    if (_stopped) return;
    if (data is List<int>) {
      _onBinary(data is Uint8List ? data : Uint8List.fromList(data));
      return;
    }
    if (data is String) {
      _onText(data);
    }
  }

  void _onBinary(Uint8List bytes) {
    // 先看是不是视频包（type=1）；不是再按 TPF1 帧解析。两条通路互不影响：
    // 老被控端只发 TPF1，新被控端 codec=h264 时只发视频包。
    if (bytes.isNotEmpty && bytes[0] == kRemoteVideoPacketType) {
      final packet = decodeRemoteVideoPacket(bytes);
      if (packet == null) return;
      _noteVideoActivity();
      callbacks.onVideoPacket?.call(packet);
      return;
    }
    final frame = decodeRemoteFrame(bytes);
    if (frame == null) return;
    _lastSeq = frame.seq;
    _lastFrameAtMs = DateTime.now().millisecondsSinceEpoch;
    _stallReported = false;
    _stallTimer?.cancel();
    _stallTimer = null;
    _firstFrameTimer?.cancel();
    _firstFrameTimer = null;
    if (_state != RemoteControlState.locked) _setState(RemoteControlState.streaming);
    callbacks.onFrame?.call(frame);
  }

  /// 视频包也算「画面在动」：清掉首帧超时与卡帧标记。
  ///
  /// 视频包没有 seq，因此不动 [_lastSeq]（界面上的「帧 N」保持最后一次 JPEG 序号，
  /// H.264 通路改由平台视图的 onStats 提供实时 fps）。
  void _noteVideoActivity() {
    _lastFrameAtMs = DateTime.now().millisecondsSinceEpoch;
    _stallReported = false;
    _stallTimer?.cancel();
    _stallTimer = null;
    _firstFrameTimer?.cancel();
    _firstFrameTimer = null;
    if (_state != RemoteControlState.locked) _setState(RemoteControlState.streaming);
  }

  void _onText(String raw) {
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map) return;
    final type = decoded['t'];
    switch (type) {
      case 'meta':
        _applyMeta(decoded);
      case 'state':
        _applyLocked(decoded['locked'] == true);
      case 'pong':
        _stallReported = false;
      case 'video':
        // 中途切换编码：H.264 通道失效时 Go 会降级回 jpeg，必须让界面切回 JPEG 通路。
        _applyCodec(RemoteVideoCodec.fromWire(decoded['codec']), decoded['reason'] as String?);
      case 'error':
        final code = decoded['code'] as String?;
        final message = decoded['message'] as String?;
        _onClosed('remote_error', message ?? code);
      case 'bye':
        _onClosed('bye', decoded['reason'] as String?);
      default:
        break;
    }
  }

  void _applyMeta(Map<dynamic, dynamic> decoded) {
    final locked = decoded['locked'] == true;
    // 缺 codec 字段（老被控端）→ fromWire 回退 JPEG，主控继续用 TPF1/JPEG 通路。
    final codec = RemoteVideoCodec.fromWire(decoded['codec']);
    _codec = codec;
    callbacks.onMeta?.call(
      RemoteMeta(
        version: (decoded['v'] as num?)?.toInt() ?? 1,
        session: (decoded['session'] as String?) ?? '',
        width: (decoded['width'] as num?)?.toInt() ?? 0,
        height: (decoded['height'] as num?)?.toInt() ?? 0,
        rotation: (decoded['rotation'] as num?)?.toInt() ?? 0,
        locked: locked,
        maxFps: (decoded['maxFps'] as num?)?.toInt() ?? 0,
        codec: codec,
        videoWidth: (decoded['videoWidth'] as num?)?.toInt() ?? 0,
        videoHeight: (decoded['videoHeight'] as num?)?.toInt() ?? 0,
        deviceWidth: (decoded['deviceWidth'] as num?)?.toInt() ?? 0,
        deviceHeight: (decoded['deviceHeight'] as num?)?.toInt() ?? 0,
        bitrate: (decoded['bitrate'] as num?)?.toInt() ?? 0,
      ),
    );
    _applyLocked(locked);
  }

  /// 被控端切换编解码器：只在真的变化时通知，避免重复文本帧刷屏。
  void _applyCodec(RemoteVideoCodec next, String? reason) {
    if (_codec == next) return;
    _codec = next;
    callbacks.onVideoCodecChanged?.call(next, reason);
  }

  void _applyLocked(bool locked) {
    final changed = !_lockStateKnown || _locked != locked;
    _lockStateKnown = true;
    _locked = locked;
    _setState(locked ? RemoteControlState.locked : RemoteControlState.streaming);
    if (changed) callbacks.onLockedChanged?.call(locked);
  }

  void _checkStall() {
    if (_stopped || _locked || _stallReported || !hasFrame) return;
    final elapsed = DateTime.now().millisecondsSinceEpoch - _lastFrameAtMs;
    if (elapsed < stallAfter.inMilliseconds) return;
    _stallReported = true;
    callbacks.onStall?.call('画面已 ${(elapsed / 1000).toStringAsFixed(1)} 秒没有更新，可能正在等待被控端响应。');
  }

  void _onClosed(String reason, String? message) {
    if (_stopped) return;
    _stopped = true;
    _cancelTimers();
    final socket = _socket;
    _socket = null;
    if (socket != null) {
      try {
        unawaited(socket.close());
      } catch (_) {}
    }
    _setState(reason == 'remote_error' ? RemoteControlState.error : RemoteControlState.closed);
    callbacks.onClosed?.call(reason, message);
  }
}

/// 会话级错误（建连失败/超时），携带可读中文消息。
class RemoteControlException implements Exception {
  const RemoteControlException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'RemoteControlException($code, $message)';
}

/// 解析 TPF1 二进制帧；头不合法时返回 null（不抛异常，避免坏帧打断流）。
///
/// 头布局（24 字节，全部大端）：
/// `0..3 "TPF1"`、`4..7 u32 width`、`8..11 u32 height`、`12..13 u16 rotationDeg`、
/// `14 u8 codec`、`15 u8 flags`、`16..19 u32 seq`、`20..23 u32 tsMs`、`24..` JPEG。
RemoteFrame? decodeRemoteFrame(Uint8List bytes) {
  if (bytes.length < kRemoteFrameHeaderBytes) return null;
  for (var i = 0; i < kRemoteFrameMagic.length; i++) {
    if (bytes[i] != kRemoteFrameMagic[i]) return null;
  }
  final view = ByteData.sublistView(bytes, 0, kRemoteFrameHeaderBytes);
  final width = view.getUint32(4);
  final height = view.getUint32(8);
  final rotationDeg = view.getUint16(12);
  final codec = view.getUint8(14);
  final flags = view.getUint8(15);
  final seq = view.getUint32(16);
  final tsMs = view.getUint32(20);
  return RemoteFrame(
    jpeg: Uint8List.sublistView(bytes, kRemoteFrameHeaderBytes),
    width: width,
    height: height,
    rotationDeg: rotationDeg,
    seq: seq,
    tsMs: tsMs,
    codec: codec,
    flags: flags,
  );
}

/// 解析 WS 二进制视频包（全部大端）：
///
/// `[0] type=1`、`[1] flag`、`[2..9] u64 ptsUs`、`[10..] Annex-B H.264`。
///
/// 非法输入一律返回 null（不抛异常）：长度不足、type 不是 1、超过 4 MiB 上限。
/// 这样坏包只会被丢弃，不会打断后续视频流。
RemoteVideoPacket? decodeRemoteVideoPacket(Uint8List bytes) {
  if (bytes.length < kRemoteVideoHeaderBytes) return null;
  if (bytes[0] != kRemoteVideoPacketType) return null;
  if (bytes.length - kRemoteVideoHeaderBytes > kRemoteVideoMaxBytes) return null;
  final view = ByteData.sublistView(bytes, 0, kRemoteVideoHeaderBytes);
  final flag = view.getUint8(1);
  final ptsUs = view.getInt64(2);
  return RemoteVideoPacket(
    flag: flag,
    ptsUs: ptsUs,
    data: Uint8List.sublistView(bytes, kRemoteVideoHeaderBytes),
  );
}
