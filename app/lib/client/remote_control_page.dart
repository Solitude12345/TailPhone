import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/remote_control_session.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import 'remote_geometry.dart';
import 'remote_video_surface.dart';

/// 远程控制页的会话工厂（可注入，便于 widget 测试用假会话替换真实 WebSocket）。
typedef RemoteSessionFactory = RemoteControlSession Function(RemoteControlCallbacks callbacks);

/// H.264 平台视图控制器工厂（可注入，便于 widget 测试用 fake 通道）。
typedef RemoteVideoControllerFactory = RemoteVideoController Function({
  required String viewId,
  void Function(RemoteVideoStats stats)? onStats,
  void Function(String code, String message)? onError,
});

/// 主控端「远程控制」页：实时屏幕 + 触摸/按键/文本输入。
///
/// 进入时先申请票据，再用票据建立屏幕通道；离开、退后台或出现通话时立即停止。
class RemoteControlPage extends ConsumerStatefulWidget {
  const RemoteControlPage({
    super.key,
    required this.hostId,
    this.sessionFactory,
    this.videoControllerFactory,
  });

  final String hostId;
  final RemoteSessionFactory? sessionFactory;
  final RemoteVideoControllerFactory? videoControllerFactory;

  @override
  ConsumerState<RemoteControlPage> createState() => _RemoteControlPageState();
}

class _RemoteControlPageState extends ConsumerState<RemoteControlPage>
    with WidgetsBindingObserver {
  RemoteControlSession? _session;
  TailPhoneController? _listenedController;
  Timer? _retryTimer;
  Timer? _autoReconnectTimer;
  int _reconnectAttempts = 0;
  Uint8List? _jpeg;
  int _frameWidth = 0;
  int _frameHeight = 0;
  int _seq = -1;
  int _maxFps = 5;
  bool _locked = false;
  bool _stalled = false;
  bool _ending = false;
  bool _fullscreen = false;
  String? _error;
  String _status = '正在申请远程控制票据…';

  // H.264 通路状态。codec=jpeg（或 meta 缺 codec）时全部保持关闭，走既有 JPEG 路径。
  RemoteVideoCodec _codec = RemoteVideoCodec.jpeg;
  RemoteVideoController? _video;
  String? _videoViewId;
  /// 原生平台视图是否已就绪（create 完成 / onPlatformViewCreated）。
  bool _videoViewReady = false;
  /// 最近一次 CONFIG(SPS/PPS)：平台视图建好前到达的 CONFIG 会被缓存，就绪后补投。
  RemoteVideoPacket? _pendingConfig;
  /// 是否已经出画（由 onStats(decoded>0) 判定，避免谎报「实时画面」）。
  bool _videoReady = false;
  int _videoWidth = 0;
  int _videoHeight = 0;
  /// 解码统计（由平台视图 onStats 驱动，秒级更新）。
  RemoteVideoStats _videoStats = const RemoteVideoStats();
  /// 已推给平台视图的视频包数；只用于诊断，不驱动重建。
  int _videoPackets = 0;
  String? _videoError;
  /// 中途回退 JPEG 时展示的提示（非空表示已回退）。
  String? _codecFallback;

  // 画面节流：MVP 只显示 2–5 fps，超出的帧直接丢弃，避免解码压力。
  int _lastFrameAtMs = 0;
  int _lastMoveSentAtMs = 0;
  final List<int> _activePointers = <int>[];
  final GlobalKey _screenKey = GlobalKey();

  bool get _isH264 => _codec == RemoteVideoCodec.h264;

  /// 画面宽高：H.264 优先用编码尺寸，缺省回退设备尺寸，再回退 JPEG 帧尺寸。
  int get _displayWidth {
    if (_isH264) {
      if (_videoWidth > 0) return _videoWidth;
      if (_frameWidth > 0) return _frameWidth;
    }
    return _frameWidth;
  }

  int get _displayHeight {
    if (_isH264) {
      if (_videoHeight > 0) return _videoHeight;
      if (_frameHeight > 0) return _frameHeight;
    }
    return _frameHeight;
  }

  /// 是否已经有可显示的画面（JPEG 帧或 H.264 视频包）。
  ///
  /// H.264 只要平台视图建好了就算「有画面」：SurfaceView 本身是黑的，先摆出来
  /// 才能让被控端的第一帧直接渲染，避免多等一个包。
  bool get _hasPicture => _jpeg != null || (_isH264 && _video != null);

  double get _aspectRatio {
    final width = _displayWidth;
    final height = _displayHeight;
    return (width > 0 && height > 0) ? width / height : 3 / 4;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final controller = ref.read(appControllerProvider);
    _listenedController = controller;
    controller.addListener(_onControllerChanged);
    unawaited(_boot());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _listenedController?.removeListener(_onControllerChanged);
    _listenedController?.setRemoteFullscreen(false);
    _listenedController = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _ending = true;
    unawaited(_session?.stop() ?? Future<void>.value());
    _session = null;
    _releaseVideo();
    if (_fullscreen) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
      _fullscreen = false;
    }
    super.dispose();
  }

  Future<void> _setFullscreen(bool value) async {
    if (_fullscreen == value) return;
    setState(() => _fullscreen = value);
    _listenedController?.setRemoteFullscreen(value);
    try {
      await SystemChrome.setEnabledSystemUIMode(
        value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } catch (_) {
      // 某些平台不支持系统栏沉浸；页面内工具栏仍会隐藏，保持可用。
    }
  }

  /// 释放 H.264 平台视图；幂等。断开/离开页面/重试都要走这里。
  void _releaseVideo() {
    final video = _video;
    _video = null;
    _videoViewId = null;
    _videoViewReady = false;
    _pendingConfig = null;
    _videoReady = false;
    _videoPackets = 0;
    _videoStats = const RemoteVideoStats();
    if (video != null) unawaited(video.dispose());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    // 进入/退出沉浸式全屏时系统可能短暂派发 inactive；不能因此掐断远程画面。
    if (state == AppLifecycleState.inactive && _fullscreen) return;
    // 只要不在前台就立即断开屏幕通道，绝不后台继续拉流。
    _ending = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.stop());
    _releaseVideo();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    final controller = ref.read(appControllerProvider);
    final hasCall = controller.activeCall != null ||
        controller.incomingCalls.any((call) => call.hostId == widget.hostId);
    if (hasCall) _abortForCall();
  }

  void _abortForCall() {
    if (_ending) return;
    _ending = true;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.stop());
    _releaseVideo();
    if (!mounted) return;
    setState(() {
      _error = '这台设备上有正在进行的通话，已停止远程控制。';
      _status = '已停止';
    });
  }

  /// 通话中禁止进入远程控制（进入前检查，进入后由监听兜底）。
  bool _blockedByCall(TailPhoneController controller) {
    return controller.activeCall != null ||
        controller.incomingCalls.any((call) => call.hostId == widget.hostId);
  }

  Future<void> _boot() async {
    // Web 上不启动会话：`remote_control_session.dart` 用的是 dart:io WebSocket，
    // 浏览器里 WebSocket.connect 运行期不可用；flutter_webrtc 也没有 web 实现。
    // 这里提前返回，既不申请票据也不建连接，页面渲染成明确的占位说明。
    if (kIsWeb) {
      if (!mounted) return;
      setState(() {
        _error = 'Web 预览不支持远程屏幕控制，请在 Android 主控端使用该功能。';
        _status = '已停止';
      });
      return;
    }
    final controller = ref.read(appControllerProvider);
    if (_blockedByCall(controller)) {
      if (!mounted) return;
      setState(() {
        _error = '这台设备上有正在进行的通话，暂时不能进入远程控制。';
        _status = '已停止';
      });
      return;
    }
    final device = controller.deviceById(widget.hostId);
    if (device == null) {
      if (!mounted) return;
      setState(() {
        _error = '找不到这台设备，它可能已被移除。';
        _status = '已停止';
      });
      return;
    }
    if (mounted) {
      setState(() {
        _error = null;
        _status = '正在申请远程控制票据…';
      });
    }
    final result = await controller.requestRemoteTicket(widget.hostId);
    if (!mounted) return;
    if (!result.ok) {
      setState(() {
        _error = _ticketMessage(result);
        _status = '连接失败';
      });
      if (result.code == 'offline' || result.code == 'timeout') {
        _scheduleAutoReconnect();
      }
      return;
    }
    final host = controller.remoteControlAddressFor(widget.hostId);
    if (host == null || host.isEmpty) {
      setState(() {
        _error = '这台设备缺少可用的直连地址，请重新配对后再试。';
        _status = '连接失败';
      });
      return;
    }
    await _startSession(host: host, port: result.port, path: result.path, ticket: result.ticket);
  }

  String _ticketMessage(RemoteTicketResult result) {
    switch (result.code) {
      case 'unauthorized':
        return '被控端未授予远程控制权限';
      case 'offline':
        return '被控手机当前离线，无法建立远程屏幕通道。';
      case 'timeout':
        return '申请远程控制票据超时，请确认被控端仍在前台并已开启托管。';
      case 'demo_mode':
        return '演示模式没有真实的远程屏幕通道，请在两台真机之间使用。';
      default:
        return result.message ?? '无法申请远程控制票据。';
    }
  }

  Future<void> _startSession({
    required String host,
    required int port,
    required String path,
    required String ticket,
  }) async {
    _ending = false;
    final session = (widget.sessionFactory ??
        (callbacks) => RemoteControlSession(callbacks: callbacks))(
      RemoteControlCallbacks(
        onFrame: _onFrame,
        onMeta: _onMeta,
        onVideoPacket: _onVideoPacket,
        onVideoCodecChanged: _onVideoCodecChanged,
        onLockedChanged: _onLockedChanged,
        onClosed: _onClosed,
        onStall: _onStall,
      ),
    );
    _session = session;
    _releaseVideo();
    if (mounted) {
      setState(() {
        _error = null;
        _stalled = false;
        _codec = RemoteVideoCodec.jpeg;
        _codecFallback = null;
        _videoError = null;
        _videoWidth = 0;
        _videoHeight = 0;
        _videoStats = const RemoteVideoStats();
        _videoPackets = 0;
        _status = '正在连接屏幕通道…';
      });
    }
    try {
      await session.start(host: host, port: port, path: path, ticket: ticket);
      if (!mounted) return;
      setState(() {
        _status = '已连接，等待首帧…';
      });
    } on RemoteControlException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _status = '连接失败';
      });
      _scheduleAutoReconnect();
    }
  }

  // ------------------------------------------------------------- H.264 视频通路

  /// meta 里带 `codec:"h264"` 才建平台视图；否则保持 JPEG 路径。
  void _syncVideoPipeline(RemoteMeta meta) {
    if (!meta.isH264) {
      if (_video != null) _releaseVideo();
      return;
    }
    if (_video != null) return;
    final viewId = newRemoteVideoViewId();
    final factory = widget.videoControllerFactory;
    final video = factory != null
        ? factory(viewId: viewId, onStats: _onVideoStats, onError: _onVideoError)
        : PlatformRemoteVideoController(
            viewId: viewId,
            transport: MethodChannelRemoteVideoTransport(),
            onStats: _onVideoStats,
            onError: _onVideoError,
          );
    _video = video;
    _videoViewId = viewId;
    // 立刻注册 viewId：视频包可能早于 SurfaceView 就绪（Kotlin 侧会缓存）。
    unawaited(video.start());
  }

  /// 原生视图就绪：把建好之前到达的 CONFIG(SPS/PPS) 补投给 Kotlin。
  ///
  /// 首个 CONFIG 只会在编码器生命周期内出现一次，而 WS 上它几乎必然和 meta
  /// 同批到达（平台视图要等下一个 vsync）。不补投 → 解码器永远没有 csd → 黑屏。
  /// 同时补投完 CONFIG 后立刻要一个关键帧：首个 IDR 也可能早于视图到达而被丢，
  /// 被控端 `KEY_I_FRAME_INTERVAL=1` 意味着不主动要就要多黑最多 1 秒。
  void _onVideoViewReady() {
    if (_videoViewReady) return;
    _videoViewReady = true;
    final video = _video;
    final config = _pendingConfig;
    if (video != null && config != null) video.pushFrame(config);
    // 只发一次（视图创建时），复用既有 keyframe op；重连/重试会重置该标记。
    _requestKeyframe();
  }

  void _onVideoPacket(RemoteVideoPacket packet) {
    if (!mounted || _ending) return;
    final video = _video;
    if (packet.isConfig) _pendingConfig = packet;
    // 视图还没就绪时先把 CONFIG 存下来；其它包丢掉（没 csd 也没法解）。
    if (video == null || !_videoViewReady) {
      return;
    }
    // 关键：H.264 是 30–60fps，这里绝不能每帧 setState——否则每秒重建整棵子树。
    // 只做计数与推送，重建交给 onStats（秒级）和真正的状态变化（卡帧恢复）。
    video.pushFrame(packet);
    _videoPackets++;
    final wasStalled = _stalled;
    _stalled = false;
    // 「已出画」只能由 onStats(decoded>0) 判定：这里置真会在解码器还没 configure
    // 时谎报「实时画面」，用户看到的是纯黑。
    if (!wasStalled) return;
    setState(() {});
  }

  void _onVideoStats(RemoteVideoStats stats) {
    if (!mounted) return;
    final decoded = stats.decoded > 0;
    // 平台侧可能按固定节拍重复上报同一份统计：值没变就不重建。
    if (stats == _videoStats && decoded == _videoReady) return;
    _videoStats = stats;
    if (decoded && !_videoReady) {
      _videoReady = true;
      if (!_locked) _status = '实时画面';
    }
    // 统计只影响工具栏一行文字；平台按秒级上报，一次重建足够。
    setState(() {});
  }

  /// 被控端中途把视频通道降级成 JPEG（Go 发 `{"t":"video","codec":"jpeg"}`）。
  ///
  /// 必须切回 JPEG 通路：释放平台视图 + 恢复 JPEG 渲染，否则主控端永久黑屏。
  void _onVideoCodecChanged(RemoteVideoCodec codec, String? reason) {
    if (!mounted) return;
    if (codec == RemoteVideoCodec.h264) {
      // 反向升级：等被控端下一条 meta 重建平台视图即可。
      setState(() => _codecFallback = null);
      return;
    }
    _releaseVideo();
    setState(() {
      _codec = RemoteVideoCodec.jpeg;
      _codecFallback = reason;
      _status = '已切回 JPEG 画面';
    });
  }

  void _onVideoError(String code, String message) {
    if (!mounted) return;
    setState(() {
      _videoError = _videoErrorMessage(code, message);
    });
  }

  /// 中途回退 JPEG 的提示：带上被控端给的原因码，方便排障。
  String _fallbackMessage(String reason) {
    return reason.isEmpty ? '视频通道已失效，已切回 JPEG 画面。' : tr('视频通道已失效，已切回 JPEG 画面（{0}）。', [reason]);
  }

  /// 平台视图错误码 → 可读中文；未知 code 走通用文案（英文词条见 en_strings_c.dart）。
  String _videoErrorMessage(String code, String message) {
    // 原生 message 可能为空：空串交给词条里的「无附加信息」分支处理。
    switch (code) {
      case 'decoder_configure_failed':
        return tr('视频解码器初始化失败（{0}）：{1}', [code, message]);
      case 'decoder_frame_failed':
        return tr('视频解码出错，已尝试恢复画面（{0}）：{1}', [code, message]);
      case 'invalid_config':
        return tr('视频参数（SPS/PPS）无效，已忽略这一帧（{0}）：{1}', [code, message]);
      default:
        return tr('视频解码出错（{0}）', [code]);
    }
  }

  /// 原生触摸（已归一化）→ 既有 sendTouch 路径；复用同一套坐标/锁屏/通话门禁。
  void _onVideoTouch(String action, double x, double y) {
    final session = _session;
    if (session == null || _locked || _ending) return;
    final size = _contentSize();
    final rect = remoteContentRect(viewport: size, contentAspect: _aspectRatio);
    _sendTouch(action, 0, Offset(rect.left + x * rect.width, rect.top + y * rect.height), size);
  }

  /// 卡帧恢复：向被控端要一个关键帧（协议里的 `{"t":"keyframe"}`）。
  void _requestKeyframe() {
    final session = _session;
    if (session == null || _ending || !_isH264) return;
    session.sendKeyframe();
  }

  void _onFrame(RemoteFrame frame) {
    if (!mounted || _ending) return;
    _reconnectAttempts = 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    final minInterval = _maxFps > 0 ? (1000 ~/ _maxFps) : 200;
    if (_lastFrameAtMs != 0 && now - _lastFrameAtMs < minInterval) return;
    _lastFrameAtMs = now;
    setState(() {
      _jpeg = frame.jpeg;
      _frameWidth = frame.width;
      _frameHeight = frame.height;
      _seq = frame.seq;
      _stalled = false;
      if (!_locked) _status = '实时画面';
    });
  }

  void _onMeta(RemoteMeta meta) {
    if (!mounted) return;
    _syncVideoPipeline(meta);
    setState(() {
      if (meta.width > 0) _frameWidth = meta.width;
      if (meta.height > 0) _frameHeight = meta.height;
      if (meta.maxFps > 0) _maxFps = meta.maxFps;
      _locked = meta.locked;
      _codec = meta.codec;
      // H.264：编码尺寸优先，其次设备尺寸（meta.width/height 是 JPEG 通路字段）。
      if (meta.videoWidth > 0) _videoWidth = meta.videoWidth;
      if (meta.videoHeight > 0) _videoHeight = meta.videoHeight;
      if (meta.videoWidth <= 0 && meta.deviceWidth > 0) _videoWidth = meta.deviceWidth;
      if (meta.videoHeight <= 0 && meta.deviceHeight > 0) _videoHeight = meta.deviceHeight;
    });
  }

  void _onLockedChanged(bool locked) {
    if (!mounted) return;
    setState(() {
      _locked = locked;
      _status = locked ? '被控端已锁屏' : '实时画面';
    });
  }

  void _onStall(String message) {
    if (!mounted) return;
    setState(() => _stalled = true);
    // 卡帧很可能是丢了参考帧：主动要一个关键帧，让画面尽快恢复。
    if (_isH264) _requestKeyframe();
  }

  void _onClosed(String reason, String? message) {
    if (!mounted) return;
    final text = _closeMessage(reason, message);
    _releaseVideo();
    if (_shouldAutoReconnect(reason, message)) {
      setState(() {
        _error = text;
        _status = '已断开';
      });
      _scheduleAutoReconnect();
      return;
    }
    _cancelAutoReconnect();
    setState(() {
      if (text != null) _error = text;
      _status = '已断开';
    });
  }

  bool _shouldAutoReconnect(String reason, String? message) {
    if (_ending || !mounted) return false;
    switch (reason) {
      case 'eof':
      case 'socket_error':
      case 'first_frame_timeout':
        return true;
      case 'bye':
        final detail = (message ?? '').trim();
        if (detail.isEmpty) return true;
        return const {
          'write_error',
          'closed',
          'client_closed',
          'idle_timeout',
          'transport_error',
          'server_error',
        }.contains(detail);
      default:
        return false;
    }
  }

  void _cancelAutoReconnect() {
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _reconnectAttempts = 0;
  }

  void _scheduleAutoReconnect() {
    if (_ending || !mounted) return;
    if (_autoReconnectTimer?.isActive ?? false) return;
    _reconnectAttempts++;
    final shift = (_reconnectAttempts - 1).clamp(0, 4);
    final delayMs = (500 * (1 << shift)).clamp(500, 5000);
    setState(() {
      _status = '正在自动重连…';
      _error = tr('屏幕通道暂时中断，正在自动重连（第 {0} 次）…', [_reconnectAttempts]);
    });
    _autoReconnectTimer = Timer(Duration(milliseconds: delayMs), () async {
      _autoReconnectTimer = null;
      if (!mounted || _ending) return;
      await _reconnect(keepFrame: true, manual: false);
      if (!mounted || _ending) return;
      if (_error != null && _session == null) _scheduleAutoReconnect();
    });
  }

  String? _closeMessage(String reason, String? message) {
    switch (reason) {
      case 'local_stop':
        return null;
      case 'first_frame_timeout':
        return '被控端 5 秒内没有送来任何画面，请确认它仍在前台并已开启托管。';
      case 'eof':
      case 'bye':
        // 被控端的 bye 会带上机器可读的 reason（见 Go screenReason），映射成可执行提示。
        return _byeMessage(message);
      case 'remote_error':
        return '被控端报告错误${message == null || message.isEmpty ? '。' : '：$message'}';
      case 'socket_error':
        return '屏幕通道已断开：${message ?? '网络中断'}';
      default:
        return null;
    }
  }

  /// 被控端 bye 的 reason → 可读提示；未知 reason 原样附在后面，方便排障。
  /// 返回 null 表示不展示错误（例如用户自己点了「结束」）。
  String? _byeMessage(String? reason) {
    switch (reason) {
      case 'handler_unavailable':
        return '被控端无法采集屏幕（特权桥不可用或截图失败）。请确认被控端已完成 ADB/root 激活并正在托管。';
      case 'call_active':
        return '被控端正在通话，通话结束后才能远程控制。';
      case 'permission_revoked':
        return '被控端已撤销这台主控的远程控制权限。';
      case 'revoked':
        return '这台主控的授权已被被控端撤销。';
      case 'replaced':
        return '已有新的屏幕会话接管，本次远程控制已结束。';
      case 'idle_timeout':
        return '长时间没有操作，屏幕通道已自动关闭。';
      case 'host_stopped':
        return '被控端已停止托管，屏幕通道已关闭。';
      case 'client_stop':
        return null;
      case 'protocol_error':
        return '屏幕通道出现协议错误，已关闭。';
      default:
        return '被控端已结束屏幕共享${reason == null || reason.isEmpty ? '。' : '（$reason）'}';
    }
  }

  Future<void> _end() async {
    if (_ending) return;
    _ending = true;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    final session = _session;
    _session = null;
    if (session != null) await session.stop();
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/client/devices/${widget.hostId}');
    }
  }

  void _retry() {
    unawaited(_reconnect(keepFrame: false, manual: true));
  }

  Future<void> _reconnect({required bool keepFrame, required bool manual}) async {
    if (manual) _cancelAutoReconnect();
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    final session = _session;
    _session = null;
    if (session != null) unawaited(session.stop());
    _releaseVideo();
    _ending = false;
    setState(() {
      if (!keepFrame) {
        _jpeg = null;
        _seq = -1;
        _lastFrameAtMs = 0;
      }
      _stalled = false;
      _locked = false;
      _error = null;
      _codec = RemoteVideoCodec.jpeg;
      _codecFallback = null;
      _videoError = null;
      _videoPackets = 0;
      _videoStats = const RemoteVideoStats();
      _status = keepFrame ? '正在自动重连…' : '正在申请远程控制票据…';
    });
    await _boot();
  }

  // ------------------------------------------------------------------ 输入发送

  void _sendTouch(String action, int pointer, Offset local, Size viewport) {
    final session = _session;
    if (session == null || _locked || _ending) return;
    final rect = remoteContentRect(viewport: viewport, contentAspect: _aspectRatio);
    final point = mapRemoteTouch(local: local, contentRect: rect);
    // 黑边内的按下不下发，避免把 letterbox 当成设备边缘。
    if (!point.inside) return;
    session.sendTouch(action, id: pointer, x: point.x, y: point.y);
  }

  void _handlePointerDown(PointerDownEvent event) {
    if (_activePointers.isNotEmpty) return;
    _activePointers.add(event.pointer);
    _sendTouch('down', event.pointer, event.localPosition, _contentSize());
  }

  void _handlePointerMove(PointerMoveEvent event) {
    if (!_activePointers.contains(event.pointer)) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastMoveSentAtMs < 20) return;
    _lastMoveSentAtMs = now;
    _sendTouch('move', event.pointer, event.localPosition, _contentSize());
  }

  void _handlePointerUp(PointerUpEvent event) {
    if (!_activePointers.remove(event.pointer)) return;
    _sendTouch('up', event.pointer, event.localPosition, _contentSize());
  }

  void _handlePointerCancel(PointerCancelEvent event) {
    if (!_activePointers.remove(event.pointer)) return;
    _sendTouch('cancel', event.pointer, event.localPosition, _contentSize());
  }

  void _sendKey(String key) {
    final session = _session;
    if (session == null || _locked || _ending) return;
    session.sendKey(key);
  }

  Future<void> _openKeyboard() async {
    // 对话框动画期间控件仍会重建；立即 dispose 控制器会触发
    // “TextEditingController was used after being disposed”。这里交给 GC。
    final controller = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const TpText('发送文本到被控手机'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const TpText('文本会输入到被控端当前获得焦点的输入框；MVP 只保证 ASCII 字符。'),
            const SizedBox(height: 14),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 120,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: '要发送的文本', hintText: '例如：hello'),
              onSubmitted: (value) => Navigator.of(dialogContext).pop(value),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const TpText('取消')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const TpText('发送'),
          ),
        ],
      ),
    );
    if (submitted == null || submitted.isEmpty) return;
    final session = _session;
    if (session == null || _ending) return;
    session.sendText(submitted);
    if (mounted) showTpSnack(context, '已发送文本输入。');
  }

  // -------------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final device = controller.deviceById(widget.hostId);
    final alias = device?.alias ?? widget.hostId;
    return PopScope(
      canPop: !_fullscreen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _fullscreen) unawaited(_setFullscreen(false));
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0B1512),
        body: _fullscreen
            ? Stack(
                fit: StackFit.expand,
                children: [
                  _buildStage(),
                  SafeArea(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: SoftIconButton(
                          icon: Icons.fullscreen_exit_rounded,
                          tooltip: '退出全屏',
                          onDark: true,
                          onPressed: () => _setFullscreen(false),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            : SafeArea(
                child: Column(
                  children: [
                    TpPageHeader(
                      // 插值必须走 {0} 占位符：英文词条按整句命中，否则英文界面会残留中文。
                      title: tr('远程控制 {0}', [alias]),
                      eyebrow: '实时屏幕',
                      onBack: _end,
                      actions: [
                        SoftIconButton(
                          icon: Icons.fullscreen_rounded,
                          tooltip: '全屏',
                          onPressed: () => _setFullscreen(true),
                        ),
                      ],
                    ),
                    Expanded(child: _buildStage()),
                    // Web 上没有可用会话，工具栏只会是一排永远禁用的按钮，直接不渲染。
                    if (!kIsWeb) _buildToolbar(),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildStage() {
    // Web：不建会话、不显示重试（重试必然失败），只给明确的占位说明。
    if (kIsWeb) {
      return TpEmptyState(
        icon: Icons.desktop_access_disabled_rounded,
        title: 'Web 预览不支持远程屏幕控制',
        message: '远程屏幕需要 Android 主控端的原生 WebSocket 与 WebRTC 解码通道，请在 Android 主控端使用该功能。',
        actionLabel: '返回',
        onAction: _end,
      );
    }
    if (_error != null && !_hasPicture) {
      return TpEmptyState(
        icon: Icons.phonelink_erase_rounded,
        title: '无法远程控制',
        message: _error!,
        actionLabel: '重试',
        onAction: _retry,
      );
    }
    if (!_hasPicture) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            TpText(_status, style: const TextStyle(color: Color(0xFFB5D4CD))),
            // 刚回退到 JPEG、还没等到第一帧时，也要让用户看到「已回退」而不是干等。
            if (_codecFallback != null) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: _buildNotice(_fallbackMessage(_codecFallback!)),
              ),
            ],
            const SizedBox(height: 10),
            TextButton(onPressed: _end, child: const TpText('结束')),
          ],
        ),
      );
    }
    return Stack(
      children: [
        Positioned.fill(child: _buildScreen()),
        if (_locked) Positioned.fill(child: _buildLockedOverlay()),
        if (_stalled && !_locked)
          Positioned(
            left: 16,
            right: 16,
            top: 12,
            child: _buildNotice('画面暂时没有更新，可能正在等待被控端响应。'),
          ),
        if (_videoError != null)
          Positioned(
            left: 16,
            right: 16,
            top: _stalled && !_locked ? 60 : 12,
            child: _buildNotice(_videoError!),
          ),
        if (_error != null || _codecFallback != null)
          Positioned(
            left: 16,
            right: 16,
            bottom: 12,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_codecFallback != null) _buildNotice(_fallbackMessage(_codecFallback!)),
                if (_codecFallback != null && _error != null) const SizedBox(height: 8),
                if (_error != null) _buildNotice(_error!),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildScreen() {
    // 关键：把 Listener 放在 AspectRatio **里面**。AspectRatio 的 render box
    // 就是画面内容矩形（BoxFit.contain 的 letterbox 由它之外的空间承担），
    // 于是 event.localPosition 天然是相对内容矩形左上角的坐标，不需要再猜
    // Listener 与内容矩形的偏移。
    return Center(
      child: AspectRatio(
        aspectRatio: _aspectRatio,
        child: _isH264 ? _buildVideoScreen() : _buildJpegScreen(),
      ),
    );
  }

  /// H.264：平台视图自己处理触摸（onTouch 回传归一化坐标），外面再套一层
  /// Listener 只是为了拿到内容矩形尺寸做坐标换算，不下发 pointer 事件。
  Widget _buildVideoScreen() {
    return Listener(
      key: _screenKey,
      behavior: HitTestBehavior.opaque,
      child: RemoteVideoSurface(
        viewId: _videoViewId ?? '',
        controller: _video,
        onTouch: _onVideoTouch,
        onError: _onVideoError,
        onViewReady: _onVideoViewReady,
      ),
    );
  }

  Widget _buildJpegScreen() {
    return Listener(
      key: _screenKey,
      behavior: HitTestBehavior.opaque,
      onPointerDown: _handlePointerDown,
      onPointerMove: _handlePointerMove,
      onPointerUp: _handlePointerUp,
      onPointerCancel: _handlePointerCancel,
      child: Image.memory(
        _jpeg!,
        gaplessPlayback: true,
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
      ),
    );
  }

  /// 画面内容矩形的实际尺寸；拿不到（尚未布局）时按 1:1 处理。
  Size _contentSize() {
    final box = _screenKey.currentContext?.findRenderObject();
    if (box is RenderBox && box.hasSize && box.size.width > 0 && box.size.height > 0) {
      return box.size;
    }
    return const Size(1, 1);
  }

  Widget _buildLockedOverlay() {
    return Container(
      color: const Color(0xCC0B1512),
      alignment: Alignment.center,
      child: const Padding(
        padding: EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.lock_outline_rounded, size: 40, color: Color(0xFF8FBDB4)),
            SizedBox(height: 12),
            TpText(
              '被控端已锁屏，请在手机上解锁',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
            ),
            SizedBox(height: 6),
            TpText(
              '解锁后画面会自动恢复，输入在此期间不会下发。',
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFFB5D4CD), fontSize: 12.5),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildNotice(String message) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: const Color(0xE6142A25),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Row(
        children: [
          const Icon(Icons.info_outline_rounded, size: 15, color: Color(0xFF8FBDB4)),
          const SizedBox(width: 7),
          Expanded(
            child: TpText(
              message,
              style: const TextStyle(color: Color(0xFFDDF3EE), fontSize: 12.5, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    final enabled = !_locked && !_ending && _session != null;
    final width = _displayWidth;
    final height = _displayHeight;
    final sizeLabel = (width > 0 && height > 0) ? '$width×$height' : '—';
    final codecLabel = _isH264 ? 'H.264' : 'JPEG';
    // H.264 用平台视图上报的实时 fps；JPEG 只有被控端给的上限。
    final fpsLabel = _isH264
        ? (_videoReady ? '${_videoStats.fps} fps' : '—')
        : (_maxFps > 0 ? '≤$_maxFps fps' : '—');
    final bytesLabel = _isH264
        ? (_videoPackets == 0
            ? '—'
            : '$_videoPackets pkt${_videoStats.dropped > 0 ? ' / ${_videoStats.dropped} drop' : ''}')
        : (_jpeg == null ? '—' : '${(_jpeg!.length / 1024).toStringAsFixed(0)} KB');
    return Container(
      color: const Color(0xFF101F1B),
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TpText(
                  tr('{0} · {1} · 帧 {2} · {3} · {4} · {5}', [
                    // 状态本身也是文案：先翻译再插值，英文界面才不会残留中文。
                    tr(_status),
                    codecLabel,
                    _seq,
                    sizeLabel,
                    fpsLabel,
                    bytesLabel,
                  ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Color(0xFF8FBDB4), fontSize: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _ToolButton(
                icon: Icons.arrow_back_rounded,
                label: '返回',
                enabled: enabled,
                onTap: () => _sendKey('back'),
              ),
              _ToolButton(
                icon: Icons.home_rounded,
                label: 'Home',
                enabled: enabled,
                onTap: () => _sendKey('home'),
              ),
              _ToolButton(
                icon: Icons.crop_square_rounded,
                label: '最近任务',
                enabled: enabled,
                onTap: () => _sendKey('recents'),
              ),
              _ToolButton(
                icon: Icons.keyboard_alt_outlined,
                label: '键盘',
                enabled: enabled,
                onTap: _openKeyboard,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = enabled ? const Color(0xFFE9F7F3) : const Color(0xFF5C7A72);
    return Semantics(
      button: true,
      enabled: enabled,
      label: tr(label),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(14),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: color),
                const SizedBox(height: 4),
                TpText(label, style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
