/// 本机在同一时间只启用一种角色。
enum DeviceRole { client, host }

extension DeviceRoleX on DeviceRole {
  String get wireName => this == DeviceRole.client ? 'client' : 'host';
  String get title => this == DeviceRole.client ? '主控' : '被控';
  String get subtitle =>
      this == DeviceRole.client ? '管理其他手机' : '托管本机';

  static DeviceRole? fromWire(String? value) {
    switch (value) {
      case 'client':
        return DeviceRole.client;
      case 'host':
        return DeviceRole.host;
      default:
        return null;
    }
  }
}

enum ThemePreference { system, light, dark }

extension ThemePreferenceX on ThemePreference {
  String get label {
    switch (this) {
      case ThemePreference.system:
        return '跟随系统';
      case ThemePreference.light:
        return '浅色';
      case ThemePreference.dark:
        return '深色';
    }
  }
}

/// 把节点状态抽成 UI 直接消费的阶段。
enum TailnetPhase { unjoined, awaitingAuthorization, awaitingApproval, online, error }

extension TailnetPhaseX on TailnetPhase {
  bool get isOnline => this == TailnetPhase.online;
  bool get needsLogin =>
      this == TailnetPhase.unjoined || this == TailnetPhase.error;
  String get label {
    switch (this) {
      case TailnetPhase.unjoined:
        return '尚未加入';
      case TailnetPhase.awaitingAuthorization:
        return '等待浏览器授权';
      case TailnetPhase.awaitingApproval:
        return '等待设备批准';
      case TailnetPhase.online:
        return '节点在线';
      case TailnetPhase.error:
        return '连接异常';
    }
  }
}

class TailnetStatus {
  const TailnetStatus({
    this.phase = TailnetPhase.unjoined,
    this.nodeName = '',
    this.nodeIp,
    this.authUrl,
    this.message,
  });

  final TailnetPhase phase;
  final String nodeName;
  final String? nodeIp;
  final String? authUrl;
  final String? message;

  TailnetStatus copyWith({
    TailnetPhase? phase,
    String? nodeName,
    String? nodeIp,
    String? authUrl,
    String? message,
  }) {
    return TailnetStatus(
      phase: phase ?? this.phase,
      nodeName: nodeName ?? this.nodeName,
      nodeIp: nodeIp ?? this.nodeIp,
      authUrl: authUrl ?? this.authUrl,
      message: message ?? this.message,
    );
  }
}

enum ConnectionQuality { direct, relayed, unknown }

extension ConnectionQualityX on ConnectionQuality {
  String get label {
    switch (this) {
      case ConnectionQuality.direct:
        return '直接连接';
      case ConnectionQuality.relayed:
        return '加密中继';
      case ConnectionQuality.unknown:
        return '路径未知';
    }
  }
}

enum PermissionScope {
  smsRead,
  smsSend,
  statusRead,
  profileRead,
  dial,
  callAudio,
  callControl,
  profileSwitch,
  remoteControl,
}

extension PermissionScopeX on PermissionScope {
  String get label {
    switch (this) {
      case PermissionScope.smsRead:
        return '读取短信';
      case PermissionScope.smsSend:
        return '发送短信';
      case PermissionScope.statusRead:
        return '读取设备状态';
      case PermissionScope.profileRead:
        return '读取 SIM 信息';
      case PermissionScope.dial:
        return '拨打电话';
      case PermissionScope.callAudio:
        return '通话语音';
      case PermissionScope.callControl:
        return '接听与挂断';
      case PermissionScope.profileSwitch:
        return '切换号码';
      case PermissionScope.remoteControl:
        return '远程控制屏幕';
    }
  }

  String get hint {
    switch (this) {
      case PermissionScope.smsRead:
        return '同步收件箱与历史记录';
      case PermissionScope.smsSend:
        return '使用本机原卡发信';
      case PermissionScope.statusRead:
        return '同步设备型号、电量与网络';
      case PermissionScope.profileRead:
        return '同步运营商、号码与信号';
      case PermissionScope.dial:
        return '使用指定 SIM 发起呼叫';
      case PermissionScope.callAudio:
        return '通过加密 WebRTC 传输双向语音';
      case PermissionScope.callControl:
        return '接听、拒接与结束通话';
      case PermissionScope.profileSwitch:
        return '在已确认后切换活动号码';
      case PermissionScope.remoteControl:
        return '查看被控手机实时屏幕并模拟点击、返回与输入';
    }
  }
}

const Set<PermissionScope> allPermissions = {
  PermissionScope.smsRead,
  PermissionScope.smsSend,
  PermissionScope.statusRead,
  PermissionScope.profileRead,
  PermissionScope.dial,
  PermissionScope.callAudio,
  PermissionScope.callControl,
  PermissionScope.profileSwitch,
  PermissionScope.remoteControl,
};

class SimProfile {
  const SimProfile({
    required this.id,
    required this.label,
    required this.slotIndex,
    required this.carrier,
    required this.number,
    required this.iccid,
    required this.active,
    this.enabled = true,
    this.signalLevel = 4,
    this.signalDbm = -64,
    this.networkType = '5G',
    this.voiceRegistered = true,
    this.dataRegistered = true,
  });

  final String id;
  final String label;
  final int slotIndex;
  final String carrier;
  final String number;
  final String iccid;
  final bool active;
  final bool enabled;
  final int signalLevel;
  final int signalDbm;
  final String networkType;
  final bool voiceRegistered;
  final bool dataRegistered;

  Map<String, Object?> toJson() => {
        'id': id,
        'label': label,
        'slotIndex': slotIndex,
        'carrier': carrier,
        'number': number,
        'iccid': iccid,
        'active': active,
        'enabled': enabled,
        'signalLevel': signalLevel,
        'signalDbm': signalDbm,
        'networkType': networkType,
        'voiceRegistered': voiceRegistered,
        'dataRegistered': dataRegistered,
      };

  factory SimProfile.fromJson(Map<String, Object?> j) => SimProfile(
        id: (j['id'] as String?) ?? '',
        label: (j['label'] as String?) ?? 'SIM',
        slotIndex: (j['slotIndex'] as num?)?.toInt() ?? 0,
        carrier: (j['carrier'] as String?) ?? '',
        number: (j['number'] as String?) ?? '',
        iccid: (j['iccid'] as String?) ?? '',
        active: (j['active'] as bool?) ?? false,
        enabled: (j['enabled'] as bool?) ?? true,
        signalLevel: (j['signalLevel'] as num?)?.toInt() ?? 4,
        signalDbm: (j['signalDbm'] as num?)?.toInt() ?? -64,
        networkType: (j['networkType'] as String?) ?? '5G',
        voiceRegistered: (j['voiceRegistered'] as bool?) ?? true,
        dataRegistered: (j['dataRegistered'] as bool?) ?? true,
      );

  /// 号码未知时的占位符。绝不能退化成看起来像真号码的 `0000`。
  static const String unknownTail = '----';

  /// 号码是否已知。
  ///
  /// Android 通常不向普通应用暴露本机号码，运营商也未必把号码写进 SIM，
  /// 因此 [number] 为空是常态：这种情况必须如实显示未知，而不是编造尾号。
  bool get hasNumber => number.trim().length >= 4;

  /// 号码尾号；号码未知时返回 [unknownTail] 占位。
  String get tail {
    final trimmed = number.trim();
    return trimmed.length >= 4 ? trimmed.substring(trimmed.length - 4) : unknownTail;
  }

  /// 界面用的尾号片段：号码未知时明确写「尾号未知」。
  String get tailLabel => hasNumber ? '尾号 $tail' : '尾号未知';

  /// 界面用的号码本体：号码未知时给出明确文案，避免空白被当成缺数据。
  String get numberLabel => hasNumber ? number : '号码未知';

  /// 界面用的运营商：运营商未知时不留悬空分隔符。
  String get carrierLabel => carrier.trim().isEmpty ? '运营商未知' : carrier;

  /// 标题行：`label · carrier`；运营商未知时只保留 label。
  String get titleLine => carrier.trim().isEmpty ? label : '$label · $carrier';

  /// ICCID 尾号；ICCID 缺失或过短时返回 [unknownTail] 占位。
  String get iccidTail {
    final digits = iccid.replaceAll(' ', '');
    return digits.length >= 4 ? digits.substring(digits.length - 4) : unknownTail;
  }

  /// 界面用的 ICCID 尾号片段。
  String get iccidTailLabel => 'ICCID 尾号 $iccidTail';

  String get maskedIccid {
    final digits = iccid.replaceAll(' ', '');
    if (digits.isEmpty) return unknownTail;
    if (digits.length <= 8) return digits;
    return '${digits.substring(0, 4)} •••• •••• ${digits.substring(digits.length - 4)}';
  }

  SimProfile copyWith({
    String? id,
    String? label,
    int? slotIndex,
    String? carrier,
    String? number,
    String? iccid,
    bool? active,
    bool? enabled,
    int? signalLevel,
    int? signalDbm,
    String? networkType,
    bool? voiceRegistered,
    bool? dataRegistered,
  }) {
    return SimProfile(
      id: id ?? this.id,
      label: label ?? this.label,
      slotIndex: slotIndex ?? this.slotIndex,
      carrier: carrier ?? this.carrier,
      number: number ?? this.number,
      iccid: iccid ?? this.iccid,
      active: active ?? this.active,
      enabled: enabled ?? this.enabled,
      signalLevel: signalLevel ?? this.signalLevel,
      signalDbm: signalDbm ?? this.signalDbm,
      networkType: networkType ?? this.networkType,
      voiceRegistered: voiceRegistered ?? this.voiceRegistered,
      dataRegistered: dataRegistered ?? this.dataRegistered,
    );
  }
}

class TailPhoneDevice {
  const TailPhoneDevice({
    required this.hostId,
    required this.nodeId,
    required this.alias,
    required this.model,
    required this.osVersion,
    required this.online,
    required this.batteryLevel,
    required this.charging,
    required this.networkLabel,
    required this.quality,
    required this.tailnetIp,
    required this.latencyMs,
    required this.lastSeen,
    required this.pairedAt,
    required this.sims,
    required this.permissions,
    required this.authorized,
    this.enabled = true,
    this.eventSeq = 0,
    this.appVersion = '0.1.0',
    this.lastSyncCursor,
    this.temperatureC = 34.0,
  });

  final String hostId;
  final String nodeId;
  final String alias;
  final String model;
  final String osVersion;
  final bool online;
  final int batteryLevel;
  final bool charging;
  final String networkLabel;
  final ConnectionQuality quality;
  final String tailnetIp;
  final int latencyMs;
  final DateTime lastSeen;
  final DateTime pairedAt;
  final List<SimProfile> sims;
  final Set<PermissionScope> permissions;
  final bool authorized;
  final bool enabled;
  final int eventSeq;
  final String appVersion;
  final String? lastSyncCursor;
  final double temperatureC;

  Map<String, Object?> toJson() => {
        'hostId': hostId,
        'nodeId': nodeId,
        'alias': alias,
        'model': model,
        'osVersion': osVersion,
        'online': online,
        'batteryLevel': batteryLevel,
        'charging': charging,
        'networkLabel': networkLabel,
        'quality': quality.name,
        'tailnetIp': tailnetIp,
        'latencyMs': latencyMs,
        'lastSeen': lastSeen.millisecondsSinceEpoch,
        'pairedAt': pairedAt.millisecondsSinceEpoch,
        'sims': sims.map((s) => s.toJson()).toList(),
        'permissions': permissions.map((p) => p.name).toList(),
        'authorized': authorized,
        'enabled': enabled,
        'eventSeq': eventSeq,
        'appVersion': appVersion,
        'lastSyncCursor': lastSyncCursor,
        'temperatureC': temperatureC,
      };

  factory TailPhoneDevice.fromJson(Map<String, Object?> j) => TailPhoneDevice(
        hostId: (j['hostId'] as String?) ?? '',
        nodeId: (j['nodeId'] as String?) ?? '',
        alias: (j['alias'] as String?) ?? '备用机',
        model: (j['model'] as String?) ?? '',
        osVersion: (j['osVersion'] as String?) ?? '',
        online: (j['online'] as bool?) ?? false,
        batteryLevel: (j['batteryLevel'] as num?)?.toInt() ?? 0,
        charging: (j['charging'] as bool?) ?? false,
        networkLabel: (j['networkLabel'] as String?) ?? '',
        quality: ConnectionQuality.values.firstWhere(
          (q) => q.name == (j['quality'] as String?),
          orElse: () => ConnectionQuality.unknown,
        ),
        tailnetIp: (j['tailnetIp'] as String?) ?? '',
        latencyMs: (j['latencyMs'] as num?)?.toInt() ?? 0,
        lastSeen: DateTime.fromMillisecondsSinceEpoch((j['lastSeen'] as num?)?.toInt() ?? 0),
        pairedAt: DateTime.fromMillisecondsSinceEpoch((j['pairedAt'] as num?)?.toInt() ?? 0),
        sims: ((j['sims'] as List?) ?? const [])
            .whereType<Map>()
            .map((e) => SimProfile.fromJson(Map<String, Object?>.from(e)))
            .toList(),
        permissions: ((j['permissions'] as List?) ?? const [])
            .whereType<String>()
            .map((e) => PermissionScope.values.firstWhere(
                  (p) => p.name == e,
                  orElse: () => PermissionScope.smsRead,
                ))
            .toSet(),
        authorized: (j['authorized'] as bool?) ?? false,
        enabled: (j['enabled'] as bool?) ?? true,
        eventSeq: (j['eventSeq'] as num?)?.toInt() ?? 0,
        appVersion: (j['appVersion'] as String?) ?? '0.1.0',
        lastSyncCursor: j['lastSyncCursor'] as String?,
        temperatureC: (j['temperatureC'] as num?)?.toDouble() ?? 34.0,
      );

  bool get reachable => authorized && enabled && online;

  List<SimProfile> get activeSims =>
      sims.where((s) => s.enabled && s.active).toList(growable: false);

  SimProfile? simById(String profileId) {
    for (final sim in sims) {
      if (sim.id == profileId) return sim;
    }
    return null;
  }

  bool can(PermissionScope scope) => authorized && enabled && permissions.contains(scope);

  TailPhoneDevice copyWith({
    String? nodeId,
    String? alias,
    String? model,
    String? osVersion,
    bool? online,
    int? batteryLevel,
    bool? charging,
    String? networkLabel,
    ConnectionQuality? quality,
    String? tailnetIp,
    int? latencyMs,
    DateTime? lastSeen,
    DateTime? pairedAt,
    List<SimProfile>? sims,
    Set<PermissionScope>? permissions,
    bool? authorized,
    bool? enabled,
    int? eventSeq,
    String? appVersion,
    String? lastSyncCursor,
    double? temperatureC,
  }) {
    return TailPhoneDevice(
      hostId: hostId,
      nodeId: nodeId ?? this.nodeId,
      alias: alias ?? this.alias,
      model: model ?? this.model,
      osVersion: osVersion ?? this.osVersion,
      online: online ?? this.online,
      batteryLevel: batteryLevel ?? this.batteryLevel,
      charging: charging ?? this.charging,
      networkLabel: networkLabel ?? this.networkLabel,
      quality: quality ?? this.quality,
      tailnetIp: tailnetIp ?? this.tailnetIp,
      latencyMs: latencyMs ?? this.latencyMs,
      lastSeen: lastSeen ?? this.lastSeen,
      pairedAt: pairedAt ?? this.pairedAt,
      sims: sims ?? this.sims,
      permissions: permissions ?? this.permissions,
      authorized: authorized ?? this.authorized,
      enabled: enabled ?? this.enabled,
      eventSeq: eventSeq ?? this.eventSeq,
      appVersion: appVersion ?? this.appVersion,
      lastSyncCursor: lastSyncCursor ?? this.lastSyncCursor,
      temperatureC: temperatureC ?? this.temperatureC,
    );
  }
}

/// 统一收件箱的最小会话标识：设备 + 本机卡 + 对端地址。
class ConversationKey {
  const ConversationKey({
    required this.hostId,
    required this.profileId,
    required this.address,
  });

  final String hostId;
  final String profileId;
  final String address;

  String get value => '$hostId\u0000$profileId\u0000$address';

  @override
  bool operator ==(Object other) =>
      other is ConversationKey && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => 'ConversationKey($hostId, $profileId, $address)';
}

enum SmsStatus { queued, sent, delivered, failed, unknown }

extension SmsStatusX on SmsStatus {
  String get label {
    switch (this) {
      case SmsStatus.queued:
        return '已提交';
      case SmsStatus.sent:
        return '已发送';
      case SmsStatus.delivered:
        return '已送达';
      case SmsStatus.failed:
        return '发送失败';
      case SmsStatus.unknown:
        return '结果未知';
    }
  }

  bool get isPending => this == SmsStatus.queued || this == SmsStatus.sent;
}

class SmsMessage {
  const SmsMessage({
    required this.id,
    required this.hostId,
    required this.profileId,
    required this.address,
    required this.localNumber,
    required this.body,
    required this.timestamp,
    required this.incoming,
    this.status = SmsStatus.delivered,
    this.segmentIndex = 0,
    this.receiptAt,
    this.error,
    this.requestId,
  });

  /// 仅在线路内唯一；跨设备必须用 [key] 归并。
  final String id;
  final String hostId;
  final String profileId;
  final String address;
  final String localNumber;
  final String body;
  final DateTime timestamp;
  final bool incoming;
  final SmsStatus status;
  final int segmentIndex;
  final DateTime? receiptAt;
  final String? error;
  final String? requestId;

  String get key => '$hostId:$id';

  ConversationKey get conversation => ConversationKey(
        hostId: hostId,
        profileId: profileId,
        address: address,
      );

  SmsMessage copyWith({
    String? id,
    String? hostId,
    String? profileId,
    String? address,
    String? localNumber,
    String? body,
    DateTime? timestamp,
    bool? incoming,
    SmsStatus? status,
    int? segmentIndex,
    DateTime? receiptAt,
    String? error,
    String? requestId,
  }) {
    return SmsMessage(
      id: id ?? this.id,
      hostId: hostId ?? this.hostId,
      profileId: profileId ?? this.profileId,
      address: address ?? this.address,
      localNumber: localNumber ?? this.localNumber,
      body: body ?? this.body,
      timestamp: timestamp ?? this.timestamp,
      incoming: incoming ?? this.incoming,
      status: status ?? this.status,
      segmentIndex: segmentIndex ?? this.segmentIndex,
      receiptAt: receiptAt ?? this.receiptAt,
      error: error ?? this.error,
      requestId: requestId ?? this.requestId,
    );
  }
}

class DraftMessage {
  const DraftMessage({
    required this.draftId,
    required this.hostId,
    required this.profileId,
    required this.address,
    required this.body,
    required this.updatedAt,
  });

  final String draftId;
  final String? hostId;
  final String? profileId;
  final String address;
  final String body;
  final DateTime updatedAt;

  static const composeDraftId = 'compose';

  static String threadDraftId(ConversationKey key) => 'thread:${key.value}';

  DraftMessage copyWith({
    String? hostId,
    String? profileId,
    String? address,
    String? body,
    DateTime? updatedAt,
  }) {
    return DraftMessage(
      draftId: draftId,
      hostId: hostId ?? this.hostId,
      profileId: profileId ?? this.profileId,
      address: address ?? this.address,
      body: body ?? this.body,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

class ConversationView {
  const ConversationView({
    required this.key,
    required this.messages,
    required this.unreadCount,
    required this.latest,
    this.hasDraft = false,
  });

  final ConversationKey key;
  final List<SmsMessage> messages;
  final int unreadCount;
  final SmsMessage latest;
  final bool hasDraft;

  String get preview {
    final body = latest.body.replaceAll('\n', ' ');
    return latest.incoming ? body : '我：$body';
  }
}

enum CallDirection { incoming, outgoing }

enum CallPhase { connecting, ringing, active, ending }

enum CallOutcome { answered, missed, declined, cancelled, failed }

extension CallOutcomeX on CallOutcome {
  String get label {
    switch (this) {
      case CallOutcome.answered:
        return '已接听';
      case CallOutcome.missed:
        return '未接来电';
      case CallOutcome.declined:
        return '已拒接';
      case CallOutcome.cancelled:
        return '已取消';
      case CallOutcome.failed:
        return '呼叫失败';
    }
  }
}

class IncomingCall {
  const IncomingCall({
    required this.hostId,
    required this.callId,
    required this.profileId,
    required this.address,
    required this.receivedAt,
    required this.eventSeq,
  });

  final String hostId;
  final String callId;
  final String profileId;
  final String address;
  final DateTime receivedAt;
  final int eventSeq;

  String get key => '$hostId\u0000$callId';
}

enum AudioRoute { earpiece, speaker, bluetooth, wired }

extension AudioRouteX on AudioRoute {
  String get label {
    switch (this) {
      case AudioRoute.earpiece:
        return '听筒';
      case AudioRoute.speaker:
        return '免提';
      case AudioRoute.bluetooth:
        return '蓝牙';
      case AudioRoute.wired:
        return '有线耳机';
    }
  }
}

class ActiveCall {
  const ActiveCall({
    required this.hostId,
    required this.callId,
    required this.profileId,
    required this.address,
    required this.direction,
    required this.phase,
    required this.startedAt,
    required this.sessionId,
    required this.generation,
    required this.muted,
    required this.audioRoute,
    this.connectedAt,
    this.iceState = 'checking',
    this.mediaPath = '本地 TURN · 等待连通',
  });

  final String hostId;
  final String callId;
  final String profileId;
  final String address;
  final CallDirection direction;
  final CallPhase phase;
  final DateTime startedAt;
  final DateTime? connectedAt;
  final String sessionId;
  final int generation;
  final bool muted;
  final AudioRoute audioRoute;
  final String iceState;
  final String mediaPath;

  bool get isActive => phase == CallPhase.active;

  /// 只有精确 active 才打开上行，振铃/拨号阶段绝不传真人声音。
  bool get audioGateOpen => phase == CallPhase.active;

  Duration elapsed(DateTime now) {
    final from = connectedAt ?? startedAt;
    final d = now.difference(from);
    return d.isNegative ? Duration.zero : d;
  }

  ActiveCall copyWith({
    String? hostId,
    String? callId,
    String? profileId,
    String? address,
    CallDirection? direction,
    CallPhase? phase,
    DateTime? startedAt,
    DateTime? connectedAt,
    String? sessionId,
    int? generation,
    bool? muted,
    AudioRoute? audioRoute,
    String? iceState,
    String? mediaPath,
  }) {
    return ActiveCall(
      hostId: hostId ?? this.hostId,
      callId: callId ?? this.callId,
      profileId: profileId ?? this.profileId,
      address: address ?? this.address,
      direction: direction ?? this.direction,
      phase: phase ?? this.phase,
      startedAt: startedAt ?? this.startedAt,
      connectedAt: connectedAt ?? this.connectedAt,
      sessionId: sessionId ?? this.sessionId,
      generation: generation ?? this.generation,
      muted: muted ?? this.muted,
      audioRoute: audioRoute ?? this.audioRoute,
      iceState: iceState ?? this.iceState,
      mediaPath: mediaPath ?? this.mediaPath,
    );
  }
}

class CallRecord {
  const CallRecord({
    required this.id,
    required this.hostId,
    required this.callId,
    required this.profileId,
    required this.address,
    required this.direction,
    required this.startedAt,
    required this.durationSeconds,
    required this.outcome,
  });

  final String id;
  final String hostId;
  final String callId;
  final String profileId;
  final String address;
  final CallDirection direction;
  final DateTime startedAt;
  final int durationSeconds;
  final CallOutcome outcome;
}

class AuthorizedDevice {
  const AuthorizedDevice({
    required this.clientId,
    required this.name,
    required this.model,
    required this.fingerprint,
    required this.pairedAt,
    required this.lastSeen,
    required this.permissions,
    this.online = true,
  });

  final String clientId;
  final String name;
  final String model;
  final String fingerprint;
  final DateTime pairedAt;
  final DateTime lastSeen;
  final Set<PermissionScope> permissions;
  final bool online;

  AuthorizedDevice copyWith({
    String? name,
    String? model,
    String? fingerprint,
    DateTime? pairedAt,
    DateTime? lastSeen,
    Set<PermissionScope>? permissions,
    bool? online,
  }) {
    return AuthorizedDevice(
      clientId: clientId,
      name: name ?? this.name,
      model: model ?? this.model,
      fingerprint: fingerprint ?? this.fingerprint,
      pairedAt: pairedAt ?? this.pairedAt,
      lastSeen: lastSeen ?? this.lastSeen,
      permissions: permissions ?? this.permissions,
      online: online ?? this.online,
    );
  }
}

class PairRequest {
  const PairRequest({
    required this.id,
    required this.clientName,
    required this.model,
    required this.fingerprint,
    required this.receivedAt,
    required this.permissions,
    this.nodeVerified = false,
  });

  final String id;
  final String clientName;
  final String model;
  final String fingerprint;
  final DateTime receivedAt;
  final Set<PermissionScope> permissions;
  final bool nodeVerified;
}

class PairingSession {
  const PairingSession({
    required this.hostId,
    required this.nodeId,
    required this.address,
    required this.secret,
    required this.payload,
    required this.createdAt,
    required this.expiresAt,
  });

  final String hostId;
  final String nodeId;
  final String address;
  final String secret;
  final String payload;
  final DateTime createdAt;
  final DateTime expiresAt;

  bool isExpired(DateTime now) => !now.isBefore(expiresAt);

  Duration remaining(DateTime now) {
    final d = expiresAt.difference(now);
    return d.isNegative ? Duration.zero : d;
  }
}

enum ActivationPhase { unavailable, requiresActivation, activating, active, publicApi, failed }

extension ActivationPhaseX on ActivationPhase {
  String get label {
    switch (this) {
      case ActivationPhase.unavailable:
        return '不可用';
      case ActivationPhase.requiresActivation:
        return '需要 ADB 激活';
      case ActivationPhase.activating:
        return '正在检查特权桥';
      case ActivationPhase.active:
        return '特权桥已激活';
      case ActivationPhase.publicApi:
        return '公开 API 模式';
      case ActivationPhase.failed:
        return '激活失败';
    }
  }

  /// 特权通道（root/ADB/Shizuku）已激活，包含通话语音与切卡。
  bool get isPrivileged => this == ActivationPhase.active;

  /// 只要公开 API 或特权通道之一可用，就允许开启托管。
  bool get canHost => isPrivileged || this == ActivationPhase.publicApi;
}

/// 原生 `capabilities` 数组里的电话操作常量（与 `TelephonyOps` 的 wire 值一致）。
enum TelephonyOp {
  status,
  history,
  send,
  dial,
  answer,
  hangup,
  switchProfile,
  mediaPrepare,
  mediaStart,
  mediaStop,
}

extension TelephonyOpX on TelephonyOp {
  String get wireName {
    switch (this) {
      case TelephonyOp.status:
        return 'status';
      case TelephonyOp.history:
        return 'history';
      case TelephonyOp.send:
        return 'send';
      case TelephonyOp.dial:
        return 'dial';
      case TelephonyOp.answer:
        return 'answer';
      case TelephonyOp.hangup:
        return 'hangup';
      case TelephonyOp.switchProfile:
        return 'switch_profile';
      case TelephonyOp.mediaPrepare:
        return 'media_prepare';
      case TelephonyOp.mediaStart:
        return 'media_start';
      case TelephonyOp.mediaStop:
        return 'media_stop';
    }
  }

  /// 与原生 `TelephonyOps.describe()` 保持一致的中文名。
  String get label {
    switch (this) {
      case TelephonyOp.status:
        return '设备与通话状态';
      case TelephonyOp.history:
        return '短信与通话记录';
      case TelephonyOp.send:
        return '发送短信';
      case TelephonyOp.dial:
        return '拨出电话';
      case TelephonyOp.answer:
        return '接听来电';
      case TelephonyOp.hangup:
        return '挂断通话';
      case TelephonyOp.switchProfile:
        return '切换 SIM 配置';
      case TelephonyOp.mediaPrepare:
      case TelephonyOp.mediaStart:
        return '通话语音采集';
      case TelephonyOp.mediaStop:
        return '停止通话语音采集';
    }
  }

  static TelephonyOp? fromWire(String value) {
    for (final op in TelephonyOp.values) {
      if (op.wireName == value) return op;
    }
    return null;
  }
}

/// 公开 API 模式可以稳定提供的能力（无需电脑、重启后依然有效）。
const Set<TelephonyOp> publicApiOps = {
  TelephonyOp.status,
  TelephonyOp.history,
  TelephonyOp.send,
  TelephonyOp.dial,
  TelephonyOp.answer,
  TelephonyOp.hangup,
};

/// 一条激活通道：公开 API / ADB / root / Shizuku。
class TelephonyChannel {
  const TelephonyChannel({
    required this.id,
    required this.label,
    required this.detail,
    this.available,
    this.active = false,
  });

  /// `public-api` / `adb` / `root` / `shizuku`。
  final String id;
  final String label;
  final String detail;

  /// `null` 表示尚未探测（例如未探测 root），不代表不可用。
  final bool? available;
  final bool active;
}

/// `getTelephonyCapabilities` 的结果快照，供界面直接读取。
class TelephonyCapabilitySnapshot {
  const TelephonyCapabilitySnapshot({
    this.mode = '',
    this.privileged = false,
    this.capabilities = const <TelephonyOp>{},
    this.publicApiCapabilities = const <TelephonyOp>{},
    this.channels = const <TelephonyChannel>[],
  });

  /// `privileged-shell` 或 `public-api`。
  final String mode;
  final bool privileged;

  /// 当前真正可用的能力。
  final Set<TelephonyOp> capabilities;

  /// 公开 API 通道理论上能提供的能力（用于判断权限是否已授予）。
  final Set<TelephonyOp> publicApiCapabilities;
  final List<TelephonyChannel> channels;

  bool get isPublicApiMode => mode == 'public-api';

  /// 公开 API 的能力是否已经全部到手（未全部到手通常意味着权限未授予）。
  bool get publicApiReady =>
      publicApiCapabilities.isNotEmpty &&
      capabilities.containsAll(publicApiCapabilities);
}

enum SimSwitchPhase { idle, switching, activated, serviceReady, failed }

class HostSnapshot {
  const HostSnapshot({
    required this.hostId,
    required this.name,
    required this.model,
    required this.osLabel,
    required this.nodeId,
    required this.nodeName,
    required this.nodeIp,
    required this.activation,
    required this.hosting,
    required this.batteryLevel,
    required this.charging,
    required this.sims,
    required this.authorizedDevices,
    required this.pendingPairs,
    this.pairingSession,
    this.simSwitchPhase = SimSwitchPhase.idle,
    this.simSwitchTargetId,
    this.lastSimSwitchAt,
    this.lastSimSwitchMessage,
    this.activationMessage,
  });

  final String hostId;
  final String name;
  final String model;
  final String osLabel;
  final String nodeId;
  final String nodeName;
  final String nodeIp;
  final ActivationPhase activation;
  final bool hosting;
  final int batteryLevel;
  final bool charging;
  final List<SimProfile> sims;
  final List<AuthorizedDevice> authorizedDevices;
  final List<PairRequest> pendingPairs;
  final PairingSession? pairingSession;
  final SimSwitchPhase simSwitchPhase;
  final String? simSwitchTargetId;
  final DateTime? lastSimSwitchAt;
  final String? lastSimSwitchMessage;
  final String? activationMessage;

  /// 公开 API 模式同样允许开启托管，只是能力受限（没有通话语音与切卡）。
  bool get canHost => activation.canHost && hosting;

  /// 是否已获得可开启托管的能力（不论是否正在托管）。
  bool get canStartHosting => activation.canHost;

  /// 只有特权通道激活后才能使用通话语音与切卡。
  bool get privileged => activation.isPrivileged;
  bool get switchingSim =>
      simSwitchPhase == SimSwitchPhase.switching ||
      simSwitchPhase == SimSwitchPhase.activated;

  SimProfile? get activeSim {
    for (final sim in sims) {
      if (sim.enabled && sim.active) return sim;
    }
    return null;
  }

  /// 展示用的当前业务线路：优先在网的 active 卡，避免把 slot 已激活但
  /// 无服务的占位订阅（如 lifecell）当作正在共享的号码。
  SimProfile? get primarySim {
    for (final sim in sims) {
      if (sim.enabled && sim.active && sim.voiceRegistered) return sim;
    }
    return activeSim;
  }

  static const simSwitchCooldown = Duration(seconds: 15);

  Duration cooldownRemaining(DateTime now) {
    final last = lastSimSwitchAt;
    if (last == null) return Duration.zero;
    final left = last.add(simSwitchCooldown).difference(now);
    return left.isNegative ? Duration.zero : left;
  }

  HostSnapshot copyWith({
    String? hostId,
    String? name,
    String? model,
    String? osLabel,
    String? nodeId,
    String? nodeName,
    String? nodeIp,
    ActivationPhase? activation,
    bool? hosting,
    int? batteryLevel,
    bool? charging,
    List<SimProfile>? sims,
    List<AuthorizedDevice>? authorizedDevices,
    List<PairRequest>? pendingPairs,
    PairingSession? pairingSession,
    bool clearPairingSession = false,
    SimSwitchPhase? simSwitchPhase,
    String? simSwitchTargetId,
    DateTime? lastSimSwitchAt,
    String? lastSimSwitchMessage,
    String? activationMessage,
  }) {
    return HostSnapshot(
      hostId: hostId ?? this.hostId,
      name: name ?? this.name,
      model: model ?? this.model,
      osLabel: osLabel ?? this.osLabel,
      nodeId: nodeId ?? this.nodeId,
      nodeName: nodeName ?? this.nodeName,
      nodeIp: nodeIp ?? this.nodeIp,
      activation: activation ?? this.activation,
      hosting: hosting ?? this.hosting,
      batteryLevel: batteryLevel ?? this.batteryLevel,
      charging: charging ?? this.charging,
      sims: sims ?? this.sims,
      authorizedDevices: authorizedDevices ?? this.authorizedDevices,
      pendingPairs: pendingPairs ?? this.pendingPairs,
      pairingSession:
          clearPairingSession ? null : (pairingSession ?? this.pairingSession),
      simSwitchPhase: simSwitchPhase ?? this.simSwitchPhase,
      simSwitchTargetId: simSwitchTargetId ?? this.simSwitchTargetId,
      lastSimSwitchAt: lastSimSwitchAt ?? this.lastSimSwitchAt,
      lastSimSwitchMessage: lastSimSwitchMessage ?? this.lastSimSwitchMessage,
      activationMessage: activationMessage ?? this.activationMessage,
    );
  }
}

enum RoleSwitchStep { idle, checking, stoppingOldRole, cleaning, enablingNewRole, done, failed }

class RoleSwitchProgress {
  const RoleSwitchProgress({
    required this.step,
    this.from,
    this.to,
    this.message,
  });

  final RoleSwitchStep step;
  final DeviceRole? from;
  final DeviceRole? to;
  final String? message;

  bool get inProgress =>
      step != RoleSwitchStep.idle &&
      step != RoleSwitchStep.done &&
      step != RoleSwitchStep.failed;
}

class CommandResult {
  const CommandResult.ok([this.message]) : ok = true, code = null;
  const CommandResult.blocked(this.code, this.message) : ok = false;

  final bool ok;
  final String? code;
  final String? message;
}

class CallActionResult {
  const CallActionResult.ok({this.call}) : ok = true, code = null, message = null, conflict = null;
  const CallActionResult.blocked(this.code, this.message, {this.conflict})
      : ok = false,
        call = null;

  final bool ok;
  final String? code;
  final String? message;
  final ActiveCall? call;
  final IncomingCall? conflict;
}

class ActiveInteractionSummary {
  const ActiveInteractionSummary({
    required this.hasCall,
    required this.hasIncoming,
    required this.hasPendingSend,
    required this.hasProfileSwitch,
  });

  final bool hasCall;
  final bool hasIncoming;
  final bool hasPendingSend;
  final bool hasProfileSwitch;

  bool get blocked =>
      hasCall || hasIncoming || hasPendingSend || hasProfileSwitch;
}
