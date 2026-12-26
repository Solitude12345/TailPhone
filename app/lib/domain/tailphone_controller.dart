import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../l10n/l10n.dart';
import 'media_session.dart';
import 'models.dart';
import 'native_bridge.dart';
import 'remote_control_session.dart';
import 'seed.dart';
import 'store.dart';

/// TailPhone 的纯 Dart 业务状态机。
///
/// 它不直接访问电话硬件：所有副作用通过窄接口 [NativeBridge] 交给 Android 原生层，
/// 音频 PCM 与节点私钥不会进入这里。构造函数可注入时钟与延迟，因此并发与超时
/// 规则不依赖真实设备即可确定性地驱动。
class TailPhoneController extends ChangeNotifier {
  TailPhoneController({
    required this.store,
    NativeBridge? nativeBridge,
    bool demoMode = true,
    DateTime Function()? clock,
    this.callConnectDelay = const Duration(milliseconds: 520),
    this.smsAcceptedDelay = const Duration(milliseconds: 320),
    this.smsReceiptDelay = const Duration(milliseconds: 1100),
    this.hostSwitchActivatedDelay = const Duration(milliseconds: 760),
    this.hostSwitchServiceDelay = const Duration(milliseconds: 620),
    this.hostActivationDelay = const Duration(milliseconds: 520),
    this.roleStepDelay = const Duration(milliseconds: 280),
    this.hangupDelay = const Duration(milliseconds: 160),
    this.tailnetCompleteDelay = const Duration(milliseconds: 300),
    this.remoteTicketTimeout = const Duration(seconds: 4),
    this.notificationAnswerTimeout = const Duration(seconds: 20),
  })  : _native = nativeBridge ?? DemoNativeBridge(),
        isDemo = demoMode,
        _clock = clock ?? DateTime.now;

  final KeyValueStore store;
  final NativeBridge _native;
  final DateTime Function() _clock;
  final bool isDemo;
  final Duration callConnectDelay;
  final Duration smsAcceptedDelay;
  final Duration smsReceiptDelay;
  final Duration hostSwitchActivatedDelay;
  final Duration hostSwitchServiceDelay;
  final Duration hostActivationDelay;
  final Duration roleStepDelay;
  final Duration hangupDelay;
  final Duration tailnetCompleteDelay;

  /// 远程控制票据（`remote_ticket`）等待超时；超时后清理 waiter 并返回失败。
  final Duration remoteTicketTimeout;

  /// 通知内「接听」免验证的等待上限：必须与原生 `AppLockPolicy.DEFAULT_ANSWER_TTL_MILLIS`
  /// 保持一致。这段时间里原生只显示不透明「正在接听…」并隐藏 FlutterView，所以放宽
  /// 上限不会泄露内容，只会降低「被控端接听较慢导致误回锁」的概率。
  final Duration notificationAnswerTimeout;

  bool _disposed = false;
  DeviceRole? _role;
  ThemePreference _themePreference = ThemePreference.system;
  AppLanguage _languagePreference = AppLanguage.system;
  int _roleGeneration = 0;
  int _idSequence = 0;
  int _deviceEventSequence = 0;
  int _outgoingCallSequence = 0;
  int _pairSequence = 0;
  final Random _random = Random.secure();

  TailnetStatus _tailnet = const TailnetStatus();
  List<TailPhoneDevice> _devices = [];
  List<IncomingCall> _incomingCalls = [];
  ActiveCall? _activeCall;
  List<SmsMessage> _messages = [];
  List<CallRecord> _callHistory = [];
  Map<String, int> _unread = {};
  final Map<String, DraftMessage> _drafts = {};
  HostSnapshot? _host;
  RoleSwitchProgress _switchProgress = const RoleSwitchProgress(step: RoleSwitchStep.idle);
  String? _recoveryNotice;
  String? _nativeActivationCommand;
  String? _nativeNodeHandle;
  TelephonyCapabilitySnapshot? _telephonyCapabilities;
  TailPhoneMediaSession? _media;
  /// 每台被控端最近一次 `status` 下发的 host TURN 凭据（仅主控侧语音媒体使用）。
  /// 值为 {'url': ..., 'username': ..., 'password': ...}；缺失/设备离线时移除。
  final Map<String, Map<String, String>> _voiceIceByHost = {};
  Timer? _hostSyncTimer;
  Timer? _hostEventTimer;
  Timer? _clientEventTimer;
  Timer? _clientRefreshTimer;
  Timer? _latencyTimer;
  bool _latencyMeasureInFlight = false;
  /// App 是否在前台。后台只保留事件轮询（短信/来电推送与断线重连），
  /// 停止状态/短信历史刷新与延迟测量，回到前台再立即补齐。
  bool _appInForeground = true;
  bool _nativeBackgroundPumpActive = false;
  Timer? _reconnectTimer;
  bool _reconnecting = false;
  bool _remoteFullscreen = false;
  String? _clientConnectionHandle;
  /// 当前原生控制面连接指向的 hostId（`_clientConnectionHandle` 为 null 时无意义）。
  /// 撤销配对时用它判断「要不要顺手把这条连接断掉」。
  String? _clientConnectionHostId;
  final Set<String> _smsHistoryCursors = {};
  bool _smsHistoryFetchedAll = false;

  // --------------------------------------------------- 远端系统通话记录（call_log）
  //
  // 被控端的系统通话记录只缓存在内存里，按 hostId 分组：它是被控端的隐私数据，
  // 主控只按需展示，不落盘、不进审计日志。
  /// 每台被控端已拉取到的系统通话记录（按时间倒序）。
  final Map<String, List<CallLogEntry>> _remoteCallLog = {};
  /// 每台被控端下一页的游标；空串表示已翻到底。
  final Map<String, String> _callLogCursor = {};
  /// 每台被控端是否还有下一页。
  final Map<String, bool> _callLogHasMore = {};
  /// 远端系统通话记录是否可用：权限不足或 op 不支持时置 false，界面静默回退本地记录。
  bool _callLogRemoteAvailable = false;
  /// 正在请求中的被控端：防止自动翻页与下拉刷新并发重复请求。
  final Set<String> _callLogFetching = {};
  /// 单页条数；与协议 CallLogRequest.limit 的上限（100）一致。
  static const int _callLogPageSize = 100;

  /// 已配对设备的直连信息（主机公钥 / 是否 LAN 式直连 / 地址），用于重启后自动重连。
  final Map<String, Map<String, Object?>> _clientLinks = {};

  /// 每台被控端最多保留一个 `remote_ticket` 等待者：后发请求覆盖先发请求。
  final Map<String, Completer<RemoteTicketResult>> _remoteTicketWaiters = {};

  // ----------------------------------------------------- 应用锁与隐私通知状态
  //
  // 生物识别/锁屏凭据的验证完全由原生 BiometricPrompt 负责；Dart 只镜像状态、
  // 驱动设置页与通知动作，从不自行判定验证是否通过。
  bool _appLockEnabled = false;
  bool _appLockStatusKnown = false;
  bool _appLockStrongAvailable = false;
  String? _appLockStrongCode;
  bool _notificationsEnabled = false;
  bool _postNotificationsGranted = false;
  bool _appLockBusy = false;
  bool _appLockRefreshInFlight = false;
  /// 只读诊断（原生 `AppLockPolicy.answerUnlockBlockedByKeyguard` 的镜像）：
  /// 最近一次通知内接听是否因为设备仍处于锁屏而没能解除应用锁。
  bool _answerUnlockBlockedByKeyguard = false;

  /// 仅通知内接听的来电：通话结束必须强制回锁并退后台（App 内发起的通话不设）。
  bool _lockAfterCall = false;
  bool _pendingCallEndLock = false;
  bool _endingCover = false;
  bool _callEndLockInProgress = false;
  Future<void>? _callEndLockFuture;

  /// 通话页首帧确认：通知内接听成功后等待 CallPage 真正展示再解除原生「正在接听…」。
  String? _notificationAnswerHostId;
  String? _notificationAnswerCallId;
  Timer? _notificationAnswerTimer;
  int _notificationAnswerSequence = 0;
  bool _confirmingNotificationUi = false;
  bool _openCallScreenPending = false;
  void Function()? _onOpenCallScreen;

  /// push 与 consumeCallAction 可能重复投递同一个 action；按 (action,hostId,callId) 幂等。
  final Set<String> _handledCallActions = {};

  /// 原生控制面调用：失败时返回 null，调用方决定是否降级或报错。
  Future<Map<String, Object?>?> _nativeCall(String method, [Map<String, Object?>? args]) {
    return _native.invoke(method, args);
  }

  /// 供设置页等 UI 直接调用原生能力（电池白名单、厂商自启动页等）。
  Future<Map<String, Object?>?> nativeInvoke(String method, [Map<String, Object?>? args]) {
    return _native.invoke(method, args);
  }

  /// 用户自填的 tailnet auth key。留空则节点走浏览器交互登录。
  String get authKey => _authKey;
  String _authKey = '';

  /// 局域网直连：跳过 tsnet，控制面直接监听 TCP（有 subnet router 或同网段时用）。
  bool get lanOnly => _lanOnly;
  bool _lanOnly = false;

  Future<void> setLanOnly(bool value) async {
    _lanOnly = value;
    await store.setString('tp.lanOnly', value ? '1' : '0');
    _audit(value ? '已切到局域网直连模式，托管不再依赖 Tailnet。' : '已切回 Tailnet 模式。');
    _safeNotify();
  }

  /// 系统 Tailnet 直连：主控端已经通过系统级 tailnet（如 Clash 内嵌 Tailscale）能到达被控端，
  /// 因此**不要求主控 App 自己入网**。被控端仍监听在 tsnet 节点上，但改用 LAN 式鉴权
  /// （一次性配对码 + 设备公钥签名），不做 WhoIs。
  bool get systemTailnet => _systemTailnet;
  bool _systemTailnet = false;

  Future<void> setSystemTailnet(bool value) async {
    _systemTailnet = value;
    await store.setString('tp.systemTailnet', value ? '1' : '0');
    _audit(value ? '已允许系统 Tailnet 主控直连（主控无需自行加入 Tailnet）。' : '已关闭系统 Tailnet 直连。');
    _safeNotify();
  }

  /// 主控端复用系统 tailnet：不要求 App 自己加入 Tailnet 也能配对/连接被控端。
  bool get systemTailnetClient => _systemTailnetClient;
  bool _systemTailnetClient = false;

  /// 主控端是否具备联网前提：App 自己的 tsnet 在线，或声明复用系统 tailnet。
  bool get tailnetReady => tailnetOnline || (_role == DeviceRole.client && _systemTailnetClient);

  /// 主控是否正在复用系统 Tailscale（不加入内置 tsnet 节点）。
  bool get usesSystemTailnetClient => _role == DeviceRole.client && _systemTailnetClient;

  /// 远程控制页进入沉浸式全屏时，客户端外壳隐藏顶部栏与底部导航，只保留远程画面。
  bool get remoteFullscreen => _remoteFullscreen;

  void setRemoteFullscreen(bool value) {
    if (_remoteFullscreen == value) return;
    _remoteFullscreen = value;
    _safeNotify();
  }

  Future<void> setSystemTailnetClient(bool value) async {
    _systemTailnetClient = value;
    await store.setString('tp.systemTailnetClient', value ? '1' : '0');
    await _native.invoke('setSystemTailnetClientMode', {'enabled': value});
    _audit(value ? '已启用系统 Tailnet 直连（主控不自行入网）。' : '已关闭系统 Tailnet 直连，恢复为 App 自行加入 Tailnet。');
    _safeNotify();
  }

  Future<void> setAuthKey(String value) async {
    _authKey = value.trim();
    await store.setString('tp.authKey', _authKey);
    _audit(_authKey.isEmpty ? '已清除 authKey，下次加入 Tailnet 走浏览器授权。' : '已保存 authKey，下次加入 Tailnet 将直接注册。');
    _safeNotify();
  }

  // ------------------------------------------------ client control-plane events

  /// 连接建立后开始拉取 Host 事件（呼叫状态、新短信、回执、媒体信令）。
  void _startClientEvents() {
    if (isDemo) return;
    _ensureClientEventTimer();
    _ensureClientRefreshTimers();
  }

  void _ensureClientEventTimer() {
    if (isDemo || _clientEventTimer != null) return;
    // 后台放慢本地事件轮询，降低 Flutter 唤醒频率；仍能及时处理短信/来电和断线重连。
    final interval = _appInForeground
        ? const Duration(milliseconds: 700)
        : const Duration(milliseconds: 1500);
    _clientEventTimer = Timer.periodic(interval, (_) {
      unawaited(_drainClientEvents());
    });
  }

  void _ensureClientRefreshTimers() {
    if (isDemo || !_appInForeground) return;
    // 定时刷新是实时事件的兜底：即使某条事件丢失，设备状态与短信也能在 15 秒内自愈。
    _clientRefreshTimer?.cancel();
    _clientRefreshTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (isDemo || _role != DeviceRole.client) return;
      if (!_devices.any((d) => d.online)) return;
      unawaited(requestHostState());
      // 定时轮询**绝不** restart。历史上这里写的是 restart: !_smsHistoryFetchedAll，
      // 结果是：分页链没翻完时每 15 秒就把整个收件箱从第一页重拉一遍（被控端每页
      // 100 条、逐页跨 Tailnet 往返），大收件箱下等于持续全量重传。
      // restart 只保留给三类显式路径：用户下拉刷新、角色切换、重连后重新同步。
      // 翻页未完成时本轮直接跳过，避免打断正在进行的翻页链。
      if (_smsHistoryFetchedAll) {
        unawaited(requestSmsHistory());
      }
    });
    _latencyTimer?.cancel();
    // 与 15 秒状态刷新同频即可；高频 ping 会让移动网络基带反复进入高功耗态。
    _latencyTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      unawaited(_measureClientLatency());
    });
    unawaited(_measureClientLatency());
  }

  /// 进入后台：停止状态/SIM/短信历史刷新和延迟 ping，只保留事件轮询维持连接与通知。
  void onAppPaused() {
    if (isDemo || _role != DeviceRole.client || !_appInForeground) return;
    _appInForeground = false;
    _clientRefreshTimer?.cancel();
    _clientRefreshTimer = null;
    _latencyTimer?.cancel();
    _latencyTimer = null;
    _clientEventTimer?.cancel();
    _clientEventTimer = null;
    // 不要等「已经连上」才启动原生泵：冷启动后用户可能在自动重连完成前就切到后台。
    // 之前这里用 `_clientConnectionHandle != null` 挡住，导致 autoReconnect 稍后完成时
    // 仍在后台却只启动 Dart 计时器，Flutter 挂起后彻底收不到通知。
    // 原生泵可以先启动并等待 Dart 建立连接；连上后它会直接 drain/ping，负责后台通知。
    unawaited(_enterNativeBackground());
  }

  Future<void> _enterNativeBackground() async {
    final result = await _nativeCall('setControllerBackgroundMode', {'background': true});
    if (_appInForeground || _role != DeviceRole.client) {
      // 原生调用返回前已经回到前台：撤销后台泵，避免继续在后台消费事件。
      await _nativeCall('setControllerBackgroundMode', {'background': false});
      return;
    }
    if (result?['ok'] == true) {
      _nativeBackgroundPumpActive = true;
    } else {
      // 旧原生桥不支持后台泵：退回低频 Dart 事件轮询，保证通知不丢。
      _nativeBackgroundPumpActive = false;
      _ensureClientEventTimer();
    }
  }

  void _stopClientEvents() {
    _clientEventTimer?.cancel();
    _clientEventTimer = null;
    _clientRefreshTimer?.cancel();
    _clientRefreshTimer = null;
    _latencyTimer?.cancel();
    _latencyTimer = null;
    _latencyMeasureInFlight = false;
  }

  /// 应用层 RTT：原生通过 Direct v3 ping/pong 测量，适配内置 tsnet、系统 Tailscale 与局域网直连。
  Future<void> _measureClientLatency() async {
    if (isDemo || _role != DeviceRole.client || _latencyMeasureInFlight) return;
    final hostId = _clientConnectionHostId;
    if (hostId == null || hostId.isEmpty) return;
    final device = deviceById(hostId);
    if (device == null || !device.online) return;
    _latencyMeasureInFlight = true;
    try {
      final result = await _nativeCall('clientPing', {'timeoutMs': 1500});
      final rtt = (result?['rttMs'] as num?)?.toInt();
      if (rtt == null || rtt <= 0) return;
      final current = deviceById(hostId);
      if (current == null || !current.online) return;
      final index = _devices.indexWhere((d) => d.hostId == hostId);
      if (index < 0) return;
      // 延迟是高频遥测，不在这里落盘；下一次正常持久化会带上最新值。
      _devices[index] = current.copyWith(latencyMs: rtt > 60000 ? 60000 : rtt);
      _safeNotify();
    } finally {
      _latencyMeasureInFlight = false;
    }
  }

  Future<void> _drainClientEvents() async {
    if (isDemo || _role != DeviceRole.client) return;
    final result = await _nativeCall('clientControlEvents', {'limit': 32});
    final events = result?['events'];
    if (events is! List || events.isEmpty) return;
    for (final raw in events) {
      if (raw is! String) continue;
      try {
        _handleControlEvent(jsonDecode(raw) as Map<String, Object?>);
      } catch (_) {
        // 单条事件格式异常不应打断轮询。
      }
    }
    _safeNotify();
  }

  // ------------------------------------------------ host control-plane events

  void _startHostTimers() {
    _hostSyncTimer?.cancel();
    _hostSyncTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      unawaited(syncHostState());
    });
    _hostEventTimer?.cancel();
    _hostEventTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      unawaited(_drainHostControlEvents());
    });
  }

  void _stopHostTimers() {
    _hostSyncTimer?.cancel();
    _hostSyncTimer = null;
    _hostEventTimer?.cancel();
    _hostEventTimer = null;
  }

  /// 被控端：排空控制面事件队列。Go 把 client 的命令以 "command" 事件入队，
  /// Kotlin 的 HostControlPlane.drainEvents 会执行电话桥并 RespondCommand。
  /// 必须持续排空该队列，否则 sms_history / sms_send / dial 都不会执行。
  Future<void> _drainHostControlEvents() async {
    if (isDemo || _role != DeviceRole.host) return;
    final result = await _nativeCall('hostControlEvents', {'limit': 32});
    final events = result?['events'];
    if (events is List && events.isNotEmpty) {
      _safeNotify();
    }
  }

  /// Go 侧事件结构：`{type: control|command|closed, data: <Direct v3 消息>}`。
  void _handleControlEvent(Map<String, Object?> event) {
    final type = event['type'] as String?;
    if (type == 'closed') {
      final conn = event['conn'] as String?;
      // 重连时旧连接的 closed 事件可能晚到；句柄不匹配就忽略，避免把新连接标成离线。
      if (conn != null && _clientConnectionHandle != null && conn != _clientConnectionHandle) {
        return;
      }
      _clientConnectionHandle = null;
      _clientConnectionHostId = null;
      _stopClientEvents();
      for (var i = 0; i < _devices.length; i++) {
        _voiceIceByHost.remove(_devices[i].hostId);
        _devices[i] = _devices[i].copyWith(
          online: false,
          quality: ConnectionQuality.unknown,
          latencyMs: 0,
        );
      }
      _safeNotify();
      _audit('与被控手机的连接已关闭，正在尝试重连。');
      _scheduleReconnect();
      return;
    }
    final data = event['data'];
    if (data is! Map) return;
    final op = data['op'] as String?;
    final args = data['args'];
    final argsMap = args is Map ? Map<String, Object?>.from(args) : const <String, Object?>{};
    final hostId = data['hostId'] as String?;
    final seqRaw = data['seq'];
    if (seqRaw is num && hostId != null) {
      final eventDevice = deviceById(hostId);
      final eventSeq = seqRaw.toInt();
      if (eventDevice != null && eventSeq > eventDevice.eventSeq) {
        _replaceDevice(eventDevice.copyWith(eventSeq: eventSeq, lastSyncCursor: 'seq:$eventSeq'));
      }
    }
    switch (op) {
      case 'call_state':
        _applyCallState(argsMap, hostId, data['callId'] as String?);
      case 'sms_received':
        _applyIncomingSms(argsMap, hostId);
      case 'sms_status':
        _applySmsStatus(argsMap, hostId);
      case 'result':
        _applyCommandResult(Map<String, Object?>.from(data), argsMap);
      case 'error':
        _applyControlError(Map<String, Object?>.from(data), argsMap);
      case 'sms_history':
        _applySmsHistory(argsMap, hostId);
      case 'call_log':
        _applyCallLog(argsMap, hostId);
      case 'status':
        _applyHostStatus(argsMap, hostId);
      case 'profiles':
        _applyHostProfiles(argsMap, hostId);
      case 'answer_sdp':
        final sdp = argsMap['sdp'] as String?;
        final sdpType = (argsMap['type'] as String?) ?? 'answer';
        final answerSession = data['sessionId'] as String?;
        if (sdp != null && (answerSession == null || _media?.sessionId == answerSession)) {
          unawaited(_media?.applyRemoteSdp(sdp, sdpType) ?? Future<void>.value());
        }
      case 'candidate':
        final candidate = argsMap['candidate'] as String?;
        final candidateSession = data['sessionId'] as String?;
        final indexRaw = argsMap['sdpMLineIndex'];
        final lineIndex = indexRaw is num ? indexRaw.toInt() : int.tryParse('$indexRaw');
        if (candidate != null &&
            candidate.isNotEmpty &&
            (candidateSession == null || _media?.sessionId == candidateSession)) {
          unawaited(
            _media?.addRemoteCandidate(
                  candidate,
                  sdpMid: argsMap['sdpMid'] as String?,
                  sdpMLineIndex: lineIndex,
                  usernameFragment: argsMap['usernameFragment'] as String?,
                ) ??
                Future<void>.value(),
          );
        }
      case 'media_ready':
        unawaited(_media?.setMuted(false) ?? Future<void>.value());
      case 'profile_update':
        _audit('被控手机号码状态已更新。');
      case 'remote_ticket':
        _applyRemoteTicket(argsMap, hostId);
      default:
        break;
    }
  }

  /// 被控端返回的远程控制票据。带 hostId 时只投递给匹配的等待者，
  /// 避免多台设备同时请求时串台；未带 hostId 时投递给唯一的等待者。
  void _applyRemoteTicket(Map<String, Object?> args, String? hostId) {
    if (_remoteTicketWaiters.isEmpty) return;
    final key = (hostId != null && _remoteTicketWaiters.containsKey(hostId))
        ? hostId
        : (_remoteTicketWaiters.length == 1 ? _remoteTicketWaiters.keys.first : null);
    if (key == null) return;
    final waiter = _remoteTicketWaiters.remove(key);
    if (waiter == null || waiter.isCompleted) return;
    final ticket = (args['ticket'] as String?) ?? '';
    final port = (args['port'] as num?)?.toInt() ?? 0;
    final path = ((args['path'] as String?) ?? '').trim();
    if (ticket.isEmpty || port <= 0) {
      waiter.complete(const RemoteTicketResult.failure('invalid_ticket', '被控端返回的远程控制票据不完整。'));
      return;
    }
    final expiresAt = (args['expiresAt'] as num?)?.toInt() ?? 0;
    if (expiresAt > 0 && expiresAt <= _clock().millisecondsSinceEpoch) {
      waiter.complete(const RemoteTicketResult.failure('ticket_expired', '远程控制票据已过期，请重试。'));
      return;
    }
    waiter.complete(
      RemoteTicketResult(
        ok: true,
        ticket: ticket,
        port: port,
        path: path.isEmpty ? '/' : path,
        expiresAtMs: expiresAt,
      ),
    );
  }

  void _scheduleReconnect() {
    if (isDemo || _role != DeviceRole.client || _reconnecting) return;
    if (_reconnectTimer?.isActive ?? false) return;
    _reconnectTimer = Timer(const Duration(seconds: 3), () async {
      if (_disposed || isDemo || _role != DeviceRole.client || _reconnecting) return;
      _reconnecting = true;
      var connected = false;
      try {
        await autoReconnect();
        connected = _devices.any((d) => d.online);
      } finally {
        _reconnecting = false;
      }
      if (!connected && !_disposed && _role == DeviceRole.client) {
        _scheduleReconnect();
      }
    });
  }

  /// 处理副作用命令的最终 result（与同步返回的 response 重复，但可能单独到达）。
  void _applyCommandResult(Map<String, Object?> data, Map<String, Object?> args) {
    final requestId = data['requestId'] as String?;
    final state = args['state'] as String?;
    if (requestId == null || requestId.isEmpty || state == null) return;
    final index = _messages.indexWhere((m) => m.requestId == requestId);
    if (index < 0) return;
    final message = _messages[index];
    if (state == 'succeeded') {
      if (message.status == SmsStatus.queued) {
        _updateMessage(message.copyWith(status: SmsStatus.sent, receiptAt: _clock()));
        _safeNotify();
      }
    } else if (state == 'failed') {
      final code = (args['code'] as String?) ?? '';
      final detail = (args['message'] as String?) ?? '';
      _updateMessage(message.copyWith(
        status: SmsStatus.failed,
        error: '$code $detail'.trim(),
      ));
      _audit('短信发送失败：$code $detail'.trim());
      _safeNotify();
    } else if (state == 'unknown') {
      final detail = (args['message'] as String?) ?? '结果未知';
      _updateMessage(message.copyWith(status: SmsStatus.unknown, error: detail));
      _audit('短信发送结果未知：$detail');
      _safeNotify();
    }
  }

  /// 处理 error 事件（读命令失败或旧协议的副作用错误），按 requestId 关联待发短信。
  void _applyControlError(Map<String, Object?> data, Map<String, Object?> args) {
    final code = (args['code'] as String?) ?? '';
    final message = (args['message'] as String?) ?? '';
    final requestId = (args['requestId'] as String?) ?? (data['requestId'] as String?) ?? '';
    if (requestId.isNotEmpty) {
      final index = _messages.indexWhere((m) => m.requestId == requestId);
      if (index >= 0) {
        final current = _messages[index];
        if (current.status.isPending) {
          _updateMessage(current.copyWith(
            status: SmsStatus.failed,
            error: '$code $message'.trim(),
          ));
        }
      }
    } else {
      // 控制面级的错误（如 remote_ticket 的 UNAUTHORIZED）没有 requestId：
      // 投递给等待中的远程控制票据请求，避免调用方只能等到超时、拿不到真实原因。
      _failPendingRemoteTicket(code, message);
    }
    _audit('被控端返回错误：$code $message'.trim());
    _safeNotify();
  }

  /// 把控制面错误映射成远程控制票据失败原因并唤醒等待者。
  void _failPendingRemoteTicket(String code, String message) {
    if (_remoteTicketWaiters.isEmpty) return;
    final mapped = switch (code) {
      'UNAUTHORIZED' => 'unauthorized',
      'DEVICE_NOT_PAIRED' => 'revoked',
      'UNAUTHENTICATED' => 'offline',
      'HANDLER_UNAVAILABLE' => 'unsupported',
      'OP_NOT_ALLOWED' => 'unsupported',
      _ => 'send_failed',
    };
    final text = switch (mapped) {
      'unauthorized' => '被控端未授予远程控制权限',
      'revoked' => '该设备的授权已撤销，请重新配对。',
      'offline' => '与被控手机的连接已失效，请重连后再试。',
      'unsupported' => '被控端版本过旧或未开启屏幕通道，请升级被控端后重试。',
      _ => message.isEmpty ? '被控端拒绝了远程控制请求。' : message,
    };
    for (final key in _remoteTicketWaiters.keys.toList(growable: false)) {
      final waiter = _remoteTicketWaiters.remove(key);
      if (waiter != null && !waiter.isCompleted) {
        waiter.complete(RemoteTicketResult.failure(mapped, text));
      }
    }
  }

  /// 从 clientSend 的 result 信封里取 dial 结果附带的 host callId。
  String? _callIdFromSendResponse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final env = jsonDecode(raw);
      if (env is! Map) return null;
      final args = env['args'];
      if (args is! Map) return null;
      final data = args['data'];
      if (data is! Map) return null;
      final id = data['callId'];
      return id is String && id.isNotEmpty ? id : null;
    } catch (_) {
      return null;
    }
  }

  /// 媒体路径文案：**只有真实 ICE 连通**时才断言走了中继。
  ///
  /// relay-only 策略在主控端（`media_session.dart` 的 `iceTransportPolicy: 'relay'`），
  /// 所以主控只提供 relay 候选，媒体必然经过被控端自身的 TURN 中继 + DTLS-SRTP。
  /// 但被提名的候选对是 relay(主控) ↔ host(被控端，它自己就是中继)，因此**不能**写
  /// `RELAY/RELAY`——那是错的。ICE 还没连通时更不能凭空断言，统一显示 `—`。
  static String _mediaPathFor(String iceState) =>
      iceState == 'connected' ? 'TURN relay · DTLS-SRTP' : '—';

  void _applyCallState(Map<String, Object?> args, [String? hostIdArg, String? callIdArg]) {
    // 协议 CallStateArgs 只有 state/direction/profileId/peer/reason；
    // hostId 与 callId 都在信封上（不在 args 里）。
    final hostId = hostIdArg ?? args['hostId'] as String?;
    final callId = callIdArg ?? args['callId'] as String?;
    final state = args['state'] as String?;
    if (hostId == null || callId == null || state == null) return;
    final device = deviceById(hostId);
    if (device == null) return;
    final peer = ((args['peer'] as String?) ?? (args['number'] as String?) ?? '').trim();
    // 被控端设置页「测试通知」发出的合成 call_state（callId 带 test- 前缀）：
    // 只驱动主控的系统通知，不进入真实来电列表/活动通话状态，也不影响真实电话。
    if (callId.startsWith('test-')) {
      if (state == 'ringing') {
        unawaited(_native.invoke('notifyCall', {
          'hostId': hostId,
          'callId': callId,
          'action': 'ring',
          'number': peer,
          'test': true,
        }));
        _audit('收到被控端的测试来电通知。');
      } else if (state == 'ended') {
        final missed = callId.startsWith('test-missed-');
        unawaited(_native.invoke('notifyCall', {
          'hostId': hostId,
          'callId': callId,
          'action': 'stop',
          'missed': missed,
          'test': true,
        }));
        _audit(missed ? '收到被控端的测试未接来电通知。' : '被控端的测试来电已结束。');
      }
      return;
    }
    switch (state) {
      case 'ringing':
        if (_incomingCalls.any((call) => call.hostId == hostId && call.callId == callId)) return;
        final requestedProfile = args['profileId'] as String?;
        final incomingSim = (requestedProfile != null ? device.simById(requestedProfile) : null) ??
            device.activeSims.firstOrNull ??
            device.sims.firstOrNull;
        _incomingCalls.add(
          IncomingCall(
            hostId: hostId,
            callId: callId,
            profileId: incomingSim?.id ?? requestedProfile ?? 'sim1',
            address: peer.isEmpty ? '未知号码' : peer,
            receivedAt: _clock(),
            eventSeq: device.eventSeq + 1,
          ),
        );
        unawaited(_native.invoke('notifyCall', {
          'hostId': hostId,
          'callId': callId,
          'action': 'ring',
          'number': peer,
        }));
        _audit('${device.alias} 有来电等待接听。');
      case 'active':
        final current = _activeCall;
        final isOutgoingOnHost = current != null &&
            current.hostId == hostId &&
            current.direction == CallDirection.outgoing;
        if (current != null && (current.callId == callId || isOutgoingOnHost)) {
          _activeCall = current.copyWith(
            callId: callId,
            phase: CallPhase.active,
            connectedAt: current.connectedAt ?? _clock(),
            iceState: 'connected',
            mediaPath: _mediaPathFor('connected'),
          );
          unawaited(_media?.setMuted(false) ?? Future<void>.value());
        }
      case 'ended':
        final wasRinging = _incomingCalls.any((call) => call.hostId == hostId && call.callId == callId);
        _incomingCalls.removeWhere((call) => call.hostId == hostId && call.callId == callId);
        final current = _activeCall;
        final matchesCurrent = current != null &&
            (current.callId == callId ||
                (current.hostId == hostId && current.direction == CallDirection.outgoing));
        if (matchesCurrent) {
          // 通知内接听的通话：先让原生遮罩并退后台，再清理 activeCall/媒体/通知。
          unawaited(_finishEndedCall(hostId, callId, device.alias));
        } else {
          // 未接通/已挂断的来电结束也要清掉系统通知，避免残留横幅。
          unawaited(_native.invoke('notifyCall', {
            'hostId': hostId,
            'callId': callId,
            'action': 'stop',
            // 仍处于待接听就被对端结束 → 记为未接来电，保留一条历史提醒。
            'missed': wasRinging,
          }));
        }
      default:
        break;
    }
  }

  void _applyIncomingSms(Map<String, Object?> args, String? hostId) {
    // 协议里 sms_received 的 args 是 {message: SmsRecord}（嵌套），hostId 在信封上。
    final nested = args['message'];
    final m = nested is Map ? Map<String, Object?>.from(nested) : args;
    final resolvedHostId = hostId ?? (m['hostId'] as String?);
    final body = m['body'] as String?;
    final address = (m['peer'] as String?) ?? (m['from'] as String?);
    if (resolvedHostId == null || body == null || address == null) return;
    final device = deviceById(resolvedHostId);
    if (device == null) return;
    final profileId = (m['profileId'] as String?) ??
        device.activeSims.firstOrNull?.id ??
        device.sims.firstOrNull?.id ??
        'sim1';
    final id = (m['smsId'] as String?) ?? _nextId('remote');
    if (_messages.any((message) => message.hostId == resolvedHostId && message.id == id)) return;
    // 被控端设置页「测试通知」的合成短信（test-sms-*）：只驱动系统通知，
    // 不写进真实收件箱、不增加未读数，也不影响真实短信会话。
    if (id.startsWith('test-sms-')) {
      unawaited(_native.invoke('notifyIncomingSms', {
        'hostId': resolvedHostId,
        'smsId': id,
      }));
      _audit('收到被控端的测试短信通知。');
      return;
    }
    final sim = device.simById(profileId);
    final ts = (m['timestampMs'] as num?)?.toInt();
    final message = SmsMessage(
      id: id,
      hostId: resolvedHostId,
      profileId: profileId,
      address: address,
      localNumber: sim?.number ?? '',
      body: body,
      timestamp: ts != null && ts > 0 ? DateTime.fromMillisecondsSinceEpoch(ts) : _clock(),
      incoming: true,
      status: SmsStatus.delivered,
    );
    _messages.add(message);
    final conversationKey = message.conversation.value;
    _unread[conversationKey] = (_unread[conversationKey] ?? 0) + 1;
    _audit('${device.alias} 收到新短信。');
    // 隐私横幅：只传内部标识，绝不把号码或正文交给原生通知。
    unawaited(_native.invoke('notifyIncomingSms', {
      'hostId': resolvedHostId,
      'smsId': id,
    }));
  }

  void _applySmsStatus(Map<String, Object?> args, String? hostId) {
    // 协议 SMSStatusArgs 字段名是 status（不是 state），并且没有 hostId。
    final smsId = args['smsId'] as String?;
    final state = (args['status'] as String?) ?? (args['state'] as String?);
    if (smsId == null || state == null) return;
    var index = _messages.indexWhere(
      (message) => (hostId == null || message.hostId == hostId) && message.id == smsId,
    );
    if (index < 0) {
      final requestId = args['requestId'] as String?;
      if (requestId != null && requestId.isNotEmpty) {
        index = _messages.indexWhere((message) => message.requestId == requestId);
      }
    }
    if (index < 0) return;
    final status = switch (state) {
      'submitted' => SmsStatus.sent,
      'delivered' => SmsStatus.delivered,
      'sent' => SmsStatus.sent,
      'failed' => SmsStatus.failed,
      _ => SmsStatus.unknown,
    };
    final detail = (args['detail'] as String?) ?? '';
    _messages[index] = _messages[index].copyWith(
      status: status,
      receiptAt: status == SmsStatus.sent || status == SmsStatus.delivered
          ? _clock()
          : _messages[index].receiptAt,
      error: status == SmsStatus.failed
          ? (detail.trim().isEmpty ? state : detail.trim())
          : _messages[index].error,
    );
  }

  /// 处理 Direct v3 `sms_history` 响应（SMSHistoryData）。
  void _applySmsHistory(Map<String, Object?> args, String? hostId) {
    final device = (hostId != null ? deviceById(hostId) : null) ?? _devices.firstOrNull;
    if (device == null) return;
    final rows = args['messages'];
    if (rows is! List) return;
    var added = 0;
    // 本次同步中新出现的 incoming 短信：交给原生按水位线判断哪些是离线期间
    // 错过的（首次运行只建立基线，不会把旧收件箱一次性刷成通知）。
    final newIncoming = <Map<String, Object?>>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final smsId = (row['smsId'] as String?) ?? '';
      if (smsId.isEmpty) continue;
      if (_messages.any((m) => m.hostId == device.hostId && m.id == smsId)) continue;
      final profileId = (row['profileId'] as String?) ?? device.sims.firstOrNull?.id ?? 'sim1';
      final sim = device.simById(profileId) ?? device.sims.firstOrNull;
      final ts = (row['timestampMs'] as num?)?.toInt() ?? 0;
      final peer = (row['peer'] as String?) ?? '';
      final body = (row['body'] as String?) ?? '';
      final direction = (row['direction'] as String?) ?? 'incoming';
      // 本机发出的短信先以 local-<...> 进入列表；历史刷新时库里的 sms-<dbId>
      // 是同一条，按 号码+正文+时间窗 去重，避免每 15 秒刷新就多出一份副本。
      if (direction == 'outgoing' && _hasLocalOutgoingCopy(device.hostId, peer, body, ts)) continue;
      final statusStr = (row['status'] as String?) ?? 'unknown';
      _messages.add(
        SmsMessage(
          id: smsId,
          hostId: device.hostId,
          profileId: sim?.id ?? profileId,
          address: peer,
          localNumber: sim?.number ?? '',
          body: body,
          timestamp: DateTime.fromMillisecondsSinceEpoch(ts),
          incoming: direction != 'outgoing',
          status: switch (statusStr) {
            'delivered' => SmsStatus.delivered,
            'sent' => SmsStatus.sent,
            'failed' => SmsStatus.failed,
            _ => SmsStatus.unknown,
          },
        ),
      );
      added++;
      if (direction != 'outgoing') {
        newIncoming.add(<String, Object?>{'smsId': smsId, 'timestampMs': ts});
      }
    }
    if (newIncoming.isNotEmpty) {
      unawaited(_native.invoke('notifyIncomingSmsFromHistory', {
        'hostId': device.hostId,
        'messages': newIncoming,
      }));
    }
    if (added > 0) {
      _messages.sort((a, b) => a.timestamp.compareTo(b.timestamp));
      _audit('已从 ${device.alias} 同步 $added 条短信记录。');
    }
    final hasMore = args['hasMore'] == true;
    final nextCursor = ((args['nextCursor'] as String?) ?? '').trim();
    if (!hasMore) {
      _smsHistoryFetchedAll = true;
    } else if (!_smsHistoryFetchedAll && nextCursor.isNotEmpty) {
      unawaited(requestSmsHistory(cursor: nextCursor));
    }
    _safeNotify();
  }

  bool _hasLocalOutgoingCopy(String hostId, String peer, String body, int timestampMs) {
    final at = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    return _messages.any((m) =>
        !m.incoming &&
        m.hostId == hostId &&
        m.address == peer &&
        m.body == body &&
        m.timestamp.difference(at).abs() <= const Duration(minutes: 3));
  }

  /// 处理 Direct v3 `call_log` 响应（CallLogData）。
  ///
  /// 逐条解析并跳过不合法记录：协议侧已经按行校验过，这里再兜一层是为了
  /// 让「一条坏记录」不会毁掉整页展示。同一 callId 只保留一次（下拉刷新
  /// 会重取第一页）。
  void _applyCallLog(Map<String, Object?> args, String? hostId) {
    final device = (hostId != null ? deviceById(hostId) : null) ?? _devices.firstOrNull;
    if (device == null) return;
    final rows = args['entries'];
    if (rows is! List) return;
    final cached = _remoteCallLog.putIfAbsent(device.hostId, () => <CallLogEntry>[]);
    var added = 0;
    for (final row in rows) {
      if (row is! Map) continue;
      final entry = CallLogEntry.fromWire(Map<String, Object?>.from(row), hostId: device.hostId);
      if (entry == null) continue;
      if (cached.any((existing) => existing.callId == entry.callId)) continue;
      cached.add(entry);
      added++;
    }
    cached.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final previousCursor = _callLogCursor[device.hostId] ?? '';
    final nextCursor = ((args['nextCursor'] as String?) ?? '').trim();
    final hasMore = args['hasMore'] == true && nextCursor.isNotEmpty;
    _callLogCursor[device.hostId] = hasMore ? nextCursor : '';
    _callLogHasMore[device.hostId] = hasMore;
    // 能收到响应就说明权限与 op 都可用：即使这一页是空的，也要解除回退。
    _callLogRemoteAvailable = true;
    if (added > 0) {
      _audit('已从 ${device.alias} 同步 $added 条系统通话记录。');
    }
    _safeNotify();
    // 自动翻完剩余页；与短信历史同策略，但只在用户进入记录页后才会被触发。
    // 游标没有前进说明被控端回的是同一页，继续翻只会死循环，直接停下。
    if (hasMore && nextCursor != previousCursor) {
      unawaited(requestCallLog(hostId: device.hostId));
    }
  }

  /// 清空远端系统通话记录的全部缓存（角色切换、重新初始化时调用）。
  ///
  /// 同时把可用性重置为 false：换角色/重连后必须由被控端的真实响应重新确认，
  /// 不能让上一轮会话的结论继续决定界面数据源。
  void _resetCallLogCache() {
    _remoteCallLog.clear();
    _callLogCursor.clear();
    _callLogHasMore.clear();
    _callLogFetching.clear();
    _callLogRemoteAvailable = false;
  }

  /// 向被控端请求短信历史（Direct v3 `sms_history`）；响应是异步事件 `sms_history`。
  /// cursor 为上一页的 nextCursor（短信库 _id）；首次/重连时可 restart 自动翻完所有页。
  Future<void> requestSmsHistory({String cursor = '', bool restart = false}) async {
    if (isDemo || _role != DeviceRole.client || _devices.isEmpty) return;
    final next = cursor.trim();
    if (restart) {
      _smsHistoryFetchedAll = false;
      _smsHistoryCursors.clear();
    }
    if (next.isNotEmpty && !_smsHistoryCursors.add(next)) return;
    final args = next.isEmpty ? '{}' : jsonEncode({'cursor': next});
    await _nativeCall('clientSend', {'op': 'sms_history', 'args': args});
  }

  /// 被控端设置页「测试通知」：由被控端向已连接主控广播一条测试事件
  /// （sms_received / call_state），验证从被控端到主控通知栏的完整链路。
  Future<Map<String, Object?>?> sendHostTestNotification(String kind) {
    return _nativeCall('hostTestNotification', {'kind': kind});
  }

  /// 远端系统通话记录是否可用。
  ///
  /// 只要被控端授予了 `call.log` 且实现了 `call_log`，这里就是 true；
  /// 权限不足或 op 不支持时静默置 false，界面回退到本地会话记录。
  bool get callLogRemoteAvailable => _callLogRemoteAvailable;

  /// 全部已缓存的远端系统通话记录（按时间倒序）。
  List<CallLogEntry> get remoteCallLog {
    final merged = <CallLogEntry>[];
    for (final entries in _remoteCallLog.values) {
      merged.addAll(entries);
    }
    merged.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return List.unmodifiable(merged);
  }

  /// 指定被控端的远端系统通话记录。
  List<CallLogEntry> remoteCallLogFor(String hostId) =>
      List.unmodifiable(_remoteCallLog[hostId] ?? const <CallLogEntry>[]);

  /// 向被控端请求系统通话记录（Direct v3 `call_log`）。
  ///
  /// 响应是异步控制事件 `call_log`（见 [_applyCallLog]），因此本方法只负责
  /// 发请求与维护游标。`hostId` 为空时使用当前唯一/首台设备，与状态事件同策略。
  ///
  /// 权限不足（`permission_denied`）或 op 不支持（`op_not_allowed` /
  /// `unsupported_operation`）属于**预期内的降级**：不弹错误，只把
  /// [_callLogRemoteAvailable] 置 false，让界面回退到本地会话记录。
  Future<CommandResult> requestCallLog({String? hostId, bool restart = false}) async {
    if (isDemo) {
      return const CommandResult.blocked('demo_mode', '预览模式没有真实的系统通话记录。');
    }
    if (_role != DeviceRole.client) {
      return const CommandResult.blocked('not_client', '只有主控可以读取被控端的系统通话记录。');
    }
    final device = (hostId != null ? deviceById(hostId) : null) ?? _devices.firstOrNull;
    if (device == null) {
      return const CommandResult.blocked('not_found', '尚未连接被控手机。');
    }
    if (!device.reachable) {
      return const CommandResult.blocked('host_offline', '被控手机当前离线，无法读取系统通话记录。');
    }
    // **不**用本机缓存的权限集合做前置拦截：设备权限快照只在配对时写入，升级前
    // 已配对的主控本地没有 call.log，用它拦截会导致即使被控端后来补授了权限也
    // 永远不发命令、永远回退本地记录。权限的权威来源是被控端：直接发请求，
    // 由 UNAUTHORIZED / permission_denied 之类的真实响应决定是否降级（见下方分支）。
    if (_callLogFetching.contains(device.hostId)) {
      // 已有一次请求在途（自动翻页或下拉刷新）：直接复用，不再发第二条命令。
      return const CommandResult.ok();
    }
    if (restart) {
      _remoteCallLog.remove(device.hostId);
      _callLogCursor.remove(device.hostId);
      _callLogHasMore.remove(device.hostId);
    }
    final cursor = _callLogCursor[device.hostId] ?? '';
    if (!restart && cursor.isEmpty && (_remoteCallLog[device.hostId]?.isNotEmpty ?? false)) {
      // 已经翻到底且缓存非空：增量轮询没有新页可拉，直接返回。
      return const CommandResult.ok();
    }
    final args = <String, Object?>{'limit': _callLogPageSize};
    if (cursor.isNotEmpty) args['cursor'] = cursor;
    _callLogFetching.add(device.hostId);
    try {
      final native = await _nativeCall('clientSend', {
        'op': 'call_log',
        'args': jsonEncode(args),
      });
      if (native == null) {
        // 原生桥不可用（老版本 APK / 预览桥）：按不可用降级，不打扰用户。
        _callLogRemoteAvailable = false;
        return const CommandResult.ok();
      }
      if (native['ok'] != true) {
        final code = _normalizeNativeCode(native['code']) ?? 'call_log_failed';
        if (_isCallLogUnavailableCode(code)) {
          _callLogRemoteAvailable = false;
          return const CommandResult.ok();
        }
        return CommandResult.blocked(
          code,
          _nonEmptyNativeMessage(native['message']) ?? '无法读取系统通话记录。',
        );
      }
      return const CommandResult.ok();
    } finally {
      _callLogFetching.remove(device.hostId);
    }
  }

  /// 这些错误码表示「被控端暂时提供不了系统通话记录」，属于可降级状态。
  static bool _isCallLogUnavailableCode(String code) {
    switch (code.toUpperCase()) {
      case 'PERMISSION_DENIED':
      case 'UNAUTHORIZED':
      case 'OP_NOT_ALLOWED':
      case 'UNSUPPORTED_OPERATION':
      case 'HANDLER_UNAVAILABLE':
      case 'UNSUPPORTED':
        return true;
      default:
        return false;
    }
  }

  /// 向被控端请求真实状态（电量/网络）与 SIM 列表，替换配对时的占位数据。
  Future<void> requestHostState() async {
    if (isDemo || _role != DeviceRole.client || _devices.isEmpty) return;
    await _nativeCall('clientSend', {'op': 'status', 'args': '{}'});
    await _nativeCall('clientSend', {'op': 'profiles', 'args': '{}'});
  }

  // ------------------------------------------------------------- 远程控制票据

  /// 被控端的屏幕通道地址（主机名/IP，不含端口）。端口与路径由票据给出。
  ///
  /// 优先用配对/重连时记下的直连地址（`tp.clientLinks.address`，即真正连上的
  /// `ip:port`），拿不到再退回设备快照里的 Tailnet IPv4。
  String? remoteControlAddressFor(String hostId) {
    final linkAddress = (_clientLinks[hostId]?['address'] as String?)?.trim() ?? '';
    final raw = linkAddress.isNotEmpty ? linkAddress : (deviceById(hostId)?.tailnetIp.trim() ?? '');
    if (raw.isEmpty) return null;
    // 去掉可能存在的端口（IPv4:port）；IPv6 需要方括号形式，这里不猜测。
    final host = raw.contains(':') ? raw.split(':').first : raw;
    return host.isEmpty ? null : host;
  }

  /// 向被控端申请一次性远程控制票据（Direct v3 `remote_ticket`）。
  ///
  /// 票据通过控制事件异步返回（`op == 'remote_ticket'`），因此这里挂一个
  /// Completer 并等待 [remoteTicketTimeout]；同一 host 只保留最新 waiter。
  Future<RemoteTicketResult> requestRemoteTicket(String hostId) async {
    if (_disposed) {
      return const RemoteTicketResult.failure('disposed', '应用状态已释放，请重新进入。');
    }
    if (isDemo) {
      return const RemoteTicketResult.failure('demo_mode', '演示模式没有真实的远程屏幕通道。');
    }
    if (_role != DeviceRole.client) {
      return const RemoteTicketResult.failure('not_client', '只有主控可以发起远程控制。');
    }
    final device = deviceById(hostId);
    if (device == null) {
      return const RemoteTicketResult.failure('not_found', '找不到这台设备，请返回设备列表重试。');
    }
    if (!device.authorized) {
      return const RemoteTicketResult.failure('revoked', '该设备的授权已撤销，请重新配对。');
    }
    if (!device.enabled) {
      return const RemoteTicketResult.failure('disabled', '该设备已被单独停用，请先启用。');
    }
    if (!device.online) {
      return const RemoteTicketResult.failure('offline', '被控手机当前离线，无法建立远程屏幕通道。');
    }
    // 这里**不**用本机缓存的权限集合拦截：`screen.control` 是「被控端授予主控」的权限，
    // 权威来源在被控端的 paired-client store，主控本地可能仍是配对时的旧快照。
    // 直接申请票据，由被控端的 UNAUTHORIZED 响应给出准确原因（见 _failPendingRemoteTicket）。
    // 后发请求覆盖先发请求：旧 waiter 立即失败，避免调用方永久挂起。
    final previous = _remoteTicketWaiters.remove(hostId);
    if (previous != null && !previous.isCompleted) {
      previous.complete(const RemoteTicketResult.failure('superseded', '已发起新的远程控制请求。'));
    }
    final waiter = Completer<RemoteTicketResult>();
    _remoteTicketWaiters[hostId] = waiter;
    // 先装 waiter 再发送：控制事件轮询与 clientSend 是并发的，若先发送再挂
    // waiter，极快的响应可能落在两次 await 之间而丢失。
    final sent = await _nativeCall('clientSend', {'op': 'remote_ticket', 'args': '{}'});
    if (_disposed) {
      _remoteTicketWaiters.remove(hostId);
      return const RemoteTicketResult.failure('disposed', '应用状态已释放，请重新进入。');
    }
    if (sent != null && sent['ok'] == false) {
      final code = (sent['code'] as String?) ?? 'send_failed';
      final message = (sent['message'] as String?) ?? '无法向被控端申请远程控制票据。';
      final removed = _remoteTicketWaiters.remove(hostId);
      if (removed != null && !removed.isCompleted) {
        removed.complete(RemoteTicketResult.failure(code, message));
      }
      // 竞态兜底：若票据恰好已经到达，以真实票据为准。
      if (waiter.isCompleted) return waiter.future;
      return RemoteTicketResult.failure(code, message);
    }
    try {
      return await waiter.future.timeout(remoteTicketTimeout);
    } on TimeoutException {
      return const RemoteTicketResult.failure('timeout', '申请远程控制票据超时，请确认被控端仍在前台。');
    } finally {
      if (identical(_remoteTicketWaiters[hostId], waiter)) {
        _remoteTicketWaiters.remove(hostId);
      }
    }
  }

  void _applyHostStatus(Map<String, Object?> args, String? hostId) {
    final device = (hostId != null ? deviceById(hostId) : null) ?? _devices.firstOrNull;
    if (device == null) return;
    final batteryRaw = (args['batteryPercent'] as num?)?.toInt();
    final battery = batteryRaw != null && batteryRaw >= 0 ? batteryRaw : device.batteryLevel;
    final charging = (args['charging'] as bool?) ?? device.charging;
    final network = ((args['network'] as String?) ?? '').trim();
    final model = ((args['deviceModel'] as String?) ?? '').trim();
    final os = ((args['deviceOs'] as String?) ?? '').trim();
    // 存储是可选的诊断信息：总量为 0（老被控端未上报）时保持未知，绝不显示 0 B。
    final storage = _parseStorage(args['storageTotalBytes'], args['storageFreeBytes']);
    // host TURN（relay-only）凭据：三字段齐全才保存，任一缺失/为空就清掉旧值。
    final turnUrl = ((args['turnUrl'] as String?) ?? '').trim();
    final turnUsername = (args['turnUsername'] as String?) ?? '';
    final turnPassword = (args['turnPassword'] as String?) ?? '';
    if (turnUrl.isNotEmpty && turnUsername.isNotEmpty && turnPassword.isNotEmpty) {
      _voiceIceByHost[device.hostId] = {
        'url': turnUrl,
        'username': turnUsername,
        'password': turnPassword,
      };
    } else {
      _voiceIceByHost.remove(device.hostId);
    }
    _replaceDevice(device.copyWith(
      batteryLevel: battery,
      charging: charging,
      networkLabel: network.isEmpty ? device.networkLabel : network,
      model: model.isEmpty ? device.model : model,
      osVersion: os.isEmpty ? device.osVersion : os,
      storageTotalBytes: storage?.$1 ?? device.storageTotalBytes,
      storageFreeBytes: storage?.$2 ?? device.storageFreeBytes,
      lastSeen: _clock(),
    ));
    _safeNotify();
  }

  /// 解析存储读数；不合法（缺失、负值、可用量超过总量）时返回 null，
  /// 由调用方保留上一个已知值。
  ///
  /// 协议侧已经校验过，这里再兜一层是为了让「老被控端不上报」「读数异常」
  /// 都落回「未知 / 上次已知」，而不是把 0 当成真实容量显示出来。
  static (int, int)? _parseStorage(Object? totalRaw, Object? freeRaw) {
    final total = (totalRaw as num?)?.toInt() ?? 0;
    final free = (freeRaw as num?)?.toInt() ?? 0;
    if (total <= 0 || free < 0 || free > total) return null;
    return (total, free);
  }

  /// 节点私钥的保护方式：`keystore` / `software-file` / `unavailable`。
  ///
  /// 原生返回其它取值时返回空串（尚未探测）：界面显示「未知」，不能替原生猜一个
  /// 更安全的值。三态必须严格区分——`unavailable` 是**已确认的故障**（旧明文身份
  /// 尚未迁移、或 Keystore 密文解不开），与「没探测」是两回事。
  static String _parseIdentityProtection(Object? raw) {
    final value = (raw is String ? raw : '').trim().toLowerCase();
    if (value == 'keystore' || value == 'software-file' || value == 'unavailable') {
      return value;
    }
    return '';
  }

  /// 身份保护失败原因。原生只回固定文案或异常消息（无 seed、无路径）；
  /// 这里再截断一次，避免异常消息把诊断页刷屏。
  static String _parseIdentityError(Object? raw) {
    final value = raw is String ? raw.trim() : '';
    if (value.length <= 200) return value;
    return '${value.substring(0, 200)}…';
  }

  /// 把原生 `getTailnetStatus` 里的身份保护字段写进 [TailnetStatus]。
  ///
  /// 三个字段必须一起处理：只更新「保护方式」而丢掉 `identityError` /
  /// `identityMigrationIncomplete`，诊断页就会把「身份不可用」显示成一个没有原因的
  /// 状态，用户无从判断该不该处理。
  static TailnetStatus _withIdentityFields(
    TailnetStatus status,
    Map<String, Object?> native,
  ) {
    return status.copyWith(
      identityProtection: _parseIdentityProtection(native['identityProtection']),
      identityError: _parseIdentityError(native['identityError']),
      identityMigrationIncomplete: native['identityMigrationIncomplete'] == true,
    );
  }

  void _applyHostProfiles(Map<String, Object?> args, String? hostId) {
    final device = (hostId != null ? deviceById(hostId) : null) ?? _devices.firstOrNull;
    if (device == null) return;
    final rows = args['profiles'];
    if (rows is! List || rows.isEmpty) return;
    final sims = <SimProfile>[];
    var index = 0;
    for (final row in rows) {
      if (row is! Map) continue;
      final id = (row['profileId'] as String?) ?? '';
      if (id.isEmpty) continue;
      final slotActive = (row['active'] as bool?) ?? false;
      final readyRaw = row['ready'];
      final ready = readyRaw is bool ? readyRaw : slotActive;
      final active = slotActive && ready;
      final rawNumber = ((row['phoneNumber'] as String?) ?? '').trim();
      final network = ((row['networkType'] as String?) ?? '').trim();
      final signalLevel = (row['signalLevel'] as num?)?.toInt();
      final signalDbm = (row['signalDbm'] as num?)?.toInt();
      sims.add(SimProfile(
        id: id,
        label: 'SIM ${index + 1}',
        slotIndex: (row['slot'] as num?)?.toInt() ?? index,
        carrier: ((row['carrier'] as String?) ?? '').trim(),
        // 只使用主机实际上报的号码；拿不到就留空显示「号码未知」，不复用配对阶段的占位号码。
        number: rawNumber,
        iccid: (row['iccidSuffix'] as String?) ?? '',
        active: active,
        signalLevel: signalLevel ?? 0,
        signalDbm: signalDbm ?? 0,
        networkType: network.isEmpty ? '未知' : network,
      ));
      index++;
    }
    if (sims.isEmpty) return;
    _replaceDevice(device.copyWith(sims: sims));
    _audit('已同步 ${device.alias} 的 SIM 信息（${sims.length} 张卡）。');
    _safeNotify();
  }

  static String _wirePermission(PermissionScope scope) => switch (scope) {
        PermissionScope.smsRead => 'sms.read',
        PermissionScope.smsSend => 'sms.send',
        PermissionScope.statusRead => 'status.read',
        PermissionScope.profileRead => 'profile.read',
        // Go 侧的权限白名单：status.read / profile.read / profile.switch /
        // sms.read / sms.send / call.control / media / diagnostics。
        // 拨号、接听、挂断都归 call.control；通话语音归 media。
        PermissionScope.dial => 'call.control',
        PermissionScope.callAudio => 'media',
        PermissionScope.callControl => 'call.control',
        // 系统通话记录：Go 侧 PermCallLog = "call.log"，与 screen.control 同策略，
        // 绝不进默认授予集合，必须由用户在被控端显式开启。
        PermissionScope.callLog => 'call.log',
        PermissionScope.profileSwitch => 'profile.switch',
        // 远程控制（屏幕 + 输入）：Go 侧权限白名单里的 screen.control。
        PermissionScope.remoteControl => 'screen.control',
      };

  static PermissionScope? _permissionFromWire(String value) => switch (value) {
        'sms.read' => PermissionScope.smsRead,
        'sms.send' => PermissionScope.smsSend,
        'status.read' => PermissionScope.statusRead,
        'profile.read' => PermissionScope.profileRead,
        'call.dial' => PermissionScope.dial,
        'call.audio' || 'media' => PermissionScope.callAudio,
        'call.control' => PermissionScope.callControl,
        'call.log' => PermissionScope.callLog,
        'sim.switch' || 'profile.switch' => PermissionScope.profileSwitch,
        'screen.control' || 'screen.capture' => PermissionScope.remoteControl,
    _ => null,
  };

  /// Go 侧 `call.control` 同时覆盖拨号与接听/挂断；解码时必须展开成两个 UI 权限，
  /// 否则主控端已授予通话控制却始终显示“拨打电话”未授权。
  static Set<PermissionScope> _permissionsFromWire(String value) {
    if (value == 'call.control') {
      return {PermissionScope.dial, PermissionScope.callControl};
    }
    final scope = _permissionFromWire(value);
    return scope == null ? const {} : {scope};
  }

  /// 新主控配对时默认申请的权限。读取设备状态与 SIM 资料是设备卡、号码页和
  /// 收件箱正常工作的前提；不把切卡（profile.switch）默认授予，需另行授权。
  /// 远程控制（screen.control）与系统通话记录（call.log）同样不进默认集合，
  /// 必须由用户在被控端显式开启。
  static const Set<PermissionScope> defaultControllerPermissions = {
    PermissionScope.smsRead,
    PermissionScope.smsSend,
    PermissionScope.statusRead,
    PermissionScope.profileRead,
    PermissionScope.dial,
    PermissionScope.callAudio,
    PermissionScope.callControl,
  };
  final List<({DateTime at, String text})> _auditLog = [];

  // ---------------------------------------------------------------- getters

  DeviceRole? get role => _role;
  ThemePreference get themePreference => _themePreference;
  AppLanguage get languagePreference => _languagePreference;
  TailnetStatus get tailnet => _tailnet;
  List<TailPhoneDevice> get devices => List.unmodifiable(_devices);
  List<IncomingCall> get incomingCalls => List.unmodifiable(_incomingCalls);
  ActiveCall? get activeCall => _activeCall;
  List<SmsMessage> get messages => List.unmodifiable(_messages);
  List<CallRecord> get callHistory => List.unmodifiable(_callHistory);
  HostSnapshot get host => _host!;
  RoleSwitchProgress get switchProgress => _switchProgress;
  String? get recoveryNotice => _recoveryNotice;
  List<({DateTime at, String text})> get audit => List.unmodifiable(_auditLog);

  int get onlineDeviceCount => _devices.where((d) => d.reachable).length;

  int get totalUnread => _unread.values.fold(0, (sum, value) => sum + value);

  int get pendingSendCount => _messages.where((m) => !m.incoming && m.status.isPending).length;

  bool get tailnetOnline => _tailnet.phase == TailnetPhase.online;

  ActiveInteractionSummary get activeInteractionSummary {
    return ActiveInteractionSummary(
      hasCall: _activeCall != null,
      hasIncoming: _incomingCalls.isNotEmpty,
      hasPendingSend: pendingSendCount > 0,
      hasProfileSwitch: _role == DeviceRole.host && (_host?.switchingSim ?? false),
    );
  }

  String get activationCommand =>
      _nativeActivationCommand ??
      "adb shell 'dumpsys deviceidle whitelist +app.tailphone.direct && "
      'appops set app.tailphone.direct RUN_ANY_IN_BACKGROUND allow && '
      '(content call --uri content://app.tailphone.direct.bridge --method status | grep -q activated=true || '
      '(am startservice -n app.tailphone.direct/.PrivilegeAnchor && '
      'nohup am instrument --no-restart -w app.tailphone.direct/.HostInstrumentation '
      "</dev/null >>/data/local/tmp/tailphone-host.log 2>&1 &))\x27";

  /// 最近一次由原生返回的电话能力快照；界面直接读取本 getter。
  ///
  /// 原生接口不可用（预览模式、老版本 APK）时回落到按激活阶段推导的保守视图，
  /// 这样界面永远有稳定的数据可渲染，也不会把「未探测」伪装成「不可用」。
  TelephonyCapabilitySnapshot get telephonyCapabilitySnapshot =>
      _telephonyCapabilities ?? _fallbackCapabilitySnapshot(_host?.activation);

  // --------------------------------------------------- 应用锁 / 隐私通知 API

  bool get appLockEnabled => _appLockEnabled;
  bool get appLockStatusKnown => _appLockStatusKnown;
  bool get notificationsEnabled => _notificationsEnabled;
  bool get postNotificationsGranted => _postNotificationsGranted;
  bool get appLockBusy => _appLockBusy;

  /// 只读诊断：最近一次通知内接听是否因为设备仍锁屏而未能解除应用锁。
  bool get answerUnlockBlockedByKeyguard => _answerUnlockBlockedByKeyguard;

  /// Dart 防御纵深：通知内接听的通话结束、原生回锁/退后台期间全屏不透明遮罩。
  bool get endingCover => _endingCover;

  /// App 层注入的导航回调：通知内接听成功后进入 `/client/call`。
  ///
  /// 冷启动时 `initialize()` 可能早于首个 Widget 构建完成接听；此时 navigation 会挂起，
  /// 等回调注入后立即执行（仍需在 10 秒确认窗口内）。
  void Function()? get onOpenCallScreen => _onOpenCallScreen;

  set onOpenCallScreen(void Function()? value) {
    _onOpenCallScreen = value;
    if (value != null && _openCallScreenPending) {
      _openCallScreenPending = false;
      value();
    }
  }

  static String? _normalizeNativeCode(Object? raw) {
    if (raw == null) return null;
    final text = raw.toString().trim();
    return text.isEmpty ? null : text;
  }

  static String? _nonEmptyNativeMessage(Object? raw) {
    if (raw is! String) return null;
    final text = raw.trim();
    return text.isEmpty ? null : text;
  }

  static bool _isPermanentNotificationDenial(String? code) {
    return code == 'permanently_denied' ||
        code == 'notifications_permanently_denied' ||
        code == 'notifications_blocked' ||
        code == 'post_notifications_denied' ||
        code == 'notifications_disabled';
  }

  /// 只合并响应里实际出现的字段；旧桥/预览桥只有 `{ok:true}` 时不会覆盖已知状态。
  void _applyAppLockExtras(Map<String, Object?> result) {
    if (result.containsKey('strongAvailable')) {
      _appLockStrongAvailable = result['strongAvailable'] == true;
    }
    if (result.containsKey('strongCode')) {
      _appLockStrongCode = _normalizeNativeCode(result['strongCode']);
    }
    if (result.containsKey('notificationsEnabled')) {
      _notificationsEnabled = result['notificationsEnabled'] == true;
    }
    if (result.containsKey('postNotificationsGranted')) {
      _postNotificationsGranted = result['postNotificationsGranted'] == true;
    }
    // 只读诊断：最近一次 confirmCallUiShown 是否因为设备仍锁屏而被拒绝解锁。
    // 只用于设置页提示，不参与任何判定。
    if (result.containsKey('answerUnlockBlockedByKeyguard')) {
      _answerUnlockBlockedByKeyguard = result['answerUnlockBlockedByKeyguard'] == true;
    }
  }

  static bool _statusLooksPresent(Map<String, Object?> result) {
    return result.containsKey('enabled') ||
        result.containsKey('strongAvailable') ||
        result.containsKey('notificationsEnabled') ||
        result.containsKey('postNotificationsGranted');
  }

  /// 从原生刷新应用锁/通知权限状态。原生桥不可用（null）时标记为未知并安全降级。
  Future<void> refreshAppLockStatus() async {
    if (_disposed || _appLockRefreshInFlight) return;
    _appLockRefreshInFlight = true;
    try {
      final result = await _nativeCall('getAppLockStatus');
      if (_disposed) return;
      if (result == null || result['ok'] == false) {
        if (_appLockStatusKnown) {
          _appLockStatusKnown = false;
          _safeNotify();
        }
        return;
      }
      _applyAppLockExtras(result);
      if (result.containsKey('enabled')) {
        _appLockEnabled = result['enabled'] == true;
      }
      _appLockStatusKnown = _statusLooksPresent(result);
      _safeNotify();
    } finally {
      _appLockRefreshInFlight = false;
    }
  }

  /// 开启应用锁。原生会弹系统 BiometricPrompt；只有 ok 才把 enabled 置为 true。
  Future<AppLockActionResult> enableAppLock() async {
    if (_appLockBusy) {
      return AppLockActionResult(
        ok: false,
        enabled: _appLockEnabled,
        code: 'busy',
        message: '正在处理应用锁设置，请稍候。',
        strongAvailable: _appLockStrongAvailable,
        strongCode: _appLockStrongCode,
      );
    }
    _appLockBusy = true;
    _safeNotify();
    try {
      final result = await _nativeCall('enableAppLock');
      if (_disposed) return AppLockActionResult(ok: false, enabled: _appLockEnabled, code: 'disposed');
      if (result == null) {
        return AppLockActionResult(
          ok: false,
          enabled: _appLockEnabled,
          code: 'native_unavailable',
          message: '当前环境不支持应用锁。',
          strongAvailable: _appLockStrongAvailable,
          strongCode: _appLockStrongCode,
        );
      }
      _applyAppLockExtras(result);
      final code = _normalizeNativeCode(result['code']);
      final message = _nonEmptyNativeMessage(result['message']);
      final succeeded = result['ok'] == true && result['enabled'] != false;
      if (succeeded) {
        _appLockEnabled = true;
        _appLockStatusKnown = true;
        _audit('已开启应用锁：离开 60 秒后再次进入、冷启动或锁屏需要验证。');
        return AppLockActionResult(
          ok: true,
          enabled: true,
          strongAvailable: _appLockStrongAvailable,
          strongCode: _appLockStrongCode,
        );
      }
      _audit('应用锁未开启。');
      return AppLockActionResult(
        ok: false,
        enabled: _appLockEnabled,
        code: code,
        message: message ??
            (code == 'cancelled' || code == 'auth_canceled'
                ? '已取消验证，应用锁未开启。'
                : '应用锁未开启，请重试。'),
        strongAvailable: _appLockStrongAvailable,
        strongCode: _appLockStrongCode,
      );
    } finally {
      _appLockBusy = false;
      if (!_disposed) _safeNotify();
    }
  }

  /// 关闭应用锁同样需要先通过原生验证；失败时保持原值。
  Future<AppLockActionResult> disableAppLock() async {
    if (_appLockBusy) {
      return AppLockActionResult(
        ok: false,
        enabled: _appLockEnabled,
        code: 'busy',
        message: '正在处理应用锁设置，请稍候。',
        strongAvailable: _appLockStrongAvailable,
        strongCode: _appLockStrongCode,
      );
    }
    _appLockBusy = true;
    _safeNotify();
    try {
      final result = await _nativeCall('disableAppLock');
      if (_disposed) return AppLockActionResult(ok: false, enabled: _appLockEnabled, code: 'disposed');
      if (result == null) {
        return AppLockActionResult(
          ok: false,
          enabled: _appLockEnabled,
          code: 'native_unavailable',
          message: '当前环境不支持应用锁。',
          strongAvailable: _appLockStrongAvailable,
          strongCode: _appLockStrongCode,
        );
      }
      _applyAppLockExtras(result);
      final code = _normalizeNativeCode(result['code']);
      final message = _nonEmptyNativeMessage(result['message']);
      final succeeded = result['ok'] == true && result['enabled'] != true;
      if (succeeded) {
        _appLockEnabled = false;
        _appLockStatusKnown = true;
        _audit('已关闭应用锁。');
        return AppLockActionResult(
          ok: true,
          enabled: false,
          strongAvailable: _appLockStrongAvailable,
          strongCode: _appLockStrongCode,
        );
      }
      _audit('应用锁未关闭。');
      return AppLockActionResult(
        ok: false,
        enabled: _appLockEnabled,
        code: code,
        message: message ?? '应用锁未关闭，请重试。',
        strongAvailable: _appLockStrongAvailable,
        strongCode: _appLockStrongCode,
      );
    } finally {
      _appLockBusy = false;
      if (!_disposed) _safeNotify();
    }
  }

  /// 请求 Android 13+ POST_NOTIFICATIONS；永久拒绝由上层再引导去系统通知设置。
  Future<NotificationPermissionResult> requestPostNotifications() async {
    final result = await _nativeCall('requestPostNotifications');
    if (result == null) {
      return const NotificationPermissionResult(
        granted: false,
        message: '当前环境无法请求通知权限。',
      );
    }
    final ok = result['ok'] != false;
    final granted = result['granted'] == true;
    final code = _normalizeNativeCode(result['code']);
    // 「POST 权限已授予但 App 级通知被系统关闭」：ok=false、granted=true、
    // notificationsEnabled=false、openSettings=true、code=notifications_blocked。
    final notificationsBlocked = code == 'notifications_blocked' ||
        (granted && result['notificationsEnabled'] == false);
    if (ok && granted && !notificationsBlocked) {
      _postNotificationsGranted = true;
      if (result.containsKey('notificationsEnabled')) {
        _notificationsEnabled = result['notificationsEnabled'] == true;
      }
      _safeNotify();
      return const NotificationPermissionResult(granted: true);
    }
    if (result.containsKey('granted')) _postNotificationsGranted = granted;
    if (result.containsKey('notificationsEnabled')) {
      _notificationsEnabled = result['notificationsEnabled'] == true;
    }
    final permanentlyDenied = result['permanentlyDenied'] == true ||
        result['permanent'] == true ||
        result['openSettings'] == true ||
        notificationsBlocked ||
        _isPermanentNotificationDenial(code);
    _safeNotify();
    return NotificationPermissionResult(
      granted: false,
      permanentlyDenied: permanentlyDenied,
      notificationsBlocked: notificationsBlocked,
      message: _nonEmptyNativeMessage(result['message']),
    );
  }

  Future<void> openBiometricSettings() async {
    await _nativeCall('openBiometricSettings');
  }

  Future<void> openNotificationSettings() async {
    await _nativeCall('openNotificationSettings');
  }

  // ------------------------------------------------- 通知来电动作 / 通话结束回锁

  /// 注册原生 push（`nativeCallAction`）。可重复调用；预览桥为空操作。
  void bindNativePushHandler() {
    final native = _native;
    if (native is CallActionPushSupport) {
      (native as CallActionPushSupport).setCallActionPushHandler(handleNativeCallAction);
    }
  }

  static Map<String, Object?>? _extractPendingCallAction(Map<String, Object?>? result) {
    if (result == null) return null;
    for (final key in const ['pendingAction', 'pending', 'callAction', 'action']) {
      final value = result[key];
      if (value is Map) {
        final action = Map<String, Object?>.from(value);
        if (action['action'] is String && action['hostId'] is String && action['callId'] is String) {
          return action;
        }
      }
    }
    if (result['action'] is String && result['hostId'] is String && result['callId'] is String) {
      return result;
    }
    return null;
  }

  /// 主动拉取原生暂存的来电动作（one-shot），兜底 push 早于 handler 注册的情况。
  Future<void> consumePendingCallAction() async {
    if (_disposed) return;
    final result = await _nativeCall('consumeCallAction');
    final pending = _extractPendingCallAction(result);
    if (pending == null) return;
    await handleNativeCallAction(pending);
  }

  /// 原生来电通知动作统一入口（push 与 pull 共用）：同一 action 只处理一次。
  Future<void> handleNativeCallAction(Map<String, Object?> args) async {
    if (_disposed) return;
    final action = (args['action'] as String?)?.trim().toLowerCase();
    final hostId = (args['hostId'] as String?)?.trim();
    final callId = (args['callId'] as String?)?.trim();
    if (action == null ||
        action.isEmpty ||
        hostId == null ||
        hostId.isEmpty ||
        callId == null ||
        callId.isEmpty) {
      return;
    }
    if (action != 'answer' && action != 'decline') return;
    final key = '$action|$hostId|$callId';
    if (!_handledCallActions.add(key)) return;
    if (_handledCallActions.length > 64) {
      _handledCallActions.remove(_handledCallActions.first);
    }
    if (action == 'answer') {
      await _handleNotificationAnswer(hostId, callId);
    } else {
      await _handleNotificationDecline(hostId, callId);
    }
  }

  Future<void> _handleNotificationDecline(String hostId, String callId) async {
    // 通知里的挂断/拒接由原生在后台完成并 push；Dart 只同步状态，绝不导航。
    if (incomingByKey(hostId, callId) == null) return;
    await declineCall(hostId, callId);
  }

  void _clearNotificationAnswerUiState() {
    _notificationAnswerTimer?.cancel();
    _notificationAnswerTimer = null;
    _notificationAnswerHostId = null;
    _notificationAnswerCallId = null;
    _openCallScreenPending = false;
  }

  Future<void> _cancelCallExemption() async {
    _clearNotificationAnswerUiState();
    await _nativeCall('cancelCallExemption');
  }

  /// 通知「接听」：校验来电真实存在后才 acceptCall；成功后进通话页并等首帧确认。
  /// 任一步失败/超时都调用 cancelCallExemption，留在原生锁态。
  Future<void> _handleNotificationAnswer(String hostId, String callId) async {
    if (incomingByKey(hostId, callId) == null) {
      await _cancelCallExemption();
      return;
    }
    // 通知接听获得的豁免只对这一通电话有效；下一通正常发起/接听不继承。
    if (!_callEndLockInProgress) {
      _pendingCallEndLock = false;
      _callEndLockFuture = null;
      _endingCover = false;
    }
    // 已有普通/通知接听的通话仍可能在后台活跃：失败时恢复原值，别把已有通知接听
    // 通话的强制回锁标志清掉，也别把普通通话错误标成需要回锁。
    final priorLockAfterCall = _lockAfterCall;
    _lockAfterCall = true;
    final seq = ++_notificationAnswerSequence;
    _clearNotificationAnswerUiState();
    _notificationAnswerHostId = hostId;
    _notificationAnswerCallId = callId;
    _notificationAnswerTimer = Timer(notificationAnswerTimeout, () {
      if (_disposed || seq != _notificationAnswerSequence) return;
      // 超时：作废这次接听确认，并恢复原生锁。
      _notificationAnswerSequence++;
      _clearNotificationAnswerUiState();
      unawaited(_cancelCallExemption());
      _audit('通知内接听超时，已恢复应用锁。');
      _safeNotify();
    });
    final result = await acceptCall(hostId, callId);
    if (_disposed) return;
    if (seq != _notificationAnswerSequence) {
      // 已超时/取消：若接听后来才成功，安全地结束它（会走强制回锁）。
      if (result.ok && _activeCall != null) unawaited(hangupActive());
      if (!result.ok && _activeCall == null) _lockAfterCall = false;
      return;
    }
    if (!result.ok) {
      _notificationAnswerSequence++;
      _clearNotificationAnswerUiState();
      _lockAfterCall = priorLockAfterCall;
      _audit('通知接听失败，已恢复应用锁。');
      await _cancelCallExemption();
      return;
    }
    final call = _activeCall;
    if (call == null || call.hostId != hostId || call.callId != callId) {
      // 接听过程中通话已经结束：结束路径（若有）负责回锁；这里只撤销豁免。
      await _cancelCallExemption();
      return;
    }
    if (_onOpenCallScreen == null) {
      _openCallScreenPending = true;
    } else {
      _onOpenCallScreen!.call();
    }
  }

  /// 通话页首帧/activeCall 已对应时调用：尽快通知原生解除「正在接听…」overlay。
  ///
  /// 只有通知内接听、且 activeCall (hostId, callId) 仍对应时才生效。
  /// 原生确认失败则撤销豁免、保持锁态。
  Future<bool> confirmCallUiShownForActiveCall() async {
    final hostId = _notificationAnswerHostId;
    final callId = _notificationAnswerCallId;
    if (hostId == null || callId == null) return true;
    final call = _activeCall;
    if (call == null || call.hostId != hostId || call.callId != callId) return false;
    if (_confirmingNotificationUi) return true;
    _confirmingNotificationUi = true;
    final result = await _nativeCall('confirmCallUiShown', {'hostId': hostId, 'callId': callId});
    _confirmingNotificationUi = false;
    if (_disposed) return false;
    if (_notificationAnswerHostId != hostId || _notificationAnswerCallId != callId) {
      // 确认期间已经超时/取消：不要重新确认；若原生已经解除遮罩则立刻收回豁免。
      if (result != null && result['ok'] == true) {
        await _cancelCallExemption();
      }
      return false;
    }
    if (result != null && result['ok'] == true) {
      _clearNotificationAnswerUiState();
      // 原生在解除成功时会清掉 answerUnlockBlockedByKeyguard；这里立刻回读一次，
      // 设置页那条「上次因锁屏未解锁」的提示才会随成功确认一起消失。
      unawaited(refreshAppLockStatus());
      _safeNotify();
      return true;
    }
    if (_normalizeNativeCode(result?['code']) == 'keyguard_locked') {
      // 契约 §7 的 fail-closed 设计：设备仍处于锁屏时原生**拒绝**解除应用锁
      // （返回 keyguard_locked，遮罩与 FlutterView 隐藏保持不变）。这不是失败，
      // 而是「还不到时候」：通话与通知接听状态全部保留，等设备解锁、App 回到
      // 前台时再由 [onAppResumed] 重新确认一次。
      //
      // 这里**不能**调用 _cancelCallExemption()：那会让原生立即回锁并弹一次
      // 生物识别，用户解锁后只能手动点遮罩。也不推进 _notificationAnswerSequence，
      // 否则重试会因为没有待确认状态而失效。
      //
      // Dart 侧的 20 秒定时器同样要停掉：它镜像的是原生 answer TTL，而锁屏
      // 期间用户根本无法操作界面；原生侧 `isAnswerExpired()` 仍会在 TTL 到点后
      // 自行回锁，fail-closed 兜底不受影响。
      _notificationAnswerTimer?.cancel();
      _notificationAnswerTimer = null;
      _audit('设备仍处于锁屏，解锁后将自动进入通话界面。');
      _safeNotify();
      return false;
    }
    _notificationAnswerSequence++;
    await _cancelCallExemption();
    return false;
  }

  /// 通知内接听的通话结束：先 await 原生遮罩+退后台，完成前不允许清理 activeCall。
  /// onCallEnded 对同一轮结束流程只调用一次；普通通话（_lockAfterCall=false）直接返回。
  Future<void> _lockAfterNotifiedCallEndIfNeeded() async {
    final existing = _callEndLockFuture;
    if (existing != null) {
      await existing;
      return;
    }
    if (!_lockAfterCall) return;
    _callEndLockFuture = _performCallEndLock();
    await _callEndLockFuture;
  }

  Future<void> _performCallEndLock() async {
    _pendingCallEndLock = true;
    _endingCover = true;
    _lockAfterCall = false;
    _callEndLockInProgress = true;
    _safeNotify();
    try {
      final result = await _native.invoke('onCallEnded');
      if (result == null || result['ok'] == false) {
        _audit('原生未能确认强制回锁，已请求取消通话豁免作为兜底。');
        await _native.invoke('cancelCallExemption');
      }
    } catch (_) {
      _audit('原生未能确认强制回锁，已请求取消通话豁免作为兜底。');
      try {
        await _native.invoke('cancelCallExemption');
      } catch (_) {}
    } finally {
      _callEndLockInProgress = false;
      if (!_disposed) _safeNotify();
    }
  }

  bool _matchesEndedCall(ActiveCall? current, String hostId, String callId) {
    return current != null &&
        (current.callId == callId ||
            (current.hostId == hostId && current.direction == CallDirection.outgoing));
  }

  /// `call_state ended` 的清理：通知内接听的通话必须先强制回锁再清 activeCall/媒体。
  Future<void> _finishEndedCall(String hostId, String callId, String alias) async {
    if (_matchesEndedCall(_activeCall, hostId, callId)) {
      await _lockAfterNotifiedCallEndIfNeeded();
      if (_matchesEndedCall(_activeCall, hostId, callId)) {
        await _media?.close();
        _media = null;
        _activeCall = null;
        _audit('$alias 的通话已结束。');
      }
    }
    await _native.invoke('notifyCall', {'hostId': hostId, 'callId': callId, 'action': 'stop'});
    _safeNotify();
  }

  /// App 回到前台：刷新锁状态并拉取可能错过的来电动作；回锁流程完成后撤掉 Dart 遮罩。
  Future<void> onAppResumed() async {
    await refreshAppLockStatus();
    await maybeRequestNotificationPermission();
    if (!_disposed && !_callEndLockInProgress && (_pendingCallEndLock || _endingCover)) {
      _pendingCallEndLock = false;
      _callEndLockFuture = null;
      _endingCover = false;
      _lockAfterCall = false;
      _safeNotify();
    }
    // 锁屏期间原生会以 keyguard_locked 拒绝解除应用锁；设备解锁、App 回到前台后
    // 自动再确认一次，用户不必手动点遮罩。必须在 consumePendingCallAction 之前：
    // 刚推来的新接听动作还没有 _notificationAnswerHostId，那条路径由通话页首帧确认。
    if (!_disposed && _notificationAnswerHostId != null && _activeCall != null) {
      await confirmCallUiShownForActiveCall();
    }
    await consumePendingCallAction();
    if (!_disposed && !isDemo && _role == DeviceRole.client && !_appInForeground) {
      _appInForeground = true;
      final usedNativePump = _nativeBackgroundPumpActive;
      _nativeBackgroundPumpActive = false;
      if (usedNativePump) {
        await _nativeCall('setControllerBackgroundMode', {'background': false});
        final status = await _nativeCall('clientStatus');
        if (status?['connected'] == true) {
          _clientConnectionHandle = (status?['connection'] as String?) ?? _clientConnectionHandle;
          final hostId = (status?['hostId'] as String?)?.trim() ?? '';
          if (hostId.isNotEmpty) _clientConnectionHostId = hostId;
          _clientEventTimer?.cancel();
          _clientEventTimer = null;
          _ensureClientEventTimer();
          _ensureClientRefreshTimers();
          // 先补放后台期间原生暂存的事件（短信/来电/状态），再立即全量补齐。
          await _drainClientEvents();
          unawaited(requestHostState());
          unawaited(requestSmsHistory(restart: true));
        } else {
          _clientConnectionHandle = null;
          _clientConnectionHostId = null;
          _stopClientEvents();
          for (var i = 0; i < _devices.length; i++) {
            _devices[i] = _devices[i].copyWith(
              online: false,
              quality: ConnectionQuality.unknown,
              latencyMs: 0,
            );
          }
          _safeNotify();
          _scheduleReconnect();
        }
      } else if (_clientConnectionHandle != null) {
        _clientEventTimer?.cancel();
        _clientEventTimer = null;
        _ensureClientEventTimer();
        _ensureClientRefreshTimers();
        // 回前台立即补齐后台期间可能错过的状态、短信历史与延迟。
        unawaited(requestHostState());
        unawaited(requestSmsHistory(restart: true));
      }
    }
    // 启动时被控端可能仍在自动恢复托管（或正处于网络切换），第一次 autoReconnect
    // 失败不能就此停在“离线”；前台保持退避重试，直到有设备恢复在线。
    if (!_disposed && !isDemo && _role == DeviceRole.client && !_devices.any((d) => d.online)) {
      _scheduleReconnect();
    }
  }

  /// 主控端首次进入前台时请求一次通知权限（只请求一次，之后交给设置页按钮）。
  ///
  /// 主控的全部提醒都走系统横幅：Android 13+ 没有 POST_NOTIFICATIONS 就一条横幅都不会出现，
  /// 而 `adb shell pm grant` 在 Android 17 上会因缺 GRANT_RUNTIME_PERMISSIONS 失败，所以
  /// 必须由 App 自己弹一次系统对话框。用户拒绝后不再打扰（设置页仍可手动再开）。
  Future<void> maybeRequestNotificationPermission() async {
    if (_disposed || isDemo || _role != DeviceRole.client) return;
    if (store.getString('tp.notifyPrompted') == '1') return;
    if (_postNotificationsGranted) return;
    // 状态未知（旧原生桥 / 尚未拿到 status）时不弹，避免在拿不到结果时反复打扰。
    if (!_appLockStatusKnown) return;
    final result = await requestPostNotifications();
    // 只有确实把系统对话框弹出来过（或已被永久拒绝 / 通知被系统关闭）才记账：
    // Activity 尚未就绪时原生会返回 no_activity，那种情况要留到下次再试。
    if (result.granted || result.permanentlyDenied || result.notificationsBlocked) {
      await store.setString('tp.notifyPrompted', '1');
    }
  }

  // ------------------------------------------------------------ initialization

  Future<void> initialize() async {
    final now = _clock();
    final journal = store.getString('tp.role_switch_journal');
    var storedRole = DeviceRoleX.fromWire(store.getString('tp.role'));
    Map<String, Object?>? nativeSnapshot;
    if (!isDemo) {
      final snap = await _native.invoke('getSnapshot');
      if (snap != null && snap['ok'] != false) {
        nativeSnapshot = snap;
        final command = snap['activationCommand'];
        if (command is String && command.trim().isNotEmpty) {
          _nativeActivationCommand = command;
        }
        // 正式构建由 Android RoleStore 作为角色权威来源，避免两套偏好不一致。
        storedRole = DeviceRoleX.fromWire(snap['role'] as String?);
      }
    }
    final storedTheme = store.getString('tp.theme');
    _themePreference = ThemePreference.values.firstWhere(
      (value) => value.name == storedTheme,
      orElse: () => ThemePreference.system,
    );
    _languagePreference = AppLanguage.fromStored(store.getString('tp.language'));
    _lanOnly = store.getString('tp.lanOnly') == '1';
    _systemTailnet = store.getString('tp.systemTailnet') == '1';
    _systemTailnetClient = store.getString('tp.systemTailnetClient') == '1';
    AppL10n.setPreference(_languagePreference);
    if (!isDemo) {
      // 让原生主控通知与服务知道当前使用系统 Tailscale，而不是等待内置 tsnet 登录。
      await _native.invoke('setSystemTailnetClientMode', {'enabled': _systemTailnetClient});
    }

    _seedClientState(now);
    _seedHostState(now);

    if (journal != null && journal.isNotEmpty) {
      // 进程在切换途中被杀：下次启动先进入未托管，不重放任何副作用。
      _roleGeneration++;
      _role = null;
      _tailnet = const TailnetStatus();
      _host = _host?.copyWith(hosting: false, clearPairingSession: true, pendingPairs: const []);
      _recoveryNotice = '上次角色切换没有完成。远程托管已关闭，相关会话与通知已清理，请重新选择本机角色。';
      _switchProgress = const RoleSwitchProgress(
        step: RoleSwitchStep.failed,
        message: '检测到中断的角色切换，已安全回退为未托管状态。',
      );
      await store.remove('tp.role');
      await store.remove('tp.role_switch_journal');
      await store.remove('tp.tailnet');
      await _native.invoke('setRole', {'role': null});
    } else {
      _role = storedRole;
      if (_role == null) {
        _tailnet = const TailnetStatus();
      } else {
        _restoreTailnet();
      }
    }

    if (!isDemo) {
      // 正式构建只从原生服务获取真实线路，不在 Dart 侧注入或伪造演示数据。
      _devices = [];
      _voiceIceByHost.clear();
      _messages = [];
      _callHistory = [];
      _resetCallLogCache();
      _incomingCalls = [];
      _unread = {};
      _activeCall = null;
      _drafts.clear();
      // 主机侧同样不能残留 seed 的演示数据：SIM/型号/电量/节点身份全部等待真实来源
      // （refreshHostSims / 原生 Tailnet 状态）填入。
      _host = _host?.copyWith(
        sims: const [],
        name: '本机',
        model: '',
        osLabel: '',
        batteryLevel: -1,
        charging: false,
        nodeId: '',
        nodeIp: '',
        nodeName: _tailnet.nodeName,
      );
    }
    if (!isDemo && _role == DeviceRole.host) {
      final activation = _parseActivation(nativeSnapshot?['activation'] as String?);
      _host = _host?.copyWith(
        hosting: nativeSnapshot?['hosting'] == true && activation.canHost,
        activation: activation,
        activationMessage: (nativeSnapshot?['activationMessage'] as String?) ??
            _activationMessageFor(activation),
        authorizedDevices: const [],
        pendingPairs: const [],
        clearPairingSession: true,
      );
    }

    // 偏好里可能记着「节点在线」，但重启后原生节点已经不存在；先把它重建出来，
    // 否则开启托管时原生会因空 nodeHandle 拒绝，托管随即自动回滚。
    await _reattachNativeNode();

    // 电话能力清单决定界面能显示哪些能力、哪些通道可用，启动时先取一次。
    await refreshTelephonyCapabilities();

    // 被控角色需要立刻拿到真实订阅，而不是演示数据。未托管时原生会回
    // host_service_not_running，这里静默忽略，界面另行提示。
    if (!isDemo && _role == DeviceRole.host) {
      await refreshHostSims();
    }

    // 无人值守：上次开启托管后用户没有手动取消 → 退出重进 / 进程重启后自动恢复托管。
    if (!isDemo &&
        _role == DeviceRole.host &&
        store.getString('tp.hostWanted') == '1' &&
        !(_host?.hosting ?? false)) {
      unawaited(setHosting(true));
    }
    // 原生已自动恢复托管（开机 / 进程重启）→ 启动被控端事件轮询（排空命令队列）。
    if (!isDemo && _role == DeviceRole.host && (_host?.hosting ?? false)) {
      _startHostTimers();
    }

    // 恢复已配对的设备列表与连接信息；主控端启动后自动重连，不需要重新扫码。
    _restorePersistedClientState();
    if (!isDemo && _role == DeviceRole.client) {
      unawaited(autoReconnect());
    }

    _safeNotify();

    // 应用锁/通知状态与可能早于 handler 注册的来电动作（push 与 pull 兜底）。
    await refreshAppLockStatus();
    await maybeRequestNotificationPermission();
    await consumePendingCallAction();
  }

  void _seedClientState(DateTime now) {
    final seed = buildSeedData(now);
    _devices = List.of(seed.devices);
    _messages = List.of(seed.messages);
    _unread = Map.of(seed.unread);
    _callHistory = List.of(seed.callHistory);
    _incomingCalls = isDemo ? List.of(seed.incomingCalls) : [];
    _activeCall = null;
    _drafts.clear();
  }

  void _seedHostState(DateTime now) {
    final seed = buildSeedData(now);
    _host = seed.host.copyWith(
      activation: ActivationPhase.requiresActivation,
      hosting: false,
      clearPairingSession: true,
      pendingPairs: seed.host.pendingPairs,
    );
  }

  void _restoreTailnet() {
    final raw = store.getString('tp.tailnet');
    if (raw != null) {
      try {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        final phase = TailnetPhase.values.firstWhere(
          (value) => value.name == map['phase'],
          orElse: () => TailnetPhase.unjoined,
        );
        _tailnet = TailnetStatus(
          phase: phase,
          nodeName: (map['nodeName'] as String?) ?? _defaultNodeName,
          nodeIp: map['nodeIp'] as String?,
          message: phase == TailnetPhase.online ? '已恢复持久化节点身份，无需重新登录。' : null,
        );
        return;
      } catch (_) {
        // 损坏的偏好不应阻止应用恢复，回落到未登录。
      }
    }
    _tailnet = TailnetStatus(
      phase: TailnetPhase.unjoined,
      nodeName: _defaultNodeName,
      message: '加入同一个 Tailnet 后，才能发现并连接其他设备。',
    );
  }

  String get _defaultNodeName =>
      _role == DeviceRole.host ? (_host?.nodeName ?? 'tailphone-home') : 'tailphone-main';

  /// 进程重启后把原生 tsnet 节点重新建起来。
  ///
  /// 偏好里的 `tp.tailnet` 只是 Dart 侧的记忆，而 Go 桥的节点表是**进程内**的：
  /// 应用重启（或设备重启）后节点就没了，但界面仍会显示「节点在线」。
  /// 此时 `hostStartControl` 会拿到空 nodeHandle 而被原生拒绝，托管开启后立刻自动回滚
  /// （表现为点了「开始托管」又弹回未托管），`clientConnect` 也一样连不上。
  ///
  /// 这里用 `getTailnetStatus`（原生侧只 ensureNode + 读状态）重建节点并取回 nodeHandle。
  ///
  /// **不能用 `joinNetwork`**：它内部会调用 tsnet 的 `StartLoginInteractive`，那会强制生成
  /// 新的 node key，控制面就把这台机器当成全新设备、回一个 authURL，于是每次启动都被要求
  /// 重新授权（logcat：`LoginInteractive -> regen=true` / `Generating a new nodekey`）。
  /// 已入网的节点应当用磁盘里的身份自动重连。
  ///
  /// 如果重建失败或没能回到在线，就如实降级状态，不要让界面继续谎报「节点在线」。
  Future<void> _reattachNativeNode() async {
    if (isDemo || _role == null) return;
    if (_tailnet.phase != TailnetPhase.online) return;
    final nodeName = _tailnet.nodeName.isEmpty ? _defaultNodeName : _tailnet.nodeName;
    Map<String, Object?>? native;
    try {
      native = await _native.invoke('getTailnetStatus');
    } catch (_) {
      native = null;
    }
    final handle = native?['nodeHandle'] as String?;
    if (native == null || native['ok'] == false) {
      // 原生桥不可用：保持偏好里的状态不变，交给后续操作报错。
      return;
    }
    if (handle != null && handle.isNotEmpty) {
      _nativeNodeHandle = handle;
    }
    // 节点刚建好时 backend 会短暂停在 NeedsLogin，随后才自动重连；给它一点时间，
    // 免得把「正在重连」误判成「需要重新登录」。
    for (var i = 0; i < 5; i++) {
      final state = _parseTailnetPhase(native?['state'] as String?);
      final authUrl = native?['authUrl'] as String?;
      if (state == TailnetPhase.online || (authUrl != null && authUrl.isNotEmpty)) break;
      await _wait(const Duration(milliseconds: 600));
      final next = await _native.invoke('getTailnetStatus');
      if (next == null) break;
      native = next;
    }
    final settled = native;
    // 只有原生真的回了状态字段时才据此改写本地状态；否则（例如桩实现只回 ok）
    // 不动偏好，避免把「在线」误降级。
    if (settled == null || settled['state'] == null) return;
    final phase = _parseTailnetPhase(settled['state'] as String?);
    if (phase == TailnetPhase.online) {
      final ip = settled['nodeIp'] as String? ?? _tailnet.nodeIp;
      _tailnet = _withIdentityFields(
        _tailnet.copyWith(
          nodeIp: ip,
          message: '节点身份已恢复并回到在线。',
        ),
        settled,
      );
      _host = _host?.copyWith(
        nodeIp: ip ?? _host?.nodeIp ?? '',
        nodeName: _tailnet.nodeName,
      );
      await _persistTailnet();
      return;
    }
    final authUrl = settled['authUrl'] as String?;
    if (authUrl == null || authUrl.isEmpty) {
      // 既没上线也没有新的授权地址：多半还在重连，保留原状态，别吓用户去重新授权。
      _tailnet = _tailnet.copyWith(message: '节点身份已恢复，正在重连 Tailnet。');
      return;
    }
    _tailnet = _withIdentityFields(
      TailnetStatus(
        phase: phase == TailnetPhase.error ? TailnetPhase.error : TailnetPhase.awaitingAuthorization,
        nodeName: nodeName,
        nodeIp: settled['nodeIp'] as String?,
        authUrl: authUrl,
        message: (settled['message'] as String?) ?? '节点身份已恢复，正在等待 Tailnet 授权。',
      ),
      settled,
    );
    await _persistTailnet();
  }

  Future<void> _persistTailnet() async {
    await store.setString(
      'tp.tailnet',
      jsonEncode({
        'phase': _tailnet.phase.name,
        'nodeName': _tailnet.nodeName,
        'nodeIp': _tailnet.nodeIp,
      }),
    );
  }

  void _audit(String text) {
    _auditLog.insert(0, (at: _clock(), text: text));
    if (_auditLog.length > 80) _auditLog.removeRange(80, _auditLog.length);
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _hostSyncTimer?.cancel();
    _hostSyncTimer = null;
    _hostEventTimer?.cancel();
    _hostEventTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _stopClientEvents();
    _notificationAnswerTimer?.cancel();
    _notificationAnswerTimer = null;
    unawaited(_media?.close() ?? Future<void>.value());
    _disposed = true;
    super.dispose();
  }

  // -------------------------------------------------------------- theme & role

  Future<void> setThemePreference(ThemePreference preference) async {
    _themePreference = preference;
    await store.setString('tp.theme', preference.name);
    _safeNotify();
  }

  /// 界面语言：跟随系统（默认）或固定中文/英文。切换后立即重建界面。
  Future<void> setLanguagePreference(AppLanguage language) async {
    _languagePreference = language;
    AppL10n.setPreference(language);
    await store.setString('tp.language', language.code);
    _safeNotify();
  }

  Future<CommandResult> chooseRole(DeviceRole target) async {
    if (_switchProgress.inProgress) {
      return const CommandResult.blocked('switching', '正在切换角色，请稍候。');
    }
    if (_role != null) {
      if (_role == target) return const CommandResult.ok('本机已在使用该角色。');
      return switchRole(target);
    }
    _roleGeneration++;
    _role = target;
    _voiceIceByHost.clear();
    _recoveryNotice = null;
    _switchProgress = const RoleSwitchProgress(step: RoleSwitchStep.idle);
    final now = _clock();
    _tailnet = TailnetStatus(
      phase: TailnetPhase.unjoined,
      nodeName: target == DeviceRole.host ? 'tailphone-home' : 'tailphone-main',
      message: '加入同一个 Tailnet 后，才能发现并连接其他设备。',
    );
    if (target == DeviceRole.client) {
      _seedClientState(now);
      if (!isDemo) {
        _devices = [];
        _messages = [];
        _callHistory = [];
        _resetCallLogCache();
        _incomingCalls = [];
        _unread = {};
      }
    } else {
      _seedHostState(now);
      if (!isDemo) {
        // 被控角色下不留演示 SIM；真实订阅紧接着从原生读取。
        _host = _host?.copyWith(authorizedDevices: const [], sims: const []);
        await refreshHostSims();
      }
    }
    await store.setString('tp.role', target.wireName);
    await store.remove('tp.tailnet');
    final nativeResult = await _native.invoke('setRole', {'role': target.wireName});
    if (!isDemo && (nativeResult == null || nativeResult['ok'] == false)) {
      _role = null;
      _tailnet = const TailnetStatus();
      await store.remove('tp.role');
      _safeNotify();
      return CommandResult.blocked(
        (nativeResult?['code'] as String?) ?? 'native_unavailable',
        (nativeResult?['message'] as String?) ?? '原生角色服务未能启用所选角色，本机保持未托管。',
      );
    }
    _audit(target == DeviceRole.client
        ? '已选择主控角色，远程托管保持关闭。'
        : '已选择被控角色，等待电话能力授权与主控确认。');
    _safeNotify();
    return const CommandResult.ok();
  }

  Future<CommandResult> switchRole(DeviceRole target) async {
    if (_role == target) return const CommandResult.ok('本机已在使用该角色。');
    if (_switchProgress.inProgress) {
      return const CommandResult.blocked('switching', '正在切换角色，请稍候。');
    }
    final from = _role;
    if (from == null) return chooseRole(target);
    final blocker = _switchBlocker();
    if (blocker != null) {
      return CommandResult.blocked('active_operations', blocker);
    }

    final generation = ++_roleGeneration;
    final journal = '${from.wireName}:${target.wireName}';
    await store.setString('tp.role_switch_journal', journal);
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.checking,
      from: from,
      to: target,
      message: '已确认没有进行中的通话、切卡或未决短信。',
    );
    _safeNotify();
    await _wait(roleStepDelay);

    if (!_isAlive(generation)) return _switchInterrupted(target);
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.stoppingOldRole,
      from: from,
      to: target,
      message: '停止接收新命令，关闭旧角色的会话、媒体与通知。',
    );
    _role = null;
    _activeCall = null;
    _voiceIceByHost.clear();
    unawaited(_media?.close() ?? Future<void>.value());
    _media = null;
    _incomingCalls = [];
    _host = _host?.copyWith(
      hosting: false,
      simSwitchPhase: SimSwitchPhase.idle,
      clearPairingSession: true,
      pendingPairs: const [],
    );
    await _native.invoke('cancelAllNotifications');
    await _native.invoke('setHosting', {'enabled': false});
    await _native.invoke('setCallAudio', {'muted': true, 'speakerOn': false});
    _safeNotify();
    await _wait(roleStepDelay);

    if (!_isAlive(generation)) return _switchInterrupted(target);
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.cleaning,
      from: from,
      to: target,
      message: from == DeviceRole.host
          ? '已断开远程会话并停用特权桥；重新启用托管前需要再次激活。'
          : '已结束主控监听与媒体资源，保留本机 Tailnet 节点登录。',
    );
    if (from == DeviceRole.host) {
      _host = _host?.copyWith(
        activation: ActivationPhase.requiresActivation,
        activationMessage: '切换角色后需要重新确认电话能力与授权范围。',
        hosting: false,
      );
    }
    await _native.invoke('revokeAllBusinessSessions');
    _safeNotify();
    await _wait(roleStepDelay);

    if (!_isAlive(generation)) return _switchInterrupted(target);
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.enablingNewRole,
      from: from,
      to: target,
      message: target == DeviceRole.client
          ? '启用主控角色，恢复所有已配对线路的快照。'
          : '启用被控角色；远程托管保持关闭，直到你重新激活并确认授权。',
    );
    _role = target;
    _host = _host?.copyWith(hosting: false);
    await store.setString('tp.role', target.wireName);
    final nativeResult = await _native.invoke('setRole', {'role': target.wireName});
    if (!isDemo && (nativeResult == null || nativeResult['ok'] == false)) {
      return _switchInterrupted(
        target,
        message: (nativeResult?['message'] as String?) ?? '原生角色服务拒绝启用目标角色，本机已回退为未托管。',
      );
    }
    if (!isDemo && target == DeviceRole.host) {
      // 切到被控后立刻刷新真实订阅，避免沿用上一角色残留的演示号码。
      _host = _host?.copyWith(sims: const []);
      await refreshHostSims();
    }
    _audit('角色已由${from.title}切换为${target.title}，旧资源已回收。');
    _safeNotify();
    await _wait(roleStepDelay);

    if (!_isAlive(generation)) return _switchInterrupted(target);
    await store.remove('tp.role_switch_journal');
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.done,
      from: from,
      to: target,
      message: target == DeviceRole.client
          ? '已切换为主控。现在可以管理其他手机。'
          : '已切换为被控。请确认电话能力状态，再开启托管。',
    );
    _safeNotify();
    return const CommandResult.ok('角色切换完成。');
  }

  Future<CommandResult> _switchInterrupted(DeviceRole target, {String? message}) async {
    _role = null;
    await store.remove('tp.role');
    await store.remove('tp.role_switch_journal');
    _switchProgress = RoleSwitchProgress(
      step: RoleSwitchStep.failed,
      to: target,
      message: message ?? '角色切换被中断，本机保持未托管状态。',
    );
    _safeNotify();
    return CommandResult.blocked('switch_interrupted', message ?? '角色切换被中断，本机保持未托管状态。');
  }

  String? _switchBlocker() {
    if (_activeCall != null || _incomingCalls.isNotEmpty) {
      return '当前有通话或待接来电。请先接听或拒接、结束通话，再切换角色。';
    }
    if (pendingSendCount > 0) {
      return '还有未确认结果的短信。请等待回执或核实结果后再切换，系统不会自动重发。';
    }
    if (_role == DeviceRole.host && (_host?.switchingSim ?? false)) {
      return '号码正在切换中。请等待激活与业务注册结果后再切换角色。';
    }
    return null;
  }

  bool _isAlive(int generation) =>
      !_disposed && generation == _roleGeneration;

  Future<void> _wait(Duration duration) async {
    if (duration == Duration.zero) return;
    await Future<void>.delayed(duration);
  }

  // ------------------------------------------------------------------- tailnet

  Future<CommandResult> joinTailnet({String? nodeName}) async {
    if (_role == null) return const CommandResult.blocked('no_role', '请先选择本机角色。');
    if (tailnetOnline) {
      return const CommandResult.ok('节点已登录或正在完成授权。');
    }
    final name = (nodeName?.trim().isNotEmpty ?? false)
        ? nodeName!.trim()
        : (_tailnet.nodeName.isNotEmpty ? _tailnet.nodeName : _defaultNodeName);
    final generation = _roleGeneration;
    _tailnet = TailnetStatus(
      phase: TailnetPhase.awaitingAuthorization,
      nodeName: name,
      message: '正在向 Tailscale 控制平面申请节点登录地址…',
    );
    _safeNotify();

    // authKey 由用户在设置里填写；留空则走浏览器交互登录。
    final authKey = (store.getString('tp.authKey') ?? _authKey).trim();
    var native = await _native.invoke('joinNetwork', {
      'nodeName': name,
      'authKey': authKey,
    });
    if (!_isAlive(generation)) return _switchInterrupted(_role ?? DeviceRole.client);
    // tsnet 是异步的：joinNetwork 立刻返回时 authUrl 往往还没生成。
    // 轮询一段时间，等授权地址出现（或节点直接上线），再决定界面显示什么。
    if (!isDemo && native != null && native['ok'] != false) {
      final needsPoll = (native['authUrl'] as String?)?.isEmpty ?? true;
      if (needsPoll) {
        for (var i = 0; i < 20; i++) {
          await _wait(const Duration(milliseconds: 800));
          if (!_isAlive(generation)) return _switchInterrupted(_role ?? DeviceRole.client);
          final status = await _native.invoke('getTailnetStatus');
          if (status == null || status['ok'] == false) break;
          native = status;
          final authUrl = status['authUrl'] as String?;
          final state = status['state'] as String?;
          if ((authUrl != null && authUrl.isNotEmpty) || state == 'online') break;
        }
      }
    }
    if (!_isAlive(generation)) return _switchInterrupted(_role ?? DeviceRole.client);
    if (native != null && native['ok'] != false) {
      _nativeNodeHandle = native['nodeHandle'] as String? ?? _nativeNodeHandle;
      final phase = _parseTailnetPhase(native['state'] as String?);
      _tailnet = _withIdentityFields(
        TailnetStatus(
          phase: phase,
          nodeName: name,
          nodeIp: native['nodeIp'] as String?,
          authUrl: native['authUrl'] as String?,
          message: (native['message'] as String?) ??
              (phase == TailnetPhase.online ? 'Tailnet 节点已在线。' : '请先在系统浏览器完成 Tailnet 登录，再返回确认。'),
        ),
        native,
      );
      if (phase == TailnetPhase.online) {
        await store.setString('tp.tailnet', jsonEncode({
          'phase': phase.name,
          'nodeName': name,
          'nodeIp': _tailnet.nodeIp,
        }));
      }
      _safeNotify();
      // 拿到授权地址就主动唤起系统浏览器；用户关掉浏览器回来还能再点「重新登录」。
      final authUrl = _tailnet.authUrl;
      if (authUrl != null && authUrl.isNotEmpty && authKey.isEmpty) {
        unawaited(_native.invoke('openAuthUrl', {'url': authUrl}));
      }
      return const CommandResult.ok();
    }
    if (native != null && native['ok'] == false && !isDemo) {
      _tailnet = TailnetStatus(
        phase: TailnetPhase.error,
        nodeName: name,
        message: (native['message'] as String?) ?? 'Tailnet 节点启动失败，请检查诊断信息。',
      );
      _safeNotify();
      return CommandResult.blocked('tailnet_error', _tailnet.message ?? 'Tailnet 节点启动失败。');
    }
    if (!isDemo && native == null) {
      _tailnet = TailnetStatus(
        phase: TailnetPhase.error,
        nodeName: name,
        message: 'Android 原生 Tailnet 桥不可用，无法启动节点。',
      );
      _safeNotify();
      return const CommandResult.blocked('tailnet_error', 'Android 原生 Tailnet 桥不可用，无法启动节点。');
    }
    if (isDemo) {
      _tailnet = TailnetStatus(
        phase: TailnetPhase.awaitingAuthorization,
        nodeName: name,
        authUrl: 'https://login.tailscale.com/a/tailphone-preview',
        message: '预览模式：已生成交互登录地址。真实设备会在系统浏览器中打开该地址。',
      );
    }
    _safeNotify();
    return const CommandResult.ok();
  }

  Future<CommandResult> completeTailnetLogin() async {
    if (_role == null) return const CommandResult.blocked('no_role', '请先选择本机角色。');
    if (tailnetOnline) return const CommandResult.ok();
    if (_tailnet.phase != TailnetPhase.awaitingAuthorization &&
        _tailnet.phase != TailnetPhase.awaitingApproval) {
      return const CommandResult.blocked('not_joining', '节点当前不在等待登录授权的状态。');
    }
    final generation = _roleGeneration;
    final nodeName = _tailnet.nodeName.isEmpty ? _defaultNodeName : _tailnet.nodeName;
    _tailnet = TailnetStatus(
      phase: TailnetPhase.awaitingApproval,
      nodeName: nodeName,
      authUrl: _tailnet.authUrl,
      message: '正在校验节点密钥与 Tailnet 设备批准状态…',
    );
    _safeNotify();
    await _wait(tailnetCompleteDelay);
    if (!_isAlive(generation)) return _switchInterrupted(_role ?? DeviceRole.client);
    if (!isDemo) {
      final native = await _native.invoke('getTailnetStatus');
      if (!_isAlive(generation)) return _switchInterrupted(_role ?? DeviceRole.client);
      _nativeNodeHandle = native?['nodeHandle'] as String? ?? _nativeNodeHandle;
      if (native == null) {
        _tailnet = TailnetStatus(
          phase: TailnetPhase.error,
          nodeName: nodeName,
          message: '无法读取原生 Tailnet 节点状态。',
        );
        _safeNotify();
        return const CommandResult.blocked('tailnet_error', '无法读取原生 Tailnet 节点状态。');
      }
      var phase = _parseTailnetPhase((native['state'] ?? native['phase']) as String?);
      if (phase != TailnetPhase.online && phase != TailnetPhase.error) {
        // 浏览器尚未完成授权时，保持等待态，允许用户再次核实状态。
        phase = TailnetPhase.awaitingAuthorization;
      }
      final nodeIp = native['nodeIp'] as String?;
      final message = (native['message'] as String?) ??
          (phase == TailnetPhase.online ? '节点在线，身份已持久化。' : '节点尚未完成授权，请在浏览器登录并等待设备批准。');
      _tailnet = _withIdentityFields(
        TailnetStatus(
          phase: phase,
          nodeName: nodeName,
          nodeIp: nodeIp,
          authUrl: native['authUrl'] as String?,
          message: message,
        ),
        native,
      );
      if (phase == TailnetPhase.online) {
        await _persistTailnet();
        _audit('Tailnet 节点 $nodeName 已上线（${nodeIp ?? 'IP 分配中'}）。');
        _safeNotify();
        return const CommandResult.ok('Tailnet 节点已上线。');
      }
      _safeNotify();
      return CommandResult.blocked('tailnet_pending', message);
    }
    final ip = _role == DeviceRole.host ? '100.64.12.31' : '100.64.12.21';
    _tailnet = TailnetStatus(
      phase: TailnetPhase.online,
      nodeName: nodeName,
      nodeIp: ip,
      message: '节点在线，身份已持久化。下次启动无需重新登录。',
    );
    await _persistTailnet();
    _audit('Tailnet 节点 $nodeName 已上线（$ip）。');
    _safeNotify();
    return const CommandResult.ok('Tailnet 节点已上线。');
  }

  Future<CommandResult> logoutTailnet() async {
    if (_role == null) return const CommandResult.ok();
    if (_role == DeviceRole.host && (_host?.hosting ?? false)) {
      await setHosting(false);
    }
    _roleGeneration++;
    _tailnet = TailnetStatus(
      phase: TailnetPhase.unjoined,
      nodeName: _defaultNodeName,
      message: '已退出 Tailnet，本地节点登录状态已清理。',
    );
    _host = _host?.copyWith(clearPairingSession: true, pendingPairs: const []);
    await store.remove('tp.tailnet');
    await _native.invoke('logoutTailnet');
    _audit('已退出 Tailnet，业务配对保持不变。');
    _safeNotify();
    return const CommandResult.ok('已退出 Tailnet。');
  }

  TailnetPhase _parseTailnetPhase(String? raw) {
    switch (raw) {
      case 'online':
        return TailnetPhase.online;
      case 'awaitingApproval':
        return TailnetPhase.awaitingApproval;
      case 'awaitingAuthorization':
        return TailnetPhase.awaitingAuthorization;
      case 'error':
        return TailnetPhase.error;
      default:
        return TailnetPhase.unjoined;
    }
  }

  // ------------------------------------------------------------------- devices

  TailPhoneDevice? deviceById(String hostId) {
    for (final device in _devices) {
      if (device.hostId == hostId) return device;
    }
    return null;
  }

  String routeLabel(String? hostId, String? profileId) {
    if (hostId == null || hostId.isEmpty) return '选择发信线路';
    final device = deviceById(hostId);
    if (device == null) return '未知设备';
    if (profileId == null || profileId.isEmpty) return '${device.alias} · 未选择 SIM';
    final sim = device.simById(profileId);
    if (sim == null) return '${device.alias} · 号码不可用';
    return '${device.alias} · ${sim.label} · ${sim.tailLabel}';
  }

  bool routeReadyForSms(String? hostId, String? profileId) {
    if (hostId == null || profileId == null) return false;
    final device = deviceById(hostId);
    if (device == null || !device.reachable || !device.can(PermissionScope.smsSend)) return false;
    final sim = device.simById(profileId);
    return sim != null && sim.enabled && sim.active;
  }

  bool routeReadyForCall(String? hostId, String? profileId) {
    if (hostId == null || profileId == null) return false;
    final device = deviceById(hostId);
    if (device == null || !device.reachable || !device.can(PermissionScope.dial)) return false;
    final sim = device.simById(profileId);
    return sim != null && sim.enabled && sim.active;
  }

  String routeBlockReason(String? hostId, String? profileId) {
    if (hostId == null || profileId == null) return '请先选择设备和 SIM 卡。';
    final device = deviceById(hostId);
    if (device == null) return '该设备已被移除，请重新选择线路。';
    if (!device.authorized) return '此设备的授权已撤销，请重新配对。';
    if (!device.enabled) return '${device.alias} 已被单独停用，请先启用。';
    if (!device.online) return '${device.alias} 当前离线，草稿已保留，不会自动改用其他线路。';
    final sim = device.simById(profileId);
    if (sim == null) return '原 SIM 卡不存在，请重新选择线路。';
    if (!sim.enabled) return '${sim.label} 已被停用，请重新选择线路。';
    if (!sim.active) return '${sim.label} 当前不是活动号码，请切换或改选其他线路。';
    if (!device.permissions.contains(PermissionScope.smsSend)) {
      return '主控未获授予发信权限，请在被控端重新确认授权。';
    }
    return '该线路当前不可用。';
  }

  Future<CommandResult> renameDevice(String hostId, String alias) async {
    final trimmed = alias.trim();
    if (trimmed.isEmpty || trimmed.length > 20) {
      return const CommandResult.blocked('invalid_alias', '设备名称需为 1–20 个字符。');
    }
    final device = deviceById(hostId);
    if (device == null) return const CommandResult.blocked('not_found', '找不到该设备。');
    _replaceDevice(device.copyWith(alias: trimmed));
    _safeNotify();
    return const CommandResult.ok('设备名称已更新。');
  }

  Future<CommandResult> setDeviceEnabled(String hostId, bool enabled) async {
    final device = deviceById(hostId);
    if (device == null) return const CommandResult.blocked('not_found', '找不到该设备。');
    if (device.enabled == enabled) return const CommandResult.ok();
    if (!enabled) {
      await _stopOperationsForHost(hostId, reason: '设备已停用');
      _replaceDevice(device.copyWith(
        enabled: false,
        online: false,
        quality: ConnectionQuality.unknown,
        latencyMs: 0,
        lastSeen: _clock(),
      ));
    } else {
      final now = _clock();
      if (!isDemo) {
        _replaceDevice(device.copyWith(
          enabled: true,
          online: false,
          quality: ConnectionQuality.unknown,
          latencyMs: 0,
          lastSeen: now,
        ));
        final result = await reconnectDevice(hostId);
        if (!result.ok) {
          _safeNotify();
          return result;
        }
        _safeNotify();
        return const CommandResult.ok();
      }
      _replaceDevice(device.copyWith(
        enabled: true,
        online: true,
        quality: ConnectionQuality.direct,
        latencyMs: 24,
        lastSeen: now,
        eventSeq: device.eventSeq + 1,
      ));
    }
    _audit(enabled ? '已启用 ${device.alias}。' : '已单独停用 ${device.alias}，其他连接不受影响。');
    _safeNotify();
    return const CommandResult.ok();
  }

  Future<CommandResult> reconnectDevice(String hostId) async {
    final device = deviceById(hostId);
    if (device == null) return const CommandResult.blocked('not_found', '找不到该设备。');
    if (!device.authorized) return const CommandResult.blocked('revoked', '设备授权已撤销，必须重新配对。');
    if (!device.enabled) return const CommandResult.blocked('disabled', '请先启用该设备，再重新连接。');
    if (!isDemo) {
      final link = _clientLinks[hostId];
      if (link == null) {
        return const CommandResult.blocked('not_found', '这台设备缺少连接信息，请重新扫码配对。');
      }
      final transport = _clientTransport(link);
      final lanOnly = transport == 'lan' || transport == 'system-tailnet';
      if (lanOnly && (_nativeNodeHandle == null || _nativeNodeHandle!.isEmpty)) {
        final localName = _tailnet.nodeName.isNotEmpty ? _tailnet.nodeName : _defaultNodeName;
        final ensured = await _native.invoke('ensureLocalNode', {'nodeName': localName});
        final ensuredHandle = ensured?['nodeHandle'] as String?;
        if (ensured == null || ensured['ok'] == false || ensuredHandle == null || ensuredHandle.isEmpty) {
          final current = deviceById(hostId) ?? device;
          _replaceDevice(current.copyWith(online: false, quality: ConnectionQuality.unknown, latencyMs: 0));
          _safeNotify();
          return CommandResult.blocked(
            (ensured?['code'] as String?) ?? 'identity_unavailable',
            (ensured?['message'] as String?) ?? '无法创建设备身份，请稍后重试。',
          );
        }
        _nativeNodeHandle = ensuredHandle;
      }
      final native = await _nativeCall('clientConnect', {
        'nodeHandle': _nativeNodeHandle ?? '',
        'hostId': hostId,
        'hostNodeId': device.nodeId,
        'hostPublicKey': (link['pub'] as String?) ?? '',
        'address': (link['address'] as String?) ?? '${device.tailnetIp}:8443',
        'lanOnly': lanOnly,
      });
      final current = deviceById(hostId) ?? device;
      if (native == null || native['ok'] == false) {
        _replaceDevice(current.copyWith(
          online: false,
          quality: ConnectionQuality.unknown,
          latencyMs: 0,
        ));
        _safeNotify();
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'connect_failed',
          (native?['message'] as String?) ?? '无法连接到该设备，请确认被控端仍在托管。',
        );
      }
      _clientConnectionHandle = native['connection'] as String?;
      _clientConnectionHostId = hostId;
      if (link['transport'] != transport) {
        _clientLinks[hostId] = {...link, 'transport': transport};
        unawaited(store.setString('tp.clientLinks', jsonEncode(_clientLinks)));
      }
      _replaceDevice(current.copyWith(
        online: true,
        quality: _qualityForTransport(transport),
        latencyMs: 0,
        lastSeen: _clock(),
        connectionTransport: transport,
        localAddress: (native['localAddress'] as String?) ?? '',
        remoteAddress: _hostPart((link['address'] as String?) ?? ''),
      ));
      _startClientEvents();
      unawaited(requestHostState());
      unawaited(requestSmsHistory(restart: true));
      _audit('${current.alias} 已重新连接，正在同步设备状态与短信。');
      _safeNotify();
      return const CommandResult.ok('设备已重新连接。');
    }
    final generation = _roleGeneration;
    await _wait(const Duration(milliseconds: 260));
    if (!_isAlive(generation) || _role != DeviceRole.client) {
      return const CommandResult.blocked('interrupted', '重连被中断。');
    }
    final current = deviceById(hostId) ?? device;
    _replaceDevice(current.copyWith(
      online: true,
      quality: ConnectionQuality.direct,
      latencyMs: 26,
      lastSeen: _clock(),
      eventSeq: current.eventSeq + 1,
    ));
    _audit('${current.alias} 已重新连接，先同步快照再补发游标后的记录。');
    _safeNotify();
    return const CommandResult.ok('设备已重新连接。');
  }

  Future<CommandResult> revokeDevice(String hostId) async {
    final device = deviceById(hostId);
    if (device == null) return const CommandResult.blocked('not_found', '找不到该设备。');
    await _stopOperationsForHost(hostId, reason: '授权已撤销');
    final generation = _roleGeneration;
    _devices.removeWhere((d) => d.hostId == hostId);
    _clientLinks.remove(hostId);
    _voiceIceByHost.remove(hostId);
    unawaited(store.setString('tp.clientLinks', jsonEncode(_clientLinks)));
    _persistDevices();
    _messages.removeWhere((m) => m.hostId == hostId);
    _callHistory.removeWhere((r) => r.hostId == hostId);
    // 撤销授权后不能再保留这台设备的系统通话记录缓存：它是被控端隐私数据。
    _remoteCallLog.remove(hostId);
    _callLogCursor.remove(hostId);
    _callLogHasMore.remove(hostId);
    _unread.removeWhere((key, _) => key.startsWith('$hostId\u0000'));
    _drafts.removeWhere((_, draft) => draft.hostId == hostId);
    // 撤销的正好是当前连着的那台：原生控制面是单例单连接，不主动断开的话
    // 会继续收它的控制事件，直到下一次连接或角色切换才被回收。
    if (_clientConnectionHostId == hostId && _clientConnectionHandle != null) {
      _clientConnectionHandle = null;
      _clientConnectionHostId = null;
      _stopClientEvents();
      await _native.invoke('clientDisconnect');
    }
    if (!_isAlive(generation)) return const CommandResult.ok();
    _audit('已撤销 ${device.alias} 的配对，并清除其本地缓存。');
    _safeNotify();
    return const CommandResult.ok('已撤销授权并清除本地缓存。');
  }

  /// 接收扫码/粘贴的 v3 配对凭据。二维码只携带一次性访问信息，不含 Tailnet 私钥。
  Future<CommandResult> pairHost(String rawPayload) async {
    if (_role != DeviceRole.client) {
      return const CommandResult.blocked('no_role', '只有主控可以添加备用机。');
    }
    if (!tailnetReady) {
      return const CommandResult.blocked('tailnet_offline', '请先加入 Tailnet，再扫码配对备用机。');
    }
    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(rawPayload);
      if (decoded is! Map) {
        return const CommandResult.blocked('invalid_payload', '配对码格式不正确，请重新扫描。');
      }
      payload = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return const CommandResult.blocked('invalid_payload', '无法识别这枚二维码，请确认它来自 TailPhone 的被控端。');
    }
    final version = payload['v'];
    final hostId = payload['hostId'];
    final nodeId = payload['nodeId'];
    final addr = payload['addr'];
    final secret = payload['secret'];
    final exp = payload['exp'];
    if (version != 3 ||
        hostId is! String ||
        !RegExp(r'^[a-zA-Z0-9_-]{1,32}$').hasMatch(hostId) ||
        nodeId is! String ||
        nodeId.length < 3 ||
        nodeId.length > 100 ||
        addr is! String ||
        !RegExp(r'^(?:\d{1,3}\.){3}\d{1,3}:\d{2,5}$').hasMatch(addr) ||
        secret is! String ||
        secret.length < 16 ||
        exp is! int) {
      return const CommandResult.blocked('invalid_payload', '配对码字段不完整或版本不受支持。');
    }
    final now = _clock();
    if (exp <= now.millisecondsSinceEpoch) {
      return const CommandResult.blocked('pairing_expired', '配对码已过期，请让被控手机重新生成。');
    }
    final port = int.parse(addr.split(':').last);
    if (port < 1024 || port > 65535) {
      return const CommandResult.blocked('invalid_payload', '配对码中的访问端口无效。');
    }
    final existing = deviceById(hostId);
    if (existing != null) {
      if (existing.nodeId != nodeId) {
        return const CommandResult.blocked(
          'host_identity_changed',
          '这个 hostId 对应的节点身份已经变化。已暂停连接，请先移除旧设备再重新配对。',
        );
      }
      return const CommandResult.ok('这台设备已经配对，无需重复添加。');
    }
    if (_devices.any((d) => d.nodeId == nodeId)) {
      return const CommandResult.blocked('duplicate_node', '这个节点身份已绑定到另一条线路，请先核对设备列表。');
    }
    var resolvedTransport = 'tailnet';
    var localAddress = '';
    if (!isDemo) {
      // 真实链路：经 tsnet 或局域网 TCP 连到 Host，完成 Ed25519 挑战/配对认证。
      // Dart 只传公开信息；hostPublicKey 用于 LAN 模式固定主机身份（没有 WhoIs）。
      final payloadTransport = (payload['transport'] as String?) ?? 'tailnet';
      // 「lan」= 局域网直连；「system-tailnet」= 主控经系统级 tailnet 直连被控端。
      // 两者都不要求主控 App 自己入网，握手用 LAN 式（配对码 + 设备公钥）。
      // 被控端内置 tsnet 的配对码固定写 transport=tailnet；如果主控选择“系统 Tailscale”，
      // 实际数据面由 OS 的 tun 承载，必须按 system-tailnet 直连握手，不能去启动未入网的
      // 内置 tsnet 节点，否则会拿到空 nodeHandle 并报 SESSION_NOT_FOUND。
      final requestedTransport = (_systemTailnetClient && payloadTransport == 'tailnet')
          ? 'system-tailnet'
          : payloadTransport;
      final lanOnly = requestedTransport == 'lan' || requestedTransport == 'system-tailnet';
      resolvedTransport = (requestedTransport == 'lan' ||
              requestedTransport == 'system-tailnet' ||
              requestedTransport == 'tailnet')
          ? requestedTransport
          : 'tailnet';
      final hostPublicKey = payload['pub'] as String?;
      if (lanOnly && (_nativeNodeHandle == null || _nativeNodeHandle!.isEmpty)) {
        // 直连不需要 tsnet 上线，但仍需要本地设备身份来派生 LANNodeID 并签名。
        // ensureLocalNode 只建节点实例，不会触发入网/登录。
        final localName = _tailnet.nodeName.isNotEmpty ? _tailnet.nodeName : _defaultNodeName;
        final ensured = await _native.invoke('ensureLocalNode', {'nodeName': localName});
        final ensuredHandle = ensured?['nodeHandle'] as String?;
        if (ensured == null || ensured['ok'] == false || ensuredHandle == null || ensuredHandle.isEmpty) {
          return CommandResult.blocked(
            (ensured?['code'] as String?) ?? 'identity_unavailable',
            (ensured?['message'] as String?) ?? '无法创建设备身份，请稍后重试。',
          );
        }
        _nativeNodeHandle = ensuredHandle;
      }
      final native = await _nativeCall('clientConnect', {
        'nodeHandle': _nativeNodeHandle ?? '',
        'hostId': hostId,
        'hostNodeId': nodeId,
        'hostPublicKey': hostPublicKey ?? '',
        'address': addr,
        'pairingToken': secret,
        'lanOnly': lanOnly,
        // 申请权限必须用 Go 白名单里的合法名字。这里**不能**手写列表：以前写死的
        // `call.dial` / `call.audio` 都不是合法权限名（拨号与接听挂断都归
        // call.control，通话语音归 media），而 Go 的 PairingRegistry.Approve 会以
        // `unknown permission` 拒绝整次批准。改为从默认集合推导，顺带去重
        // （dial 与 callControl 映射到同一个 call.control）。
        'permissions': defaultControllerPermissions.map(_wirePermission).toSet().toList(),
      });
      if (native == null || native['ok'] == false) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'pairing_unavailable',
          (native?['message'] as String?) ??
              (lanOnly
                  ? (resolvedTransport == 'system-tailnet'
                      ? '无法连接到该被控手机：请确认系统 Tailnet 已连通、被控端已开启「系统 Tailnet 直连」并正在托管。'
                      : '无法连接到该被控手机，请确认两台手机在同一局域网且已开启托管。')
                  : '无法连接到该被控手机，请确认它在 Tailnet 内且已开启托管。'),
        );
      }
      _clientConnectionHandle = native['connection'] as String?;
      _clientConnectionHostId = hostId;
      localAddress = (native['localAddress'] as String?) ?? '';
      // 记住直连信息，重启 / 重装后据此自动重连，无需重新扫码。
      _clientLinks[hostId] = {
        'pub': hostPublicKey ?? '',
        'lanOnly': lanOnly,
        'address': addr,
        'transport': resolvedTransport,
      };
      unawaited(store.setString('tp.clientLinks', jsonEncode(_clientLinks)));
    }
    final ip = addr.split(':').first;
    final alias = '新备用机 ${_devices.length + 1}';
    // 不伪造设备资料：型号、系统、电量、网络、运营商、号码、信号全部等 Host 的
    // status/profiles 响应填入；同步完成前 UI 显示未知/同步中。
    final device = TailPhoneDevice(
      hostId: hostId,
      nodeId: nodeId,
      alias: alias,
      model: '',
      osVersion: '',
      online: true,
      batteryLevel: -1,
      charging: false,
      networkLabel: '',
      quality: _qualityForTransport(resolvedTransport),
      tailnetIp: ip,
      latencyMs: 0,
      lastSeen: now,
      pairedAt: now,
      sims: const [],
      permissions: allPermissions,
      authorized: true,
      eventSeq: 0,
      connectionTransport: resolvedTransport,
      localAddress: localAddress,
      remoteAddress: ip,
    );
    _devices.add(device);
    _persistDevices();
    _audit('已通过一次性配对码添加 $alias，节点身份与设备公钥已绑定。');
    if (!isDemo) {
      // 连接已建立：开始拉取 Host 事件（呼叫状态、短信、媒体信令）。
      _startClientEvents();
      // 并主动拉一次短信历史（响应是异步的 sms_history 事件）。
      unawaited(requestSmsHistory(restart: true));
      // 同时拉真实状态与 SIM 列表，替换配对时的占位数据。
      unawaited(requestHostState());
    }
    _safeNotify();
    return CommandResult.ok('已添加 $alias。现在可以选择它的号码拨号或发信。');
  }

  Future<void> _stopOperationsForHost(String hostId, {required String reason}) async {
    _incomingCalls.removeWhere((call) => call.hostId == hostId);
    _voiceIceByHost.remove(hostId);
    final call = _activeCall;
    if (call != null && call.hostId == hostId) {
      final duration = call.elapsed(_clock()).inSeconds;
      _callHistory.insert(
        0,
        CallRecord(
          id: _nextId('rec'),
          hostId: call.hostId,
          callId: call.callId,
          profileId: call.profileId,
          address: call.address,
          direction: call.direction,
          startedAt: call.startedAt,
          durationSeconds: duration,
          outcome: call.connectedAt == null ? CallOutcome.failed : CallOutcome.answered,
        ),
      );
      // 设备断线等清理路径：通知内接听的通话同样先让原生回锁再清 UI 状态。
      await _lockAfterNotifiedCallEndIfNeeded();
      _activeCall = null;
      await _media?.close();
      _media = null;
      await _native.invoke('notifyCall', {'hostId': hostId, 'callId': call.callId, 'action': 'stop'});
      await _native.invoke('setCallAudio', {'muted': true, 'speakerOn': false});
    }
    for (var i = 0; i < _messages.length; i++) {
      final message = _messages[i];
      if (message.hostId == hostId && !message.incoming && message.status.isPending) {
        _messages[i] = message.copyWith(
          status: SmsStatus.unknown,
          error: '$reason；结果未知，不会自动重发。',
        );
      }
    }
    _safeNotify();
  }

  Future<CommandResult> simulateDeviceDisconnect(String hostId) async {
    final device = deviceById(hostId);
    if (device == null) return const CommandResult.blocked('not_found', '找不到该设备。');
    if (!isDemo) {
      return const CommandResult.blocked('demo_only', '该操作仅在预览模式中可用。');
    }
    await _stopOperationsForHost(hostId, reason: '设备断线');
    final current = deviceById(hostId) ?? device;
    _replaceDevice(current.copyWith(
      online: false,
      quality: ConnectionQuality.unknown,
      latencyMs: 0,
      lastSeen: _clock(),
    ));
    _audit('${current.alias} 已断线；其余设备的连接、通话与收信保持独立。');
    _safeNotify();
    return CommandResult.ok('${current.alias} 已离线，其他设备不受影响。');
  }

  void _replaceDevice(TailPhoneDevice device) {
    final index = _devices.indexWhere((d) => d.hostId == device.hostId);
    if (index >= 0) {
      _devices[index] = device;
    } else {
      _devices.add(device);
    }
    // 设备离线后 host TURN 凭据即失效，下次上线由 status 重新下发。
    if (!device.online) {
      _voiceIceByHost.remove(device.hostId);
    }
    _persistDevices();
  }

  /// 把设备列表持久化到本地存储（重启 / 重装后仍保留配对记录）。
  void _persistDevices() {
    if (isDemo) return;
    unawaited(store.setString('tp.devices', jsonEncode(_devices.map((d) => d.toJson()).toList())));
  }

  void _restorePersistedClientState() {
    if (isDemo) return;
    final raw = store.getString('tp.devices');
    if (raw != null && raw.isNotEmpty) {
      try {
        final list = jsonDecode(raw);
        if (list is List) {
          _devices = list
              .whereType<Map>()
              .map((e) => TailPhoneDevice.fromJson(Map<String, Object?>.from(e)))
              .toList();
          // 进程刚起来时连接是断的，先标离线；自动重连成功后再置在线。
          for (var i = 0; i < _devices.length; i++) {
            _devices[i] = _devices[i].copyWith(
              online: false,
              quality: ConnectionQuality.unknown,
              latencyMs: 0,
            );
          }
        }
      } catch (_) {}
    }
    final links = store.getString('tp.clientLinks');
    if (links != null && links.isNotEmpty) {
      try {
        final m = jsonDecode(links);
        if (m is Map) {
          for (final e in m.entries) {
            if (e.value is Map) {
              _clientLinks[e.key as String] = Map<String, Object?>.from(e.value as Map);
            }
          }
        }
      } catch (_) {}
    }
  }

  /// 启动后自动恢复已配对设备的控制面连接（无需重新扫码）。
  Future<void> autoReconnect() async {
    if (isDemo || _role != DeviceRole.client) return;
    for (final device in List.of(_devices)) {
      if (!device.authorized || !device.enabled) continue;
      final link = _clientLinks[device.hostId];
      if (link == null) continue;
      final transport = _clientTransport(link);
      final lanOnly = transport == 'lan' || transport == 'system-tailnet';
      if (lanOnly && (_nativeNodeHandle == null || _nativeNodeHandle!.isEmpty)) {
        final localName = _tailnet.nodeName.isNotEmpty ? _tailnet.nodeName : _defaultNodeName;
        final ensured = await _native.invoke('ensureLocalNode', {'nodeName': localName});
        final ensuredHandle = ensured?['nodeHandle'] as String?;
        if (ensured == null || ensured['ok'] == false || ensuredHandle == null || ensuredHandle.isEmpty) {
          continue;
        }
        _nativeNodeHandle = ensuredHandle;
      }
      final native = await _nativeCall('clientConnect', {
        'nodeHandle': _nativeNodeHandle ?? '',
        'hostId': device.hostId,
        'hostNodeId': device.nodeId,
        'hostPublicKey': (link['pub'] as String?) ?? '',
        'address': (link['address'] as String?) ?? '${device.tailnetIp}:8443',
        'lanOnly': lanOnly,
      });
      if (native == null || native['ok'] == false) continue;
      _clientConnectionHandle = native['connection'] as String?;
      _clientConnectionHostId = device.hostId;
      if (link['transport'] != transport) {
        _clientLinks[device.hostId] = {...link, 'transport': transport};
        unawaited(store.setString('tp.clientLinks', jsonEncode(_clientLinks)));
      }
      _replaceDevice(device.copyWith(
        online: true,
        // 系统 Tailscale / 内置 tsnet 的底层直连或 DERP 选择不在应用层可见；
        // 这里只如实标注传输方式，RTT 由 ping/pong 实测。
        quality: _qualityForTransport(transport),
        latencyMs: 0,
        lastSeen: _clock(),
        connectionTransport: transport,
        localAddress: (native['localAddress'] as String?) ?? '',
        remoteAddress: _hostPart((link['address'] as String?) ?? ''),
      ));
      if (_appInForeground) {
        _startClientEvents();
        unawaited(requestSmsHistory(restart: true));
        unawaited(requestHostState());
      } else {
        // 自动重连是在后台完成的：Dart 计时器很快会被系统挂起，必须把事件消费
        // 交给已经启动的原生后台泵（它会在连接建立后继续 drainEventsForBackground）。
        unawaited(_enterNativeBackground());
      }
      _audit('已自动重连 ${device.alias}。');
    }
    _safeNotify();
    if (!_disposed && _role == DeviceRole.client && !_devices.any((d) => d.online)) {
      _scheduleReconnect();
    }
  }

  /// 兼容旧版只保存 `lanOnly` 的直连记录：Tailnet IPv4 视为系统 Tailscale，其余视为局域网。
  String _clientTransport(Map<String, Object?> link) {
    final stored = (link['transport'] as String?)?.trim() ?? '';
    if (stored == 'tailnet' && _systemTailnetClient) return 'system-tailnet';
    if (stored == 'lan' || stored == 'system-tailnet' || stored == 'tailnet') return stored;
    if (link['lanOnly'] == true) {
      final host = _hostPart((link['address'] as String?) ?? '');
      return _isTailnetIpv4(host) ? 'system-tailnet' : 'lan';
    }
    return 'tailnet';
  }

  static String _hostPart(String address) => address.trim().split(':').first;

  static bool _isTailnetIpv4(String ip) {
    final parts = ip.split('.');
    if (parts.length != 4) return false;
    final first = int.tryParse(parts[0]);
    final second = int.tryParse(parts[1]);
    return first == 100 && second != null && second >= 64 && second <= 127;
  }

  static ConnectionQuality _qualityForTransport(String transport) =>
      transport == 'lan' ? ConnectionQuality.direct : ConnectionQuality.unknown;

  // --------------------------------------------------------------------- calls

  IncomingCall? incomingByKey(String hostId, String callId) {
    for (final call in _incomingCalls) {
      if (call.hostId == hostId && call.callId == callId) return call;
    }
    return null;
  }

  Future<IncomingCall?> simulateIncomingCall({
    required String hostId,
    String? address,
    String? profileId,
    String? callId,
  }) async {
    if (_role != DeviceRole.client) return null;
    final device = deviceById(hostId);
    if (device == null || !device.reachable) return null;
    if (!device.can(PermissionScope.callControl)) return null;
    final sim = profileId != null ? device.simById(profileId) : device.activeSims.firstOrNull;
    if (sim == null || !sim.enabled || !sim.active) return null;
    final caller = address ?? (hostId == 'home' ? '+8613811112222' : '+8613912345678');
    final id = callId ?? _nextId('call-in');
    if (incomingByKey(hostId, id) != null) return incomingByKey(hostId, id);
    if (_activeCall?.hostId == hostId && _activeCall?.callId == id) return null;
    final seq = device.eventSeq + 1 + _deviceEventSequence++;
    _replaceDevice(device.copyWith(eventSeq: seq));
    final call = IncomingCall(
      hostId: hostId,
      callId: id,
      profileId: sim.id,
      address: caller,
      receivedAt: _clock(),
      eventSeq: seq,
    );
    _incomingCalls.add(call);
    await _native.invoke('notifyCall', {
      'hostId': hostId,
      'callId': id,
      'action': 'ring',
      'number': caller,
    });
    _audit('${device.alias} · ${sim.label} 收到来自 ${contactNameFor(caller)} 的来电。');
    _safeNotify();
    return call;
  }

  Future<CallActionResult> acceptCall(String hostId, String callId) async {
    if (_role != DeviceRole.client) {
      return const CallActionResult.blocked('no_role', '只有主控可以接听远端来电。');
    }
    final incoming = incomingByKey(hostId, callId);
    if (incoming == null) {
      return const CallActionResult.blocked('call_not_ringing', '这通电话已结束或已被处理。');
    }
    if (_activeCall != null) {
      return CallActionResult.blocked(
        'audio_busy',
        '主控同一时间只能进行一通语音。请先结束当前通话，或拒接这通来电。',
        conflict: incoming,
      );
    }
    final device = deviceById(hostId);
    if (device == null || !device.reachable) {
      _removeIncoming(hostId, callId);
      unawaited(_native.invoke('notifyCall', {
        'hostId': hostId,
        'callId': callId,
        'action': 'stop',
      }));
      _safeNotify();
      return const CallActionResult.blocked('host_offline', '设备已离线，来电无法接听。');
    }
    final sim = device.simById(incoming.profileId);
    if (sim == null || !sim.enabled || !sim.active) {
      return const CallActionResult.blocked('profile_invalid', '原被叫线路已失效，无法接听这通来电。');
    }
    if (!device.permissions.contains(PermissionScope.callControl) ||
        !device.permissions.contains(PermissionScope.callAudio)) {
      return const CallActionResult.blocked('permission_denied', '该设备未获通话语音或接听权限。');
    }

    final generation = _roleGeneration;
    final sessionId = _nextId('media');
    final now = _clock();
    // 演示模式模拟音频就绪；真实模式只有 media.begin 成功才算有语音通道。
    var mediaReady = isDemo;
    final reserved = ActiveCall(
      hostId: hostId,
      callId: callId,
      profileId: incoming.profileId,
      address: incoming.address,
      direction: CallDirection.incoming,
      phase: CallPhase.connecting,
      startedAt: now,
      sessionId: sessionId,
      generation: 1,
      muted: false,
      audioRoute: AudioRoute.earpiece,
      iceState: 'checking',
      mediaPath: _mediaPathFor('checking'),
    );
    // 同步段内完成音频占用权和来电移除，两个并发接听只有一个能走到这里。
    _activeCall = reserved;
    _removeIncoming(hostId, callId);
    _replaceDevice(device.copyWith(eventSeq: incoming.eventSeq));
    if (!isDemo) {
      // 真实链路：接听命令经 Direct v3 下发，由 Host 原生电话桥接听蜂窝来电。
      final native = await _nativeCall('clientSend', {
        'op': 'answer_call',
        'requestId': _nextId('answer'),
        'callId': callId,
        'args': '{}',
      });
      if (native == null || native['ok'] != true) {
        _activeCall = null;
        unawaited(_native.invoke('notifyCall', {
          'hostId': hostId,
          'callId': callId,
          'action': 'stop',
        }));
        _safeNotify();
        return CallActionResult.blocked(
          (native?['code'] as String?) ?? 'answer_failed',
          (native?['message'] as String?) ?? '被控手机未能接听，请检查激活状态。',
          conflict: incoming,
        );
      }
      if (mediaSupported) {
        final media = TailPhoneMediaSession(bridge: _native, log: (message) => _audit(message));
        // 先赋值 _media，begin 期间到达的 host answer_sdp / candidate 才能分发到它。
        _media = media;
        final ok = await media.begin(
          sessionId: sessionId,
          ice: _voiceIceByHost[hostId],
          asCaller: false,
        );
        if (ok) {
          mediaReady = true;
        } else {
          _media = null;
          await media.close();
          _activeCall = _activeCall?.copyWith(
            iceState: 'unavailable',
            mediaPath: _mediaPathFor('unavailable'),
          );
          _audit('语音媒体通道未能建立；本次仅完成蜂窝接听，主控端无通话语音。');
        }
      }
    }
    await _native.invoke('notifyCall', {'hostId': hostId, 'callId': callId, 'action': 'stop'});
    await _native.invoke('setCallAudio', {'muted': true, 'speakerOn': false});
    _audit('正在为 ${device.alias} 的来电准备加密音频；接通前上行保持静音。');
    _safeNotify();
    await _wait(callConnectDelay);
    if (!_isAlive(generation) ||
        _role != DeviceRole.client ||
        _activeCall?.sessionId != sessionId) {
      return const CallActionResult.blocked('call_cancelled', '通话准备期间已取消。');
    }
    final connected = _activeCall!.copyWith(
      phase: CallPhase.active,
      connectedAt: _clock(),
      iceState: mediaReady ? 'connected' : 'unavailable',
      mediaPath: _mediaPathFor(mediaReady ? 'connected' : 'unavailable'),
    );
    _activeCall = connected;
    await _native.invoke('setCallAudio', {'muted': false, 'speakerOn': false});
    _audit(mediaReady ? '已接通 ${device.alias} 的来电，麦克风门控打开。' : '已接听 ${device.alias} 的来电（仅蜂窝通话，无语音通道）。');
    _safeNotify();
    return CallActionResult.ok(call: connected);
  }

  Future<CallActionResult> dial({
    required String hostId,
    required String profileId,
    required String number,
  }) async {
    if (_role != DeviceRole.client) {
      return const CallActionResult.blocked('no_role', '只有主控可以发起远端拨号。');
    }
    final cleaned = number.replaceAll(RegExp(r'[\s\-()]'), '');
    if (!RegExp(r'^\+?[0-9]{3,20}$').hasMatch(cleaned)) {
      return const CallActionResult.blocked('invalid_number', '请输入 3–20 位有效电话号码。');
    }
    if (_activeCall != null) {
      return const CallActionResult.blocked('audio_busy', '正在通话中。请先结束当前通话再拨打下一通。');
    }
    final device = deviceById(hostId);
    if (device == null || !device.reachable) {
      return const CallActionResult.blocked('host_offline', '所选设备离线，无法拨号；不会改用其他设备。');
    }
    if (!device.can(PermissionScope.dial) || !device.can(PermissionScope.callAudio)) {
      return const CallActionResult.blocked('permission_denied', '该设备未获得拨号或通话语音权限。');
    }
    final sim = device.simById(profileId);
    if (sim == null || !sim.enabled) {
      return const CallActionResult.blocked('sim_unavailable', '所选 SIM 已停用或不存在。');
    }
    if (!sim.active) {
      return CallActionResult.blocked('sim_inactive', '${sim.label} 不是当前活动号码；请先切换，不会自动换卡拨出。');
    }

    final generation = _roleGeneration;
    final sessionId = _nextId('media');
    var callId = 'dial-${++_outgoingCallSequence}-${_clock().millisecondsSinceEpoch}';
    var mediaReady = isDemo;
    if (!isDemo) {
      // 真实链路：命令经 Direct v3 下发到 Host，由 Host 的原生电话桥拨出。
      final native = await _nativeCall('clientSend', {
        'op': 'dial',
        'requestId': _nextId('dial'),
        'args': jsonEncode({'number': cleaned, 'profileId': profileId}),
      });
      if (native == null || native['ok'] != true) {
        return CallActionResult.blocked(
          (native?['code'] as String?) ?? 'dial_failed',
          (native?['message'] as String?) ?? '被控手机未能拨出，请检查激活与号码状态。',
        );
      }
      // 主机在 dial 结果里附带它为这通电话分配的 callId；后续 call_state 事件
      // 用同一个 id，才能把本地的 outgoing 通话与主机侧通话对应起来。
      final hostCallId = _callIdFromSendResponse(native['response'] as String?);
      if (hostCallId != null) callId = hostCallId;
      // 建立语音媒体：使用 host 下发的 TURN（relay-only）+ flutter_webrtc。
      if (mediaSupported) {
        final media = TailPhoneMediaSession(bridge: _native, log: (message) => _audit(message));
        // 先赋值 _media，begin 期间到达的 host answer_sdp / candidate 才能分发到它。
        _media = media;
        final ok = await media.begin(
          sessionId: sessionId,
          ice: _voiceIceByHost[hostId],
          asCaller: true,
        );
        if (ok) {
          mediaReady = true;
        } else {
          _media = null;
          await media.close();
          _audit('语音媒体通道未能建立；本次仅完成蜂窝拨号，主控端无通话语音。');
        }
      }
    }
    final now = _clock();
    _activeCall = ActiveCall(
      hostId: hostId,
      callId: callId,
      profileId: profileId,
      address: cleaned,
      direction: CallDirection.outgoing,
      phase: CallPhase.connecting,
      startedAt: now,
      sessionId: sessionId,
      generation: 1,
      muted: false,
      audioRoute: AudioRoute.earpiece,
      iceState: mediaReady ? 'checking' : 'unavailable',
      mediaPath: _mediaPathFor(mediaReady ? 'checking' : 'unavailable'),
    );
    await _native.invoke('setCallAudio', {'muted': true, 'speakerOn': false});
    _audit('通过 ${device.alias} · ${sim.label} 拨打 ${contactNameFor(cleaned)}；接通前不传真人声音。');
    _safeNotify();
    await _wait(callConnectDelay);
    if (!_isAlive(generation) ||
        _role != DeviceRole.client ||
        _activeCall?.sessionId != sessionId) {
      return const CallActionResult.blocked('call_cancelled', '拨号已取消。');
    }
    final active = _activeCall!.copyWith(
      phase: CallPhase.active,
      connectedAt: _clock(),
      iceState: mediaReady ? 'connected' : 'unavailable',
      mediaPath: _mediaPathFor(mediaReady ? 'connected' : 'unavailable'),
    );
    _activeCall = active;
    await _native.invoke('setCallAudio', {'muted': false, 'speakerOn': false});
    _safeNotify();
    return CallActionResult.ok(call: active);
  }

  Future<CommandResult> declineCall(String hostId, String callId) async {
    final incoming = incomingByKey(hostId, callId);
    if (incoming == null) {
      return const CommandResult.blocked('call_not_ringing', '这通来电已结束，无需重复操作。');
    }
    _removeIncoming(hostId, callId);
    final device = deviceById(hostId);
    if (device != null) _replaceDevice(device.copyWith(eventSeq: incoming.eventSeq));
    if (!isDemo) {
      await _nativeCall('clientSend', {
        'op': 'hangup',
        'requestId': _nextId('decline'),
        'callId': callId,
        'args': '{}',
      });
    }
    await _native.invoke('notifyCall', {'hostId': hostId, 'callId': callId, 'action': 'stop'});
    _audit('已拒接 ${device?.alias ?? hostId} 的来电；当前通话音频保持原状。');
    _safeNotify();
    return const CommandResult.ok('已拒接。');
  }

  Future<CommandResult> hangupActive() async {
    final call = _activeCall;
    if (call == null) return const CommandResult.blocked('no_call', '当前没有可结束的通话。');
    final generation = _roleGeneration;
    final sessionId = call.sessionId;
    _activeCall = call.copyWith(phase: CallPhase.ending);
    if (!isDemo) {
      await _nativeCall('clientSend', {
        'op': 'hangup',
        'requestId': _nextId('hangup'),
        'callId': call.callId,
        'args': '{}',
      });
      // 通知内接听的通话必须等 onCallEnded（原生遮罩+退后台）之后再释放媒体。
      if (!_lockAfterCall) {
        await _media?.close();
        _media = null;
      }
    }
    await _native.invoke('setCallAudio', {'muted': true, 'speakerOn': false});
    _safeNotify();
    await _wait(hangupDelay);
    if (!_isAlive(generation) || _activeCall?.sessionId != sessionId) {
      return const CommandResult.ok();
    }
    final current = _activeCall!;
    final connected = current.connectedAt != null;
    final duration = current.elapsed(_clock()).inSeconds;
    final outcome = connected
        ? CallOutcome.answered
        : (current.direction == CallDirection.outgoing
            ? CallOutcome.cancelled
            : CallOutcome.missed);
    _callHistory.insert(
      0,
      CallRecord(
        id: _nextId('rec'),
        hostId: current.hostId,
        callId: current.callId,
        profileId: current.profileId,
        address: current.address,
        direction: current.direction,
        startedAt: current.startedAt,
        durationSeconds: connected ? duration : 0,
        outcome: outcome,
      ),
    );
    await _lockAfterNotifiedCallEndIfNeeded();
    _activeCall = null;
    if (_media != null) {
      await _media?.close();
      _media = null;
    }
    await _native.invoke('notifyCall', {
      'hostId': current.hostId,
      'callId': current.callId,
      'action': 'stop',
    });
    _audit('已结束 ${deviceById(current.hostId)?.alias ?? current.hostId} 的通话并释放音频焦点。');
    _safeNotify();
    return const CommandResult.ok('通话已结束。');
  }

  Future<CallActionResult> replaceActiveWithIncoming(String hostId, String callId) async {
    final incoming = incomingByKey(hostId, callId);
    if (incoming == null) {
      return const CallActionResult.blocked('call_not_ringing', '来电已结束，已错过。');
    }
    final current = _activeCall;
    if (current == null) return acceptCall(hostId, callId);
    if (current.hostId == hostId && current.callId == callId) {
      return CallActionResult.ok(call: current);
    }
    final generation = _roleGeneration;
    final ended = await hangupActive();
    if (!ended.ok) {
      return CallActionResult.blocked('hangup_unconfirmed', '当前通话是否已结束尚未确认，已暂停切换。');
    }
    if (_pendingCallEndLock) {
      // 通知内接听的通话结束会立即强制回锁/退后台：不能趁遮罩期间继续接听下一通。
      return const CallActionResult.blocked('lock_pending', '通话结束需要重新验证，请重新进入后再接听。');
    }
    if (!_isAlive(generation) || _role != DeviceRole.client) {
      return const CallActionResult.blocked('interrupted', '切换通话被中断。');
    }
    if (incomingByKey(hostId, callId) == null) {
      return const CallActionResult.blocked('call_not_ringing', '原来电已结束，已错过；不会操作同一设备的下一通电话。');
    }
    return acceptCall(hostId, callId);
  }

  Future<CommandResult> setMuted(bool muted) async {
    final call = _activeCall;
    if (call == null) return const CommandResult.blocked('no_call', '当前没有通话。');
    _activeCall = call.copyWith(muted: muted);
    await _media?.setMuted(muted);
    await _native.invoke('setCallAudio', {
      'muted': muted || !call.audioGateOpen,
      'speakerOn': call.audioRoute == AudioRoute.speaker,
    });
    _safeNotify();
    return CommandResult.ok(muted ? '麦克风已静音。' : '麦克风已恢复。');
  }

  Future<CommandResult> toggleSpeaker() async {
    final call = _activeCall;
    if (call == null) return const CommandResult.blocked('no_call', '当前没有通话。');
    final next = call.audioRoute == AudioRoute.speaker ? AudioRoute.earpiece : AudioRoute.speaker;
    _activeCall = call.copyWith(audioRoute: next);
    await _native.invoke('setCallAudio', {
      'muted': call.muted || !call.audioGateOpen,
      'speakerOn': next == AudioRoute.speaker,
    });
    _safeNotify();
    return CommandResult.ok('已切换到${next.label}。');
  }

  void _removeIncoming(String hostId, String callId) {
    _incomingCalls.removeWhere((call) => call.hostId == hostId && call.callId == callId);
  }

  // ----------------------------------------------------------------------- SMS

  Map<String, int> _unreadMapForView() => Map.of(_unread);

  List<ConversationView> get conversations {
    final groups = <ConversationKey, List<SmsMessage>>{};
    for (final message in _messages) {
      groups.putIfAbsent(message.conversation, () => []).add(message);
    }
    final unread = _unreadMapForView();
    final result = <ConversationView>[];
    for (final entry in groups.entries) {
      final sorted = List<SmsMessage>.of(entry.value)
        ..sort((a, b) {
          final byTime = b.timestamp.compareTo(a.timestamp);
          if (byTime != 0) return byTime;
          final byHost = a.hostId.compareTo(b.hostId);
          if (byHost != 0) return byHost;
          return b.id.compareTo(a.id);
        });
      final draftId = DraftMessage.threadDraftId(entry.key);
      result.add(ConversationView(
        key: entry.key,
        messages: sorted,
        unreadCount: unread[entry.key.value] ?? 0,
        latest: sorted.first,
        hasDraft: (_drafts[draftId]?.body.trim().isNotEmpty ?? false),
      ));
    }
    result.sort((a, b) {
      final byTime = b.latest.timestamp.compareTo(a.latest.timestamp);
      if (byTime != 0) return byTime;
      final byHost = a.key.hostId.compareTo(b.key.hostId);
      if (byHost != 0) return byHost;
      return b.latest.id.compareTo(a.latest.id);
    });
    return result;
  }

  List<SmsMessage> messagesForThread(ConversationKey key) {
    final list = _messages.where((m) => m.conversation == key).toList();
    list.sort((a, b) {
      final byTime = a.timestamp.compareTo(b.timestamp);
      if (byTime != 0) return byTime;
      return a.id.compareTo(b.id);
    });
    return list;
  }

  void markThreadRead(ConversationKey key) {
    if ((_unread[key.value] ?? 0) != 0) {
      _unread[key.value] = 0;
      _safeNotify();
    }
  }

  DraftMessage? threadDraft(ConversationKey key) => _drafts[DraftMessage.threadDraftId(key)];

  DraftMessage? get composeDraft => _drafts[DraftMessage.composeDraftId];

  SmsMessage? messageByKey(String key) {
    for (final message in _messages) {
      if (message.key == key) return message;
    }
    return null;
  }

  void saveDraft({
    required String draftId,
    required String? hostId,
    required String? profileId,
    required String address,
    required String body,
  }) {
    final existing = _drafts[draftId];
    if (body.isEmpty && address.trim().isEmpty && hostId == null && profileId == null) {
      if (existing != null) {
        _drafts.remove(draftId);
        _safeNotify();
      }
      return;
    }
    _drafts[draftId] = DraftMessage(
      draftId: draftId,
      hostId: hostId,
      profileId: profileId,
      address: address,
      body: body,
      updatedAt: _clock(),
    );
    _safeNotify();
  }

  void discardDraft(String draftId) {
    if (_drafts.remove(draftId) != null) _safeNotify();
  }

  Future<CommandResult> sendDraft(String draftId) async {
    final draft = _drafts[draftId];
    if (draft == null || draft.body.trim().isEmpty) {
      return const CommandResult.blocked('empty_draft', '请输入短信内容。');
    }
    return sendSms(
      draftId: draftId,
      hostId: draft.hostId,
      profileId: draft.profileId,
      address: draft.address,
      body: draft.body,
    );
  }

  Future<CommandResult> sendSms({
    String? draftId,
    required String? hostId,
    required String? profileId,
    required String address,
    required String body,
  }) async {
    if (_role != DeviceRole.client) {
      return const CommandResult.blocked('no_role', '只有主控可以发送远程短信。');
    }
    final trimmedBody = body.trim();
    if (trimmedBody.isEmpty || trimmedBody.length > 2000) {
      return const CommandResult.blocked('invalid_body', '短信正文需为 1–2000 个字符。');
    }
    final target = address.trim();
    if (!RegExp(r'^\+?[0-9]{3,20}$').hasMatch(target)) {
      return const CommandResult.blocked('invalid_address', '请输入有效的收件号码。');
    }
    if (!routeReadyForSms(hostId, profileId)) {
      return CommandResult.blocked('route_unavailable', routeBlockReason(hostId, profileId));
    }
    final device = deviceById(hostId!)!;
    final sim = device.simById(profileId!)!;
    final now = _clock();
    final id = 'local-${now.microsecondsSinceEpoch}-${++_idSequence}';
    final requestId = _nextId('sms');
    if (!isDemo) {
      // 真实链路：短信经 Direct v3 幂等命令交给 Host 的原生电话桥发送。
      final native = await _nativeCall('clientSend', {
        'op': 'sms_send',
        'requestId': requestId,
        'args': jsonEncode({
          // 协议 SMSSendArgs 字段是 number（不是 to）；写成 to 会被严格校验拒掉。
          'number': target,
          'body': trimmedBody,
          'profileId': profileId,
        }),
      });
      if (native == null || native['ok'] != true) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'sms_failed',
          (native?['message'] as String?) ?? '被控手机未能提交短信，草稿已保留。',
        );
      }
    }
    final message = SmsMessage(
      id: id,
      hostId: device.hostId,
      profileId: sim.id,
      address: target,
      localNumber: sim.number,
      body: trimmedBody,
      timestamp: now,
      incoming: false,
      // 真实模式走到这里说明 Host 已返回 result.state=succeeded（SmsManager 已受理）；
      // 后续 sent/delivered/failed 以 Host 的 sms_status 真实回执为准，本地不做定时伪造。
      status: isDemo ? SmsStatus.queued : SmsStatus.sent,
      requestId: requestId,
    );
    _messages.add(message);
    if (draftId != null) _drafts.remove(draftId);
    _replaceDevice(device.copyWith(eventSeq: device.eventSeq + 1 + _deviceEventSequence++));
    _audit('短信已提交到 ${device.alias} · ${sim.label}，等待运营商回执。');
    _safeNotify();
    if (isDemo) {
      unawaited(_advanceDemoSmsReceipt(message.key, requestId));
    }
    return CommandResult.ok('已提交到 ${device.alias} · ${sim.label}。');
  }

  /// 仅演示模式使用的本地回执节奏；正式构建由 Host 的真实 sms_status 驱动。
  Future<void> _advanceDemoSmsReceipt(String key, String requestId) async {
    final generation = _roleGeneration;
    await _wait(smsAcceptedDelay);
    if (!_isAlive(generation) || _role != DeviceRole.client) return;
    var message = messageByKey(key);
    if (message == null || message.requestId != requestId || message.status != SmsStatus.queued) return;
    final device = deviceById(message.hostId);
    if (device == null || !device.reachable) {
      _updateMessage(message.copyWith(
        status: SmsStatus.unknown,
        error: '已提交后设备离线，未取得运营商回执，不会自动重发。',
      ));
      _safeNotify();
      return;
    }
    message = message.copyWith(status: SmsStatus.sent, receiptAt: _clock());
    _updateMessage(message);
    _safeNotify();
    await _wait(smsReceiptDelay);
    if (!_isAlive(generation) || _role != DeviceRole.client) return;
    message = messageByKey(key);
    if (message == null || message.requestId != requestId || message.status != SmsStatus.sent) return;
    final currentDevice = deviceById(message.hostId);
    if (currentDevice == null || !currentDevice.reachable) {
      _updateMessage(message.copyWith(
        status: SmsStatus.unknown,
        error: '已交给设备，但未取得运营商送达回执。',
      ));
      _safeNotify();
      return;
    }
    _updateMessage(message.copyWith(
      status: SmsStatus.delivered,
      receiptAt: _clock(),
    ));
    _safeNotify();
  }

  void _updateMessage(SmsMessage replacement) {
    final index = _messages.indexWhere((m) => m.key == replacement.key);
    if (index >= 0) _messages[index] = replacement;
  }

  Future<CommandResult> retrySms(String sourceKey) async {
    final original = messageByKey(sourceKey);
    if (original == null || original.incoming) {
      return const CommandResult.blocked('not_outgoing', '只能重试自己发出的短信。');
    }
    if (original.status != SmsStatus.failed && original.status != SmsStatus.unknown) {
      return const CommandResult.blocked('not_retriable', '该短信当前状态不能重试。');
    }
    if (!routeReadyForSms(original.hostId, original.profileId)) {
      return CommandResult.blocked('route_unavailable', routeBlockReason(original.hostId, original.profileId));
    }
    final now = _clock();
    final requestId = _nextId('sms');
    if (!isDemo) {
      // 重试必须重新走一次真实的 sms_send，而不是只插一条本地状态。
      final native = await _nativeCall('clientSend', {
        'op': 'sms_send',
        'requestId': requestId,
        'args': jsonEncode({
          'number': original.address,
          'body': original.body,
          'profileId': original.profileId,
        }),
      });
      if (native == null || native['ok'] != true) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'sms_failed',
          (native?['message'] as String?) ?? '被控手机未能提交短信，原记录已保留。',
        );
      }
    }
    final replacement = original.copyWith(
      id: 'local-${now.microsecondsSinceEpoch}-${++_idSequence}',
      timestamp: now,
      status: isDemo ? SmsStatus.queued : SmsStatus.sent,
      receiptAt: null,
      error: null,
      requestId: requestId,
    );
    _messages.add(replacement);
    _audit('已通过 ${deviceById(original.hostId)?.alias ?? original.hostId} 重新提交短信。');
    _safeNotify();
    if (isDemo) {
      unawaited(_advanceDemoSmsReceipt(replacement.key, requestId));
    }
    return const CommandResult.ok('已作为新请求重新提交。');
  }

  Future<CommandResult> simulateIncomingSms({
    required String hostId,
    String? profileId,
    String? address,
    String? body,
    String? smsId,
  }) async {
    if (_role != DeviceRole.client) {
      return const CommandResult.blocked('no_role', '只有主控可以接收远端短信。');
    }
    final device = deviceById(hostId);
    if (device == null || !device.reachable) {
      return const CommandResult.blocked('host_offline', '设备离线，无法接收新短信。');
    }
    if (!device.can(PermissionScope.smsRead)) {
      return const CommandResult.blocked('permission_denied', '该设备未授予读取短信权限。');
    }
    final sim = profileId != null ? device.simById(profileId) : device.activeSims.firstOrNull;
    if (sim == null || !sim.enabled) {
      return const CommandResult.blocked('profile_unavailable', '目标号码不可用。');
    }
    final id = smsId ?? _nextId('sms-in');
    final key = '${device.hostId}:$id';
    if (messageByKey(key) != null) {
      // 显式按 (hostId, smsId) 去重，事件重放不会增加未读数。
      return const CommandResult.ok('重复事件已忽略。');
    }
    final target = address ?? (hostId == 'travel' ? '+447700900222' : '+8613912345678');
    final text = body ?? (hostId == 'travel'
        ? 'Vodafone: Your new verification code is 608214. Never share it.'
        : '【${sim.carrier}】新消息已同步到 TailPhone。');
    final message = SmsMessage(
      id: id,
      hostId: device.hostId,
      profileId: sim.id,
      address: target,
      localNumber: sim.number,
      body: text,
      timestamp: _clock(),
      incoming: true,
      status: SmsStatus.delivered,
    );
    _messages.add(message);
    final conversationKey = message.conversation;
    _unread[conversationKey.value] = (_unread[conversationKey.value] ?? 0) + 1;
    final seq = device.eventSeq + 1 + _deviceEventSequence++;
    _replaceDevice(device.copyWith(eventSeq: seq, lastSyncCursor: 'sms:$id'));
    _audit('${device.alias} · ${sim.label} 收到新短信（${target == '10086' ? target : '已隐藏号码'}）。');
    _safeNotify();
    return const CommandResult.ok('新短信已存入统一收件箱。');
  }

  static String? extractOtp(String body) {
    final looksLikeOtp = RegExp(r'(验证码|校验码|动态码|verification code|one[- ]time code|\bOTP\b|\bcode\b)', caseSensitive: false)
        .hasMatch(body);
    if (!looksLikeOtp) return null;
    final matches = RegExp(r'(?<![0-9])([0-9]{4,8})(?![0-9])').allMatches(body);
    for (final match in matches) {
      final candidate = match.group(1)!;
      if (candidate.length >= 4) return candidate;
    }
    return null;
  }

  // ---------------------------------------------------------------------- host

  Future<CommandResult> refreshActivation({bool demoComplete = false}) async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以检查特权桥。');
    }
    final snapshot = _host!;
    if (snapshot.activation == ActivationPhase.active) {
      await refreshTelephonyCapabilities();
      await refreshHostSims();
      return const CommandResult.ok('特权桥已激活。');
    }
    final generation = _roleGeneration;
    _host = snapshot.copyWith(
      activation: ActivationPhase.activating,
      activationMessage: '正在检查特权进程、签名与 Binder 状态…',
    );
    _safeNotify();
    if (isDemo && demoComplete) {
      await _wait(hostActivationDelay);
      if (!_isAlive(generation) || _role != DeviceRole.host) {
        return const CommandResult.blocked('interrupted', '激活检查被角色切换中断。');
      }
      _host = _host!.copyWith(
        activation: ActivationPhase.active,
        activationMessage: '特权桥在线：精确通话状态、音频路由与 Binder 可用。',
      );
      await _native.invoke('refreshActivation');
      await refreshTelephonyCapabilities();
      _audit('ADB 特权桥检查通过，可以开启托管。');
      _safeNotify();
      return const CommandResult.ok('特权桥已激活。');
    }
    final result = await _native.invoke('refreshActivation');
    if (!_isAlive(generation) || _role != DeviceRole.host) {
      return const CommandResult.blocked('interrupted', '激活检查被角色切换中断。');
    }
    if (result != null && result['ok'] != false) {
      final phase = _parseActivation(result['activation'] as String?);
      _host = _host!.copyWith(
        activation: phase,
        activationMessage: (result['message'] as String?) ?? _activationMessageFor(phase),
      );
      await refreshTelephonyCapabilities();
      // 激活状态变化后重新读取订阅：托管刚就绪时号码才真正可读。
      await refreshHostSims();
      _safeNotify();
      return phase.canHost
          ? CommandResult.ok(_host!.activationMessage ?? '电话能力已就绪。')
          : CommandResult.blocked('not_activated', _host!.activationMessage ?? '尚未获得可用的电话能力。');
    }
    _host = _host!.copyWith(
      activation: isDemo ? ActivationPhase.requiresActivation : ActivationPhase.failed,
      activationMessage: isDemo
          ? '预览模式未连接真实特权桥。运行 ADB 激活后，在真机上由系统回报激活状态。'
          : '激活检查失败：${(result?['message'] as String?) ?? '原生桥不可用'}',
    );
    _safeNotify();
    return CommandResult.blocked('not_activated', _host!.activationMessage ?? '尚未获得可用的电话能力。');
  }

  ActivationPhase _parseActivation(String? raw) {
    switch (raw) {
      case 'active':
        return ActivationPhase.active;
      case 'publicApi':
        return ActivationPhase.publicApi;
      case 'activating':
        return ActivationPhase.activating;
      case 'failed':
        return ActivationPhase.failed;
      case 'unavailable':
        return ActivationPhase.unavailable;
      default:
        return ActivationPhase.requiresActivation;
    }
  }

  String _activationMessageFor(ActivationPhase phase) {
    switch (phase) {
      case ActivationPhase.active:
        return '特权桥在线，可以开启托管。';
      case ActivationPhase.publicApi:
        return '公开 API 模式：短信、拨号与接听可用，通话语音与切卡不可用。';
      case ActivationPhase.requiresActivation:
        return '尚未获得电话能力，可先授权公开 API，或用 root/ADB 激活特权通道。';
      case ActivationPhase.activating:
        return '正在检查特权进程…';
      case ActivationPhase.failed:
        return '激活检查失败，请查看诊断并重新执行激活。';
      case ActivationPhase.unavailable:
        return '当前设备不支持特权电话桥。';
    }
  }

  // ------------------------------------------------ 电话能力分级与激活通道

  /// 拉取并缓存原生电话能力清单。
  ///
  /// 失败（含预览模式）时清空缓存，由 [telephonyCapabilitySnapshot] 回落到
  /// 按激活阶段推导的保守视图，界面不会因此空白。
  Future<CommandResult> refreshTelephonyCapabilities() async {
    final result = await _nativeCall('getTelephonyCapabilities');
    if (result == null || result['ok'] == false) {
      _telephonyCapabilities = null;
      return CommandResult.blocked(
        (result?['code'] as String?) ?? 'native_unavailable',
        (result?['message'] as String?) ?? '无法读取电话能力清单，原生接口不可用。',
      );
    }
    _telephonyCapabilities = _parseCapabilitySnapshot(result);
    return const CommandResult.ok('电话能力清单已更新。');
  }

  /// 读取本机**真实**订阅并写入 [HostSnapshot.sims]，取代演示种子 SIM。
  ///
  /// 原生 `getHostTelephonyStatus`（无参数）返回
  /// `{ok, mode, capabilities, statusJson}`，其中 `statusJson` 解析后就是电话层
  /// `status` op 的结果。字段映射规则：
  /// - `id` = `subscriptions[].id.toString()`：**必须是 subId 的数字字符串**，
  ///   因为控制面 `profileId` 会按整数解析成 `subscriptionId`；用 `sim1` 之类的
  ///   别名会让下发的命令落空。
  /// - `label` = `label` ?? `displayName` ?? `carrierName` ?? `SIM ${slot + 1}`
  /// - `slotIndex` = `slot`；`carrier` = `carrierName` ?? ''
  /// - `number` = `phoneNumber` ?? ''：Android 通常不向普通应用暴露本机号码，
  ///   运营商也未必写入 SIM，**这里绝不编造号码或尾号**（见 [SimProfile.tailLabel]）。
  /// - `iccid` = `iccid` ?? ''；`active` = `active`
  /// - 信号与网络类型取 `signalLevel` / `signalDbm` / `cellularNetworkType`，
  ///   缺失时用保守默认（无信号 -113 dBm、网络类型 `—`），不假装已注册。
  ///
  /// 未托管（HostService 未运行）时原生会返回 `host_service_not_running`，这是
  /// 正常状态：静默保持原状即可，界面另有「开启托管后可读取号码」的说明，不弹错误。
  Future<CommandResult> refreshHostSims() async {
    if (isDemo) return const CommandResult.ok();
    final result = await _nativeCall('getHostTelephonyStatus');
    if (result == null) {
      return const CommandResult.blocked('native_unavailable', '原生电话状态接口不可用。');
    }
    if (result['ok'] == false) {
      return CommandResult.blocked(
        (result['code'] as String?) ?? 'status_unavailable',
        (result['message'] as String?) ?? '无法读取本机订阅。',
      );
    }
    final raw = result['statusJson'];
    Map<String, Object?> status;
    if (raw is Map) {
      // 原生按约定回 JSON 字符串；若某天直接回 Map 也照样接受。
      status = Map<String, Object?>.from(raw);
    } else {
      final text = raw is String ? raw : null;
      if (text == null || text.trim().isEmpty) {
        return const CommandResult.blocked('empty_status', '原生未返回电话状态。');
      }
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map) throw const FormatException('status is not an object');
        status = Map<String, Object?>.from(decoded);
      } catch (_) {
        return const CommandResult.blocked('invalid_status', '原生电话状态格式无法解析。');
      }
    }
    final subscriptions = status['subscriptions'];
    if (subscriptions is! List) {
      return const CommandResult.blocked('no_subscriptions', '原生未返回订阅列表。');
    }
    final sims = <SimProfile>[];
    for (final item in subscriptions) {
      if (item is! Map) continue;
      final map = Map<String, Object?>.from(item);
      final rawId = map['id'];
      final id = rawId is num
          ? '${rawId.toInt()}'
          : (rawId is String ? rawId.trim() : '');
      // subId 必须是数字字符串，否则控制面无法把 profileId 映射回订阅。
      if (id.isEmpty || int.tryParse(id) == null) continue;
      final slot = (map['slot'] as num?)?.toInt() ?? sims.length;
      final signalLevel = (map['signalLevel'] as num?)?.toInt() ?? 0;
      final networkType = (map['cellularNetworkType'] as String?)?.trim() ?? '';
      final cellularState = (map['cellularState'] as String?)?.trim() ?? '';
      // 先用系统注册状态判断是否在网；旧数据没有 cellularState 时才退回信号强度。
      final inService = cellularState.isNotEmpty
          ? (cellularState == 'in_service' || cellularState == 'inService')
          : signalLevel > 0;
      sims.add(
        SimProfile(
          id: id,
          label: _firstNonEmpty([
            map['label'] as String?,
            map['displayName'] as String?,
            map['carrierName'] as String?,
            'SIM ${slot + 1}',
          ]),
          slotIndex: slot,
          carrier: (map['carrierName'] as String?)?.trim() ?? '',
          number: (map['phoneNumber'] as String?)?.trim() ?? '',
          iccid: (map['iccid'] as String?)?.trim() ?? '',
          // 保持既有语义：active 表示订阅槽位已激活；是否在网另看
          // voiceRegistered/dataRegistered（inService）。
          active: map['active'] == true,
          enabled: true,
          signalLevel: signalLevel,
          signalDbm: (map['signalDbm'] as num?)?.toInt() ?? (inService ? -85 : -113),
          networkType: networkType.isEmpty ? '—' : networkType,
          voiceRegistered: inService,
          dataRegistered: inService,
        ),
      );
    }
    sims.sort((a, b) => a.slotIndex.compareTo(b.slotIndex));
    final host = _host;
    if (host == null) {
      return const CommandResult.blocked('not_ready', '本机被控状态尚未就绪。');
    }
    final model = (result['deviceModel'] as String?)?.trim() ?? '';
    final os = (result['deviceOs'] as String?)?.trim() ?? '';
    // 本机存储同样是可选信息：老原生层不返回时保持未知，不显示 0 B。
    final storage = _parseStorage(status['storageTotalBytes'], status['storageFreeBytes']);
    final battery = status['battery'];
    int? batteryLevel;
    bool? charging;
    if (battery is Map) {
      batteryLevel = (battery['level'] as num?)?.toInt();
      charging = battery['charging'] as bool?;
    }
    // 空列表也要写入：真机上没有订阅时必须清掉演示数据，而不是保留旧值。
    _host = host.copyWith(
      sims: sims,
      model: model.isNotEmpty ? model : host.model,
      osLabel: os.isNotEmpty ? os : host.osLabel,
      batteryLevel: batteryLevel != null && batteryLevel >= 0 ? batteryLevel : host.batteryLevel,
      charging: charging ?? host.charging,
      nodeIp: (_tailnet.nodeIp ?? '').isNotEmpty ? _tailnet.nodeIp : host.nodeIp,
      nodeName: _tailnet.nodeName.isNotEmpty ? _tailnet.nodeName : host.nodeName,
      nodeId: host.nodeId,
      storageTotalBytes: storage?.$1 ?? host.storageTotalBytes,
      storageFreeBytes: storage?.$2 ?? host.storageFreeBytes,
    );
    _safeNotify();
    if (sims.isEmpty) {
      return const CommandResult.blocked('no_subscriptions', '本机当前没有可用订阅。');
    }
    return const CommandResult.ok('本机订阅已更新。');
  }

  static String _firstNonEmpty(List<String?> candidates) {
    for (final candidate in candidates) {
      final trimmed = candidate?.trim() ?? '';
      if (trimmed.isNotEmpty) return trimmed;
    }
    return '';
  }

  TelephonyCapabilitySnapshot _parseCapabilitySnapshot(Map<String, Object?> raw) {
    return TelephonyCapabilitySnapshot(
      mode: (raw['mode'] as String?) ?? '',
      privileged: raw['privileged'] == true,
      capabilities: _parseOps(raw['capabilities']),
      publicApiCapabilities: _parseOps(raw['publicApiCapabilities']),
      channels: _parseChannels(raw['channels']),
    );
  }

  Set<TelephonyOp> _parseOps(Object? raw) {
    final ops = <TelephonyOp>{};
    if (raw is List) {
      for (final value in raw) {
        if (value is! String) continue;
        final op = TelephonyOpX.fromWire(value);
        if (op != null) ops.add(op);
      }
    }
    return ops;
  }

  List<TelephonyChannel> _parseChannels(Object? raw) {
    final channels = <TelephonyChannel>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is! Map) continue;
        final map = Map<String, Object?>.from(item);
        final id = map['id'] as String?;
        if (id == null || id.isEmpty) continue;
        channels.add(
          TelephonyChannel(
            id: id,
            label: (map['label'] as String?) ?? id,
            detail: (map['detail'] as String?) ?? '',
            available: map['available'] as bool?,
            active: map['active'] == true,
          ),
        );
      }
    }
    return channels;
  }

  /// 原生接口不可用时的兜底视图：只按激活阶段推导，不猜测通道可用性。
  TelephonyCapabilitySnapshot _fallbackCapabilitySnapshot(ActivationPhase? phase) {
    final privileged = phase?.isPrivileged ?? false;
    final canHost = phase?.canHost ?? false;
    return TelephonyCapabilitySnapshot(
      mode: privileged ? 'privileged-shell' : 'public-api',
      privileged: privileged,
      capabilities: privileged
          ? TelephonyOp.values.toSet()
          : (canHost ? Set<TelephonyOp>.of(publicApiOps) : const <TelephonyOp>{}),
      publicApiCapabilities: Set<TelephonyOp>.of(publicApiOps),
      channels: [
        TelephonyChannel(
          id: 'public-api',
          label: '公开 API 模式',
          detail: '系统公开接口即可完成短信与通话控制，重启后依然有效。',
          available: true,
          active: !privileged,
        ),
        TelephonyChannel(
          id: 'root',
          label: 'root 自动激活',
          detail: '手机已 root 时由 App 自行激活，重启后无需电脑。',
          available: null,
          active: privileged,
        ),
        TelephonyChannel(
          id: 'adb',
          label: 'ADB 激活',
          detail: '在电脑上执行一次 ADB 命令激活；设备或应用重启后需要重跑。',
          available: null,
          active: false,
        ),
        TelephonyChannel(
          id: 'shizuku',
          label: 'Shizuku',
          detail: '一次无线调试授权即可；但拿不到通话语音。',
          available: null,
          active: false,
        ),
      ],
    );
  }

  /// 申请短信与电话的运行时权限（会弹系统权限框，异步返回）。
  Future<CommandResult> requestTelephonyPermissions() async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以申请电话与短信权限。');
    }
    if (isDemo) {
      return const CommandResult.blocked('demo_only', '预览模式不会弹出系统权限框，请在真机上操作。');
    }
    final result = await _nativeCall('requestTelephonyPermissions');
    if (result == null || result['ok'] == false) {
      return CommandResult.blocked(
        (result?['code'] as String?) ?? 'native_unavailable',
        (result?['message'] as String?) ?? '原生权限接口不可用。',
      );
    }
    final denied = <String>[];
    final deniedRaw = result['denied'];
    if (deniedRaw is List) {
      for (final value in deniedRaw) {
        if (value is String && value.isNotEmpty) denied.add(value);
      }
    }
    await refreshTelephonyCapabilities();
    _safeNotify();
    final message = (result['message'] as String?) ?? '已处理电话与短信权限申请。';
    if (denied.isNotEmpty) {
      return CommandResult.blocked('permission_denied', message);
    }
    _audit('已申请短信与电话权限，电话能力清单已刷新。');
    return CommandResult.ok(message);
  }

  /// 探测 root 真实可用性（会弹 Magisk 授权框，较慢）。
  Future<CommandResult> probeRoot() async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以检测 root。');
    }
    if (isDemo) {
      return const CommandResult.blocked('demo_only', '预览模式不探测真实 root。');
    }
    final result = await _nativeCall('probeRoot');
    if (result == null || result['ok'] == false) {
      return CommandResult.blocked(
        (result?['code'] as String?) ?? 'native_unavailable',
        (result?['message'] as String?) ?? '原生 root 探测接口不可用。',
      );
    }
    final available = result['available'] == true;
    await refreshTelephonyCapabilities();
    _safeNotify();
    final message = (result['message'] as String?) ??
        (available ? '检测到可用的 root，可以直接自动激活。' : '未检测到可用的 root。');
    _audit(available ? 'root 探测通过，可以自动激活。' : 'root 探测未通过。');
    return available
        ? CommandResult.ok(message)
        : CommandResult.blocked('root_unavailable', message);
  }

  /// 经指定通道激活特权能力：`root` / `adb` / `shizuku`。
  ///
  /// ADB 通道会在结果里返回需要在电脑上执行的 `command`，已写入
  /// [activationCommand] 供界面展示与复制。
  Future<CommandResult> activatePrivileged(String channel) async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以激活特权能力。');
    }
    if (isDemo) {
      return const CommandResult.blocked('demo_only', '预览模式不会执行真实的特权激活。');
    }
    final result = await _nativeCall('activatePrivileged', {'channel': channel});
    if (result == null) {
      return const CommandResult.blocked('native_unavailable', '原生激活接口不可用。');
    }
    final command = result['command'] as String?;
    if (command != null && command.trim().isNotEmpty) {
      _nativeActivationCommand = command;
    }
    await refreshTelephonyCapabilities();
    _safeNotify();
    final message = (result['message'] as String?) ?? '特权激活请求已提交。';
    if (result['ok'] == false) {
      return CommandResult.blocked(
        (result['code'] as String?) ?? 'activation_failed',
        message,
      );
    }
    _audit('已请求通过所选通道激活特权能力。');
    return CommandResult.ok(message);
  }

  /// 申请 Shizuku 授权。Shizuku 只能提升部分特权服务，拿不到通话语音。
  Future<CommandResult> requestShizukuPermission() async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以申请 Shizuku 授权。');
    }
    if (isDemo) {
      return const CommandResult.blocked('demo_only', '预览模式不会连接真实 Shizuku。');
    }
    final result = await _nativeCall('requestShizukuPermission');
    if (result == null) {
      return const CommandResult.blocked('native_unavailable', '原生 Shizuku 接口不可用。');
    }
    final granted = result['granted'] == true;
    await refreshTelephonyCapabilities();
    _safeNotify();
    final message = (result['message'] as String?) ??
        (granted ? 'Shizuku 授权已生效。' : '未获得 Shizuku 授权。');
    _audit(granted ? '已获得 Shizuku 授权。' : 'Shizuku 授权未通过。');
    return granted
        ? CommandResult.ok(message)
        : CommandResult.blocked((result['code'] as String?) ?? 'shizuku_denied', message);
  }

  Future<CommandResult> setHosting(bool enabled) async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以开启托管。');
    }
    final snapshot = _host!;
    if (snapshot.hosting == enabled) return const CommandResult.ok();
    if (enabled) {
      if (!snapshot.activation.canHost) {
        return const CommandResult.blocked(
          'activation_required',
          '尚未获得电话能力，请先完成公开 API 授权或特权激活。',
        );
      }
      // 局域网直连模式（lanOnly）不需要内置 tsnet 节点：控制面直接监听 TCP。
      // 系统 Tailnet 模式仍然要求节点在线，因为 Go 的 StartSystemTailnetListener
      // 依然监听在 tsnet 节点上。
      if (!_lanOnly && !tailnetOnline) {
        return const CommandResult.blocked('tailnet_offline', '请先登录内置 Tailnet，再开启远程托管。');
      }
      if (snapshot.switchingSim) {
        return const CommandResult.blocked('sim_switching', '号码正在切换中，请等待业务注册完成。');
      }
    }
    final nativeResult = await _native.invoke('setHosting', {'enabled': enabled});
    if (!isDemo && (nativeResult == null || nativeResult['ok'] == false)) {
      return CommandResult.blocked(
        (nativeResult?['code'] as String?) ?? 'native_unavailable',
        (nativeResult?['message'] as String?) ?? '原生托管服务未能应用该状态，远程托管保持原状。',
      );
    }
    if (!isDemo) {
      // 托管开启即启动 Host 控制面（tsnet 监听 + 电话桥命令分发）；失败则回滚托管状态。
      // 局域网模式（lanOnly）绑 0.0.0.0，不需要 tailnet 节点。
      final control = enabled
          ? await _nativeCall('hostStartControl', {
              'nodeHandle': _nativeNodeHandle ?? '',
              'hostId': snapshot.hostId,
              'bindAddress': _lanOnly ? '0.0.0.0' : '',
              // 系统 Tailnet 直连：监听仍在 tsnet 节点上，但改走 LAN 式鉴权，
              // 让已经通过系统级 tailnet 到达的主控不必自己入网。
              'systemTailnet': _systemTailnet,
            })
          : await _nativeCall('hostStopControl');
      if (enabled && (control == null || control['ok'] == false)) {
        await _native.invoke('setHosting', {'enabled': false});
        return CommandResult.blocked(
          (control?['code'] as String?) ?? 'control_plane_failed',
          (control?['message'] as String?) ?? '无法在 Tailnet 上启动控制面，托管保持关闭。',
        );
      }
      // 托管期间保持网络与 CPU 可用，并监听网络变化让 tsnet 重新枚举网卡。
      await _nativeCall('setSessionKeepAlive', {'enabled': enabled});
      if (enabled) {
        await syncHostState();
        _startHostTimers();
      } else {
        _stopHostTimers();
      }
    }
    _host = snapshot.copyWith(
      hosting: enabled,
      // 暂停或退出托管时立刻让二维码、待确认请求失效，恢复后必须重新确认授权。
      clearPairingSession: !enabled,
      pendingPairs: enabled ? snapshot.pendingPairs : const [],
    );
    if (!isDemo) await store.setString('tp.hostWanted', enabled ? '1' : '0');
    _audit(enabled ? '已开启远程托管，仅已授权主控可连接。' : '已暂停远程托管，拒绝新命令并关闭远程会话。');
    _safeNotify();
    return CommandResult.ok(enabled ? '托管已开启。' : '托管已暂停，授权列表保留。');
  }

  Future<CommandResult> generatePairingCode() async {
    if (_role != DeviceRole.host) return const CommandResult.blocked('not_host', '只有被控角色可生成配对码。');
    final snapshot = _host!;
    if (!snapshot.canHost) {
      return const CommandResult.blocked('hosting_off', '请先激活并开启托管，再生成配对二维码。');
    }
    // LAN 模式不依赖 tsnet 节点：地址由原生 hostPairingCode 返回的 QR 载荷提供
    // （Go 侧已实现 LAN IPv4 + 端口），所以这里只对非 LAN 模式要求节点在线。
    if (!_lanOnly && (!tailnetOnline || snapshot.nodeIp.isEmpty)) {
      return const CommandResult.blocked('tailnet_offline', 'Tailnet 节点不在线，无法生成有效访问地址。');
    }
    final now = _clock();
    var secret = _randomToken(24);
    var address = '${snapshot.nodeIp}:8443';
    var expiresAt = now.add(const Duration(minutes: 2));
    // 主机公钥与传输方式必须原样带进二维码：主控端用 pub 固定主机身份、
    // 用 transport 判断走 Tailnet 还是直连（lan / system-tailnet）。
    // 重建载荷时漏掉这两个字段，主控端就只能走 tsnet。
    var hostPublicKey = '';
    var transport = 'tailnet';
    // 主机在控制面里的身份：tailnet 模式是 tsnet 节点 id，LAN / 系统 tailnet 直连
    // 模式下是 LANNodeID(主机公钥)。必须用原生 hostPairingCode 给的值，不能用
    // snapshot.nodeId，否则主控端会把两种身份混在一起（PEER_MISMATCH）。
    var hostNodeId = snapshot.nodeId;
    if (!isDemo) {
      // 真实配对码由 Go 侧生成（一次性凭据 + 到期时间 + 本机公钥指纹），Dart 不参与密钥派生。
      final native = await _nativeCall('hostPairingCode');
      final payloadRaw = native?['payload'] as String?;
      final nativeExpiry = (native?['expiresAt'] as num?)?.toInt();
      if (native == null || native['ok'] == false || payloadRaw == null || nativeExpiry == null) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'pairing_failed',
          (native?['message'] as String?) ?? '无法生成配对码，请确认托管已开启。',
        );
      }
      final decoded = jsonDecode(payloadRaw) as Map<String, Object?>;
      secret = decoded['secret'] as String? ?? secret;
      final nativeAddress = (native['address'] as String?)?.trim() ?? '';
      if (nativeAddress.isNotEmpty) {
        address = nativeAddress;
      } else if (_lanOnly) {
        // 局域网直连的地址只能由原生给出（真实 LAN IPv4 + 端口）。Dart 侧自己拼
        // nodeIp:8443 会得到一个不存在的地址，主控扫码后必然连不上——宁可明确失败。
        return const CommandResult.blocked('pairing_failed', '局域网直连未返回可用地址，无法生成配对码。');
      }
      expiresAt = DateTime.fromMillisecondsSinceEpoch(nativeExpiry);
      hostPublicKey = (decoded['pub'] as String?) ?? '';
      transport = (decoded['transport'] as String?) ?? 'tailnet';
      hostNodeId = (decoded['nodeId'] as String?) ?? hostNodeId;
    }
    final payload = jsonEncode({
      'v': 3,
      'hostId': snapshot.hostId,
      'nodeId': hostNodeId,
      'addr': address,
      'secret': secret,
      'exp': expiresAt.millisecondsSinceEpoch,
      'pub': hostPublicKey,
      'transport': transport,
    });
    _host = snapshot.copyWith(
      pairingSession: PairingSession(
        hostId: snapshot.hostId,
        nodeId: hostNodeId,
        address: address,
        secret: secret,
        payload: payload,
        createdAt: now,
        expiresAt: expiresAt,
      ),
      pendingPairs: const [],
      nodeId: hostNodeId,
      nodeIp: address.split(':').first,
    );
    _audit('已生成一次性配对码，有效期 2 分钟。');
    _safeNotify();
    return const CommandResult.ok('配对码已生成，2 分钟内有效。');
  }

  Future<CommandResult> simulatePairingRequest() async {
    if (!isDemo) return const CommandResult.blocked('demo_only', '该操作仅在预览模式中可用。');
    final snapshot = _host!;
    final session = snapshot.pairingSession;
    if (!snapshot.canHost || session == null || session.isExpired(_clock())) {
      return const CommandResult.blocked('pairing_expired', '配对码不存在或已过期，请重新生成。');
    }
    if (snapshot.pendingPairs.isNotEmpty) {
      return const CommandResult.blocked('pair_pending', '已有一条待确认的配对请求。');
    }
    final request = PairRequest(
      id: 'pair-${++_pairSequence}-${_clock().millisecondsSinceEpoch}',
      clientName: '新的主力机',
      model: 'Xiaomi 15 · Android 15',
      fingerprint: 'SHA256:4d2b81f07e16c9a58b7f3e10',
      receivedAt: _clock(),
            permissions: defaultControllerPermissions,
      nodeVerified: true,
    );
    _host = snapshot.copyWith(pendingPairs: [request]);
    _audit('收到新的主控配对请求，已通过 WhoIs 校验节点身份，等待本机确认。');
    _safeNotify();
    return const CommandResult.ok('已收到配对请求，请在本机确认授权范围。');
  }

  /// 从原生控制面同步待确认请求与已授权主控（真实模式下取代模拟数据）。
  Future<void> syncHostState() async {
    if (isDemo || _role != DeviceRole.host) return;
    final snapshot = _host;
    if (snapshot == null) return;
    // 真实订阅的刷新**不依赖托管是否开启**：未托管时用户同样需要看到本机号码，
    // 插拔卡也应当被反映出来（原生未托管时会回 host_service_not_running，静默即可）。
    await refreshHostSims();
    await refreshHostAuthorization();
    // 后台自动恢复托管 / 特权桥稍后挂载时，Dart 侧必须同步刷新真实激活模式，
    // 否则界面会长期停在“公开 API 模式已在使用”，直到用户手动点刷新激活。
    final activation = await _native.invoke('refreshActivation');
    if (_role != DeviceRole.host || _host == null) return;
    if (activation != null && activation['ok'] != false) {
      final phase = _parseActivation(activation['activation'] as String?);
      final message = (activation['message'] as String?) ?? _activationMessageFor(phase);
      if (_host!.activation != phase || _host!.activationMessage != message) {
        _host = _host!.copyWith(activation: phase, activationMessage: message);
      }
    }
    await refreshTelephonyCapabilities();
    _safeNotify();
  }

  /// 刷新被控端的授权主控列表（及托管中的待确认配对请求）。
  ///
  /// 已授权列表**不依赖托管是否开启**：关闭托管后仍要能查看/调整每台主控的
  /// 权限范围，否则用户无从重新授予远程控制。
  Future<void> refreshHostAuthorization() async {
    if (isDemo || _role != DeviceRole.host) return;
    final snapshot = _host;
    if (snapshot == null) return;
    final pending = (_host?.hosting ?? false) ? await _nativeCall('hostPendingPairings') : null;
    final clients = await _nativeCall('hostPairedClients');
    if (pending == null && clients == null) return;

    final requests = <PairRequest>[];
    final pendingRaw = pending?['pending'];
    if (pendingRaw is List) {
      for (final item in pendingRaw) {
        if (item is! Map) continue;
        final permissionsRaw = item['permissions'];
        final permissions = <PermissionScope>{};
        if (permissionsRaw is String && permissionsRaw.isNotEmpty) {
          final decoded = jsonDecode(permissionsRaw);
          if (decoded is List) {
            for (final entry in decoded) {
              if (entry is String) permissions.addAll(_permissionsFromWire(entry));
            }
          }
        }
        requests.add(
          PairRequest(
            // Go 的 ListPendingPairings 不返回明文 token（只存 sha256）。本机当前
            // 二维码的 secret 就是待确认请求对应的 token，用它兜底；否则批准时
            // 原生会报「参数 token 不能为空」。
            id: (item['token'] as String?)?.isNotEmpty == true
                ? item['token'] as String
                : (snapshot.pairingSession?.secret ?? ''),
            clientName: (item['clientName'] as String?)?.trim().isNotEmpty == true
                ? item['clientName'] as String
                : '新的主力机',
            model: 'Android · 节点已校验',
            fingerprint: (item['publicKey'] as String?) ?? '',
            receivedAt: DateTime.fromMillisecondsSinceEpoch(
              (item['requestedAt'] as num?)?.toInt() ?? _clock().millisecondsSinceEpoch,
            ),
            permissions: permissions.isEmpty ? defaultControllerPermissions : permissions,
            nodeVerified: true,
          ),
        );
      }
    }

    final devices = <AuthorizedDevice>[];
    final clientsRaw = clients?['clients'];
    if (clientsRaw is List) {
      for (final item in clientsRaw) {
        if (item is! Map) continue;
        final permissionsRaw = item['permissions'];
        final permissions = <PermissionScope>{};
        if (permissionsRaw is String && permissionsRaw.isNotEmpty) {
          final decoded = jsonDecode(permissionsRaw);
          if (decoded is List) {
            for (final entry in decoded) {
              if (entry is String) permissions.addAll(_permissionsFromWire(entry));
            }
          }
        }
        devices.add(
          AuthorizedDevice(
            clientId: (item['clientId'] as String?) ?? '',
            name: (item['name'] as String?)?.trim().isNotEmpty == true
                ? item['name'] as String
                : '已授权主控',
            model: (item['nodeId'] as String?) ?? '',
            fingerprint: (item['publicKey'] as String?) ?? '',
            pairedAt: DateTime.fromMillisecondsSinceEpoch(
              (item['pairedAt'] as num?)?.toInt() ?? _clock().millisecondsSinceEpoch,
            ),
            lastSeen: DateTime.fromMillisecondsSinceEpoch(
              (item['lastSeenAt'] as num?)?.toInt() ?? _clock().millisecondsSinceEpoch,
            ),
            permissions: permissions,
          ),
        );
      }
    }
    _host = _host!.copyWith(
      pendingPairs: requests,
      authorizedDevices: devices,
    );
    _safeNotify();
  }

  Future<CommandResult> confirmPairing(String requestId) async {
    final snapshot = _host!;
    if (!snapshot.hosting) {
      return const CommandResult.blocked('hosting_off', '托管已暂停，配对请求已失效。');
    }
    final request = snapshot.pendingPairs.where((p) => p.id == requestId).firstOrNull;
    if (request == null) {
      return const CommandResult.blocked('not_found', '配对请求已失效或已处理。');
    }
    final session = snapshot.pairingSession;
    if (session == null || session.isExpired(_clock())) {
      _host = snapshot.copyWith(pendingPairs: const [], clearPairingSession: true);
      _safeNotify();
      return const CommandResult.blocked('pairing_expired', '配对码已过期，请重新生成后让主控扫码。');
    }
    if (!isDemo) {
      // request.id 即 Go 侧一次性 pairing token；权限按用户在本机的勾选提交。
      final native = await _nativeCall('hostApprovePairing', {
        'token': request.id,
        'permissions': jsonEncode(request.permissions.map(_wirePermission).toList()),
      });
      if (native == null || native['ok'] == false) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'pairing_failed',
          (native?['message'] as String?) ?? '授权未能生效，请重新生成配对码。',
        );
      }
    }
    final device = AuthorizedDevice(
      clientId: 'client-${_nextId('new')}',
      name: request.clientName,
      model: request.model,
      fingerprint: request.fingerprint,
      pairedAt: _clock(),
      lastSeen: _clock(),
      permissions: request.permissions,
    );
    _host = snapshot.copyWith(
      authorizedDevices: [...snapshot.authorizedDevices, device],
      pendingPairs: const [],
      clearPairingSession: true,
    );
    _audit('已授权 ${device.name}，范围：${device.permissions.map((p) => p.label).join('、')}。');
    _safeNotify();
    return const CommandResult.ok('配对完成，授权已生效。');
  }

  Future<CommandResult> rejectPairing(String requestId) async {
    final snapshot = _host!;
    final exists = snapshot.pendingPairs.any((p) => p.id == requestId);
    if (!exists) return const CommandResult.blocked('not_found', '配对请求已失效。');
    if (!isDemo) {
      await _nativeCall('hostRejectPairing', {'token': requestId});
    }
    _host = snapshot.copyWith(pendingPairs: const [], clearPairingSession: true);
    _audit('已拒绝配对请求，当前二维码同时失效。');
    _safeNotify();
    return const CommandResult.ok('已拒绝配对请求。');
  }

  Future<CommandResult> revokeAuthorizedDevice(String clientId) async {
    final snapshot = _host!;
    final device = snapshot.authorizedDevices.where((d) => d.clientId == clientId).firstOrNull;
    if (device == null) return const CommandResult.blocked('not_found', '设备授权不存在。');
    _host = snapshot.copyWith(
      authorizedDevices: snapshot.authorizedDevices.where((d) => d.clientId != clientId).toList(),
    );
    if (!isDemo) {
      await _nativeCall('hostRevokeClient', {'clientId': clientId});
    }
    _audit('已撤销 ${device.name} 的授权，立即断开并释放其媒体会话。');
    _safeNotify();
    return const CommandResult.ok('已撤销该设备的全部权限。');
  }

  Future<CommandResult> setAuthorizedPermission(
    String clientId,
    PermissionScope scope,
    bool enabled,
  ) async {
    final snapshot = _host!;
    final target = snapshot.authorizedDevices.where((d) => d.clientId == clientId).firstOrNull;
    if (target == null) return const CommandResult.blocked('not_found', '设备授权不存在。');
    final isCallControl = scope == PermissionScope.dial || scope == PermissionScope.callControl;
    final currentlyEnabled = target.permissions.contains(PermissionScope.callControl);
    if (isCallControl ? currentlyEnabled == enabled : target.permissions.contains(scope) == enabled) {
      return const CommandResult.ok();
    }
    final nextPermissions = Set<PermissionScope>.of(target.permissions);
    if (isCallControl) {
      if (enabled) {
        nextPermissions.addAll({PermissionScope.dial, PermissionScope.callControl});
      } else {
        nextPermissions.removeAll({PermissionScope.dial, PermissionScope.callControl});
      }
    } else if (enabled) {
      nextPermissions.add(scope);
    } else {
      nextPermissions.remove(scope);
    }
    if (nextPermissions.isEmpty) {
      // 被控端 Go 侧明确要求至少保留一项权限（避免误把主控锁死成"连上也做不了任何事"），
      // 所以这里先给出可执行的提示，而不是把空列表发下去换回一个 INVALID_FIELD。
      return const CommandResult.blocked(
        'last_permission',
        '至少要保留一项权限；要完全取消这台主控的访问，请使用「撤销授权」。',
      );
    }
    if (!isDemo) {
      // 权限必须由被控端原生落库；只有原生确认成功才改本地状态，失败保持原值。
      final wire = nextPermissions.map(_wirePermission).toSet().toList()..sort();
      final native = await _nativeCall('hostSetClientPermissions', {
        'clientId': clientId,
        'permissions': wire.join(','),
      });
      if (_disposed) return const CommandResult.blocked('disposed', '应用状态已释放。');
      if (native == null || native['ok'] == false) {
        return CommandResult.blocked(
          (native?['code'] as String?) ?? 'permission_failed',
          (native?['message'] as String?) ?? '授权范围未能生效，请在被控端重试。',
        );
      }
    }
    _host = _host!.copyWith(
      authorizedDevices: _host!.authorizedDevices
          .map((device) => device.clientId == clientId
              ? device.copyWith(permissions: nextPermissions)
              : device)
          .toList(),
    );
    _audit('已更新远程授权范围：${scope.label}${enabled ? '允许' : '禁止'}。');
    _safeNotify();
    return const CommandResult.ok();
  }

  Future<CommandResult> switchSim(String profileId) async {
    if (_role != DeviceRole.host) {
      return const CommandResult.blocked('not_host', '只有被控角色可以切换本机号码。');
    }
    final snapshot = _host!;
    if (!snapshot.canHost) {
      return const CommandResult.blocked('hosting_off', '请先激活并开启托管。');
    }
    if (!snapshot.privileged) {
      return const CommandResult.blocked(
        'privilege_required',
        '公开 API 模式无法切换 SIM 配置，请先完成 root 或 ADB 特权激活。',
      );
    }
    if (snapshot.switchingSim) {
      return const CommandResult.blocked('sim_switching', '号码正在切换中，请等待当前操作完成。');
    }
    final target = snapshot.sims.where((s) => s.id == profileId).firstOrNull;
    if (target == null || !target.enabled) {
      return const CommandResult.blocked('sim_unavailable', '目标号码不可用。');
    }
    if (target.active && target.voiceRegistered) {
      return CommandResult.blocked('already_active', '${target.label} 已经是活动号码。');
    }
    final remaining = snapshot.cooldownRemaining(_clock());
    if (remaining > Duration.zero) {
      return CommandResult.blocked(
        'cooldown',
        '切卡冷却中，还需 ${remaining.inSeconds + 1} 秒。请勿连续快速切卡。',
      );
    }
    final generation = _roleGeneration;
    _host = snapshot.copyWith(
      simSwitchPhase: SimSwitchPhase.switching,
      simSwitchTargetId: profileId,
      lastSimSwitchMessage: '正在打开 SIM 卡 STK 菜单并切换到目标配置…',
    );
    _audit('开始切换号码到 ${target.label}，由特权进程执行系统 STK 流程。');
    _safeNotify();
    if (isDemo) {
      await _wait(hostSwitchActivatedDelay);
      if (!_isAlive(generation) || _role != DeviceRole.host || !(_host?.hosting ?? false)) {
        return const CommandResult.blocked('interrupted', '号码切换被中断，请重新核实活动号码。');
      }
      final current = _host!;
      _host = current.copyWith(
        sims: current.sims
            .map((sim) => sim.copyWith(active: sim.id == profileId))
            .toList(growable: false),
        simSwitchPhase: SimSwitchPhase.activated,
        lastSimSwitchMessage: '${target.label} 已激活，正在等待运营商网络与业务注册…',
      );
      _safeNotify();
      await _wait(hostSwitchServiceDelay);
      if (!_isAlive(generation) || _role != DeviceRole.host || !(_host?.hosting ?? false)) {
        return const CommandResult.blocked('interrupted', '号码切换后未完成业务注册，请重新核实活动号码。');
      }
      _host = _host!.copyWith(
        simSwitchPhase: SimSwitchPhase.serviceReady,
        lastSimSwitchAt: _clock(),
        lastSimSwitchMessage: '${target.label} · ${target.tailLabel} 已激活，业务注册完成。',
      );
      _audit('${target.label} 激活并完成业务注册；进入 15 秒切卡冷却。');
      _safeNotify();
      return CommandResult.ok('${target.label} 已激活并完成业务注册。');
    }

    // 真实模式：调用原生 switchHostSim → TelephonyBridgeController.switch_profile。
    // 必须提供完整 ICCID 作为可靠目标；只改本地 active 标志不算切卡成功。
    final native = await _nativeCall('switchHostSim', {
      'targetLabel': target.label,
      'expectedIccid': target.iccid,
      'requestId': _nextId('switch'),
    });
    if (!_isAlive(generation) || _role != DeviceRole.host || !(_host?.hosting ?? false)) {
      return const CommandResult.blocked('interrupted', '号码切换被中断，请重新核实活动号码。');
    }
    if (native == null || native['ok'] != true) {
      final code = (native?['code'] as String?) ?? 'switch_failed';
      final message = (native?['message'] as String?) ?? '切卡未能完成，请核实当前活动号码。';
      _host = _host?.copyWith(
        simSwitchPhase: SimSwitchPhase.failed,
        lastSimSwitchMessage: message,
      );
      _audit('切卡到 ${target.label} 未完成：$code');
      _safeNotify();
      return CommandResult.blocked(code, message);
    }
    // 用真实订阅刷新结果判断是否已注册，而不是直接假设成功。
    await refreshHostSims();
    if (!_isAlive(generation) || _role != DeviceRole.host) {
      return const CommandResult.blocked('interrupted', '号码切换被中断，请重新核实活动号码。');
    }
    final refreshed = _host?.sims.where((sim) => sim.id == profileId).firstOrNull;
    final ready = refreshed != null && refreshed.active && refreshed.voiceRegistered;
    _host = _host?.copyWith(
      simSwitchPhase: ready ? SimSwitchPhase.serviceReady : SimSwitchPhase.activated,
      lastSimSwitchAt: _clock(),
      lastSimSwitchMessage: ready
          ? '${target.label} · ${target.tailLabel} 已激活，业务注册完成。'
          : '${target.label} 已启用，但尚未检测到运营商业务注册，请核实。',
    );
    _audit(ready ? '${target.label} 激活并完成业务注册；进入 15 秒切卡冷却。' : '已启用 ${target.label}，但业务尚未注册。');
    _safeNotify();
    if (!ready) {
      return CommandResult.blocked('registration_pending', '${target.label} 已启用，但尚未检测到运营商业务注册，请在系统设置中核实。');
    }
    return CommandResult.ok('${target.label} 已激活并完成业务注册。');
  }

  String _randomToken(int length) {
    const chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
    return List.generate(length, (_) => chars[_random.nextInt(chars.length)]).join();
  }

  // ------------------------------------------------------------------- helpers

  String _nextId(String prefix) =>
      '$prefix-${_clock().millisecondsSinceEpoch}-${++_idSequence}';

  String formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    if (minutes >= 60) {
      final hours = minutes ~/ 60;
      return '${hours.toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
}

/// 应用锁开启/关闭结果：成功与否及原生返回的强生物识别可用性。
class AppLockActionResult {
  const AppLockActionResult({
    required this.ok,
    required this.enabled,
    this.code,
    this.message,
    this.strongAvailable,
    this.strongCode,
  });

  final bool ok;
  final bool enabled;
  final String? code;
  final String? message;
  final bool? strongAvailable;
  final String? strongCode;

  /// 开启失败是否因为设备尚未录入可用的强生物识别。
  ///
  /// 原生失败码：`biometric_not_enrolled`(11) / `biometric_no_hardware`(12) 等；
  /// 旧版本只返回 strongAvailable=false 时也按未录入处理并引导去系统设置。
  bool get biometricEnrollmentMissing {
    if (ok) return false;
    return strongCode == '11' ||
        strongCode == 'ERROR_NONE_ENROLLED' ||
        strongCode == 'BIOMETRIC_ERROR_NONE_ENROLLED' ||
        code == 'biometric_not_enrolled' ||
        strongAvailable == false;
  }
}

/// 请求 POST_NOTIFICATIONS 的结果。
class NotificationPermissionResult {
  const NotificationPermissionResult({
    required this.granted,
    this.permanentlyDenied = false,
    this.notificationsBlocked = false,
    this.message,
  });

  final bool granted;

  /// 权限已授予但 App 级通知总开关被系统关闭（需去系统通知设置）。
  final bool notificationsBlocked;
  final bool permanentlyDenied;
  final String? message;
}
