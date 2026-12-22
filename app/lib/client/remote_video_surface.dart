import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../domain/remote_control_session.dart';

/// 平台视图类型名（与 Android 原生侧一致的协议常量）。
const String kRemoteVideoViewType = 'app.tailphone.direct/remote_video';

/// 平台视图方法通道名（与 Android 原生侧一致的协议常量）。
const String kRemoteVideoChannelName = 'app.tailphone.direct/video';

/// 平台视图回传的解码统计。
@immutable
class RemoteVideoStats {
  const RemoteVideoStats({
    this.viewId = '',
    this.decoded = 0,
    this.dropped = 0,
    this.fps = 0,
  });

  final String viewId;
  final int decoded;
  final int dropped;
  final int fps;

  @override
  bool operator ==(Object other) {
    return other is RemoteVideoStats &&
        other.viewId == viewId &&
        other.decoded == decoded &&
        other.dropped == dropped &&
        other.fps == fps;
  }

  @override
  int get hashCode => Object.hash(viewId, decoded, dropped, fps);
}

/// 平台视图通道的传输层。
///
/// 真实实现走 [MethodChannel]；抽成接口是为了让页面/控制器只依赖这组调用，
/// 而不直接持有平台视图，因此在没有 Android 平台视图的环境里也能渲染占位层。
abstract interface class RemoteVideoTransport {
  /// Dart → Kotlin：`create(viewId)`。
  Future<void> create(String viewId);

  /// Dart → Kotlin：`dispose(viewId)`。
  Future<void> dispose(String viewId);

  /// Dart → Kotlin：`pushFrame(viewId, bytes, flag, ptsUs)`。
  Future<void> pushFrame(String viewId, Uint8List bytes, int flag, int ptsUs);

  /// Dart → Kotlin：`reset(viewId)`（解码器出错后重建）。
  Future<void> reset(String viewId);

  /// Kotlin → Dart：`onTouch(viewId, action, x, y)`，x/y 已归一化到 0..1。
  set onTouch(void Function(String viewId, String action, double x, double y)? handler);

  /// Kotlin → Dart：`onStats(viewId, decoded, dropped, fps)`。
  set onStats(void Function(RemoteVideoStats stats)? handler);

  /// Kotlin → Dart：`onError(viewId, code, message)`。
  set onError(void Function(String viewId, String code, String message)? handler);
}

/// 走 [MethodChannel] 的真实传输层。
class MethodChannelRemoteVideoTransport implements RemoteVideoTransport {
  MethodChannelRemoteVideoTransport({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kRemoteVideoChannelName) {
    _channel.setMethodCallHandler(_handle);
  }

  final MethodChannel _channel;

  @override
  void Function(String viewId, String action, double x, double y)? onTouch;

  @override
  void Function(RemoteVideoStats stats)? onStats;

  @override
  void Function(String viewId, String code, String message)? onError;

  @override
  Future<void> create(String viewId) => _invoke('create', <String, Object?>{'viewId': viewId});

  @override
  Future<void> dispose(String viewId) => _invoke('dispose', <String, Object?>{'viewId': viewId});

  @override
  Future<void> pushFrame(String viewId, Uint8List bytes, int flag, int ptsUs) {
    return _invoke('pushFrame', <String, Object?>{
      'viewId': viewId,
      'bytes': bytes,
      'flag': flag,
      'ptsUs': ptsUs,
    });
  }

  @override
  Future<void> reset(String viewId) => _invoke('reset', <String, Object?>{'viewId': viewId});

  Future<void> _invoke(String method, Map<String, Object?> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // 非 Android 宿主（桌面/测试）没有平台实现：保持静默，由界面走占位路径。
    } on PlatformException {
      // 解码器侧的错误会通过 onError 回传；这里不把通道异常抛进 UI 层。
    }
  }

  Future<void> _handle(MethodCall call) async {
    final args = call.arguments is Map ? call.arguments as Map : const <Object?, Object?>{};
    // 原生 publicId 是 Any：非字符串 id 也接受，避免 TypeError 静默丢掉触摸/统计。
    final viewId = args['viewId']?.toString() ?? '';
    switch (call.method) {
      case 'onTouch':
        final x = (args['x'] as num?)?.toDouble() ?? 0;
        final y = (args['y'] as num?)?.toDouble() ?? 0;
        final action = args['action'] as String? ?? '';
        onTouch?.call(viewId, action, x, y);
      case 'onStats':
        onStats?.call(
          RemoteVideoStats(
            viewId: viewId,
            decoded: (args['decoded'] as num?)?.toInt() ?? 0,
            dropped: (args['dropped'] as num?)?.toInt() ?? 0,
            fps: (args['fps'] as num?)?.toInt() ?? 0,
          ),
        );
      case 'onError':
        onError?.call(
          viewId,
          args['code'] as String? ?? 'decode_failed',
          args['message'] as String? ?? '',
        );
      default:
        break;
    }
  }
}

/// 页面持有的视频通路控制器。
///
/// 负责平台视图通道的调用序列（create → pushFrame* → dispose）；
/// 界面只负责摆放 [RemoteVideoSurface]。
abstract interface class RemoteVideoController {
  /// 平台视图 id（同一控制器固定）。
  String get viewId;

  /// 建平台视图；幂等。
  Future<void> start();

  /// 把一个视频包推给平台视图；CONFIG/FRAME/KEY 走同一条路径。
  void pushFrame(RemoteVideoPacket packet);

  /// 解码器出错后请求重建。
  Future<void> reset();

  /// 释放平台视图；幂等。
  Future<void> dispose();
}

/// [RemoteVideoController] 的默认实现，通道对象可注入。
class PlatformRemoteVideoController implements RemoteVideoController {
  PlatformRemoteVideoController({
    required this.viewId,
    required RemoteVideoTransport transport,
    this.onStats,
    this.onError,
  }) : _transport = transport {
    transport.onStats = (stats) {
      onStats?.call(stats);
    };
    transport.onError = (id, code, message) {
      onError?.call(code, message);
    };
  }

  @override
  final String viewId;

  final RemoteVideoTransport _transport;

  /// 平台视图每次上报统计时回调。
  final void Function(RemoteVideoStats stats)? onStats;

  /// 平台视图上报错误时回调。
  final void Function(String code, String message)? onError;

  bool _started = false;
  bool _disposed = false;

  @override
  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    await _transport.create(viewId);
  }

  @override
  void pushFrame(RemoteVideoPacket packet) {
    if (_disposed) return;
    // 通道是异步的，不阻塞 UI；失败由 onError/统计收敛。
    unawaited(_transport.pushFrame(viewId, packet.data, packet.flag, packet.ptsUs));
  }

  @override
  Future<void> reset() async {
    if (_disposed) return;
    await _transport.reset(viewId);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _transport.onStats = null;
    _transport.onError = null;
    await _transport.dispose(viewId);
  }
}

/// H.264 画面：用 [AndroidView] 包住原生 `RemoteVideoView`（SurfaceView + MediaCodec）。
///
/// 触摸由原生 `onTouchEvent` 归一化后经 `onTouch` 回调交给 Dart，再由页面走既有
/// `sendTouch` 路径——平台视图不会吞掉 Flutter 手势。
///
/// 非 Android 平台（桌面 / Web）没有平台视图实现，这里渲染占位层，
/// 避免因为找不到平台视图工厂而崩溃。
class RemoteVideoSurface extends StatelessWidget {
  const RemoteVideoSurface({
    super.key,
    required this.viewId,
    this.controller,
    this.onTouch,
    this.onError,
    this.onViewReady,
  });

  final String viewId;
  final RemoteVideoController? controller;

  /// 原生触摸回调（归一化坐标）。
  final void Function(String action, double x, double y)? onTouch;

  /// 平台视图错误回调（同时由 [controller] 记录）。
  final void Function(String code, String message)? onError;

  /// 原生视图真正建好时回调：页面据此补投缓存的 CONFIG(SPS/PPS)。
  final VoidCallback? onViewReady;

  /// 当前平台是否有 Android 平台视图。
  static bool get platformViewSupported => defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context) {
    if (!platformViewSupported) return const _RemoteVideoPlaceholder();
    return AndroidView(
      viewType: kRemoteVideoViewType,
      // 触摸完全由原生处理，Flutter 手势不该抢：这里不注册任何 pointer 回调。
      creationParams: <String, Object?>{'viewId': viewId},
      creationParamsCodec: const StandardMessageCodec(),
      // create(viewId) 不在这里发：`onPlatformViewCreated` 要等引擎真的建出平台视图
      // 才回调，而视频包可能先到（SurfaceView 就绪前 Kotlin 侧会先缓存）。Dart 侧在
      // meta 确定 codec=h264 时（_syncVideoPipeline）就调用 create 注册 viewId，
      // 这里只是兜底，保证平台视图先建好时也能拿到 create。
      onPlatformViewCreated: (id) {
        // 兜底：平台视图先建好时也保证 create 已发出。
        controller?.start();
        // 关键：原生视图就绪后才补投缓存的 CONFIG，避免首个 SPS/PPS 被丢弃（黑屏）。
        onViewReady?.call();
      },
    );
  }
}

/// 非 Android 平台的降级占位：只保证布局与文案，不产生任何原生调用。
class _RemoteVideoPlaceholder extends StatelessWidget {
  const _RemoteVideoPlaceholder();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFF0B1512),
      // 纯 ASCII 占位：不引入新文案，英文界面也不会残留中文。
      child: Center(
        child: Text('H.264', style: TextStyle(color: Color(0xFF8FBDB4), fontSize: 12.5)),
      ),
    );
  }
}

/// 生成平台视图 id。只保证进程内唯一，便于平台侧按 id 找到对应视图。
String newRemoteVideoViewId() {
  _remoteVideoViewSeq++;
  return 'tpv-$_remoteVideoViewSeq';
}

int _remoteVideoViewSeq = 0;
