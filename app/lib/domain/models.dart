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
    this.identityProtection = '',
    this.identityError = '',
    this.identityMigrationIncomplete = false,
  });

  final TailnetPhase phase;
  final String nodeName;
  final String? nodeIp;
  final String? authUrl;
  final String? message;

  /// 节点私钥的保护方式，由原生 `getTailnetStatus` 上报：
  /// `keystore`（Android Keystore 内的 AES-GCM 包装）、`software-file`
  /// （Keystore 不可用时的明文回退）、`unavailable`（身份当前不可用：
  /// 旧明文身份尚未迁移，或 Keystore 密文无法解密）。空串表示尚未探测。
  final String identityProtection;

  /// 身份保护失败的原因（原生只回固定文案或异常消息，不含 seed、不含路径）。
  final String identityError;

  /// 旧明文身份文件删除失败：此时磁盘上可能同时存在密文与明文私钥。
  final bool identityMigrationIncomplete;

  /// 界面用的保护方式文案；未知时明确写「未知」，不猜测。
  ///
  /// `unavailable` 必须与「未知」区分：前者是**已确认的故障**，后者只是还没探测。
  String get identityProtectionLabel {
    switch (identityProtection) {
      case 'keystore':
        return 'Keystore 保护';
      case 'software-file':
        return '软件文件（Keystore 不可用）';
      case 'unavailable':
        return '身份不可用';
      default:
        return '未知';
    }
  }

  /// 只有 Keystore 保护才算真正安全；软件文件与不可用都是必须如实暴露的降级状态。
  bool get identityProtectedByKeystore => identityProtection == 'keystore';

  /// 身份当前不可用（已确认的故障，不是「未探测」）。
  bool get identityUnavailable => identityProtection == 'unavailable';

  /// 身份保护存在需要用户处理的问题：降级、不可用或明文文件残留。
  bool get identityNeedsAttention =>
      identityProtection == 'software-file' ||
      identityProtection == 'unavailable' ||
      identityMigrationIncomplete;

  TailnetStatus copyWith({
    TailnetPhase? phase,
    String? nodeName,
    String? nodeIp,
    String? authUrl,
    String? message,
    String? identityProtection,
    String? identityError,
    bool? identityMigrationIncomplete,
  }) {
    return TailnetStatus(
      phase: phase ?? this.phase,
      nodeName: nodeName ?? this.nodeName,
      nodeIp: nodeIp ?? this.nodeIp,
      authUrl: authUrl ?? this.authUrl,
      message: message ?? this.message,
      identityProtection: identityProtection ?? this.identityProtection,
      identityError: identityError ?? this.identityError,
      identityMigrationIncomplete:
          identityMigrationIncomplete ?? this.identityMigrationIncomplete,
    );
  }
}

enum ConnectionQuality { direct, relayed, unknown }

extension ConnectionQualityX on ConnectionQuality {
  String get label {
    switch (this) {
      case ConnectionQuality.direct:
        return '直连';
      case ConnectionQuality.relayed:
        return 'DERP 中继';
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
  callLog,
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
        return '拨打电话与接听挂断';
      case PermissionScope.callLog:
        return '通话记录';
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
        return '发起、接听、拒接与结束通话';
      case PermissionScope.callLog:
        return '读取被控端的系统通话记录';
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
  PermissionScope.callLog,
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
    this.appVersion = '0.3.0',
    this.lastSyncCursor,
    this.temperatureC = 34.0,
    this.storageTotalBytes = 0,
    this.storageFreeBytes = 0,
    this.connectionTransport = 'unknown',
    this.localAddress = '',
    this.remoteAddress = '',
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

  /// 被控端内部存储总量（字节）。0 表示未知：旧被控端不上报该字段，
  /// 界面必须显示「未知」而不是 0 B。
  final int storageTotalBytes;

  /// 被控端内部存储可用量（字节）。[storageTotalBytes] 为 0 时无意义。
  final int storageFreeBytes;

  /// 控制面实际使用的传输：`tailnet`（内置 tsnet）、`system-tailnet`（系统 Tailscale）、
  /// `lan`（局域网直连）或 `unknown`。这是路径展示和延迟解释的依据。
  final String connectionTransport;

  /// 本机与对端的实际连接地址（仅 IP，不含端口）；尚未连接时为空串。
  final String localAddress;
  final String remoteAddress;

  /// 路径主标签：系统 Tailscale / 局域网直连不会被误写成“路径未知”。
  String get pathLabel {
    switch (connectionTransport) {
      case 'lan':
        return '局域网直连';
      case 'system-tailnet':
        return '系统 Tailscale';
      default:
        return quality.label;
    }
  }

  bool get usesSystemTailscale => connectionTransport == 'system-tailnet';
  bool get isLanDirect => connectionTransport == 'lan';

  /// 是否拿到了可展示的存储信息。
  bool get hasStorage => storageTotalBytes > 0;

  /// 已用字节数；总量未知或数据异常时返回 0。
  int get storageUsedBytes {
    if (storageTotalBytes <= 0) return 0;
    final used = storageTotalBytes - storageFreeBytes;
    return used < 0 ? 0 : used;
  }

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
        'storageTotalBytes': storageTotalBytes,
        'storageFreeBytes': storageFreeBytes,
        'connectionTransport': connectionTransport,
        'localAddress': localAddress,
        'remoteAddress': remoteAddress,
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
        appVersion: (j['appVersion'] as String?) ?? '0.3.0',
        lastSyncCursor: j['lastSyncCursor'] as String?,
        temperatureC: (j['temperatureC'] as num?)?.toDouble() ?? 34.0,
        storageTotalBytes: (j['storageTotalBytes'] as num?)?.toInt() ?? 0,
        storageFreeBytes: (j['storageFreeBytes'] as num?)?.toInt() ?? 0,
        connectionTransport: (j['connectionTransport'] as String?) ?? 'unknown',
        localAddress: (j['localAddress'] as String?) ?? '',
        remoteAddress: (j['remoteAddress'] as String?) ?? '',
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
    int? storageTotalBytes,
    int? storageFreeBytes,
    String? connectionTransport,
    String? localAddress,
    String? remoteAddress,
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
      storageTotalBytes: storageTotalBytes ?? this.storageTotalBytes,
      storageFreeBytes: storageFreeBytes ?? this.storageFreeBytes,
      connectionTransport: connectionTransport ?? this.connectionTransport,
      localAddress: localAddress ?? this.localAddress,
      remoteAddress: remoteAddress ?? this.remoteAddress,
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
    this.mediaPath = '—',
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

/// 被控端**系统通话记录**里一条记录的方向。
///
/// 与本地会话记录（[CallRecord] + [CallOutcome]）不同：系统通话记录只知道
/// Android `CallLog.Calls.TYPE`，没有「已取消」这类本地状态，因此单独建模，
/// 不去套用本地枚举，避免把远端事实压进本地语义。
enum CallLogDirection { incoming, outgoing, missed, rejected, unknown }

extension CallLogDirectionX on CallLogDirection {
  String get wireName => switch (this) {
        CallLogDirection.incoming => 'incoming',
        CallLogDirection.outgoing => 'outgoing',
        CallLogDirection.missed => 'missed',
        CallLogDirection.rejected => 'rejected',
        CallLogDirection.unknown => 'unknown',
      };

  String get label => switch (this) {
        CallLogDirection.incoming => '已接来电',
        CallLogDirection.outgoing => '呼出',
        CallLogDirection.missed => '未接来电',
        CallLogDirection.rejected => '已拒接',
        CallLogDirection.unknown => '方向未知',
      };

  /// 未接或拒接都算「需要用户注意」的来电。
  bool get isUnanswered =>
      this == CallLogDirection.missed || this == CallLogDirection.rejected;

  /// 协议里 direction 是字符串；未知取值一律降级为 [CallLogDirection.unknown]，
  /// 绝不让一条陌生记录把整页丢掉。
  static CallLogDirection fromWire(Object? value) {
    switch (value) {
      case 'incoming':
        return CallLogDirection.incoming;
      case 'outgoing':
        return CallLogDirection.outgoing;
      case 'missed':
        return CallLogDirection.missed;
      case 'rejected':
        return CallLogDirection.rejected;
      default:
        return CallLogDirection.unknown;
    }
  }
}

/// 被控端系统通话记录的一条（Direct v3 `call_log` 的 `CallLogRecord`）。
///
/// 只在主控内存中缓存，不落盘：系统通话记录属于被控端隐私，主控只按需展示。
class CallLogEntry {
  const CallLogEntry({
    required this.callId,
    required this.hostId,
    required this.profileId,
    required this.number,
    required this.direction,
    required this.startedAt,
    required this.durationSec,
  });

  final String callId;
  final String hostId;
  final String profileId;
  final String number;
  final CallLogDirection direction;
  final DateTime startedAt;
  final int durationSec;

  /// 同一被控端内 callId 唯一；跨设备归并必须带 hostId。
  String get key => '$hostId\u0000$callId';

  /// 解析协议记录；缺 callId 时返回 null（调用方跳过该条）。
  static CallLogEntry? fromWire(Map<String, Object?> j, {String hostId = ''}) {
    final callId = ((j['callId'] as String?) ?? '').trim();
    if (callId.isEmpty) return null;
    final startedAtMs = (j['startedAt'] as num?)?.toInt() ?? 0;
    final duration = (j['durationSec'] as num?)?.toInt() ?? 0;
    return CallLogEntry(
      callId: callId,
      hostId: hostId.isNotEmpty ? hostId : ((j['hostId'] as String?) ?? ''),
      profileId: ((j['profileId'] as String?) ?? '').trim(),
      number: ((j['number'] as String?) ?? '').trim(),
      direction: CallLogDirectionX.fromWire(j['direction']),
      startedAt: DateTime.fromMillisecondsSinceEpoch(startedAtMs < 0 ? 0 : startedAtMs),
      durationSec: duration < 0 ? 0 : duration,
    );
  }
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
    this.storageTotalBytes = 0,
    this.storageFreeBytes = 0,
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

  /// 本机内部存储总量（字节）。0 表示未知（未取到 / 旧原生层未上报）。
  final int storageTotalBytes;

  /// 本机内部存储可用量（字节）。[storageTotalBytes] 为 0 时无意义。
  final int storageFreeBytes;

  /// 是否拿到了可展示的存储信息。
  bool get hasStorage => storageTotalBytes > 0;

  /// 已用字节数；总量未知或数据异常时返回 0。
  int get storageUsedBytes {
    if (storageTotalBytes <= 0) return 0;
    final used = storageTotalBytes - storageFreeBytes;
    return used < 0 ? 0 : used;
  }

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
    int? storageTotalBytes,
    int? storageFreeBytes,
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
      storageTotalBytes: storageTotalBytes ?? this.storageTotalBytes,
      storageFreeBytes: storageFreeBytes ?? this.storageFreeBytes,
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
