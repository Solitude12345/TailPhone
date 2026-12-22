import 'models.dart';
import '../l10n/l10n.dart';

final Map<String, String> kContacts = {
  '10086': tr('中国移动'),
  '10010': tr('中国联通'),
  '+8613912345678': tr('林夏'),
  '+447700900222': 'Vodafone UK',
  '+8613811112222': tr('妈妈'),
  '+8613988880000': tr('周末小组'),
  '+12025550101': 'Alex Chen',
  '+8613800138000': tr('家用机主号'),
  '+8613900139000': tr('工作机主号'),
  '+447700900123': tr('海外机号码'),
};

String contactNameFor(String address) => kContacts[address] ?? address;

String avatarInitialFor(String address) {
  final name = contactNameFor(address);
  if (name.isEmpty) return '#';
  if (name == address) {
    final digits = address.replaceAll(RegExp(r'[^0-9]'), '');
    return digits.isEmpty ? '#' : digits.substring(digits.length - 1);
  }
  return name.characters.first;
}

extension _FirstCharacter on String {
  Iterable<String> get characters sync* {
    for (final rune in runes) {
      yield String.fromCharCode(rune);
    }
  }
}

final _simHome1 = SimProfile(
  id: 'sim1',
  label: 'SIM 1',
  slotIndex: 0,
  carrier: tr('中国移动'),
  number: '+8613800138000',
  iccid: '89860300123456780001',
  active: true,
  signalLevel: 4,
  signalDbm: -61,
  networkType: '5G',
);

final _simHome2 = SimProfile(
  id: 'sim2',
  label: 'SIM 2',
  slotIndex: 1,
  carrier: tr('中国联通'),
  number: '+8618612345678',
  iccid: '89860100987654320002',
  active: false,
  signalLevel: 3,
  signalDbm: -78,
  networkType: '4G',
);

final _simWork1 = SimProfile(
  id: 'sim1',
  label: 'SIM 1',
  slotIndex: 0,
  carrier: tr('中国电信'),
  number: '+8613900139000',
  iccid: '89861100111122223331',
  active: true,
  signalLevel: 3,
  signalDbm: -73,
  networkType: '5G',
);

final _simWork2 = SimProfile(
  id: 'sim2',
  label: 'SIM 2',
  slotIndex: 1,
  carrier: tr('中国移动'),
  number: '+8613712343816',
  iccid: '89860300999988887772',
  active: true,
  signalLevel: 4,
  signalDbm: -58,
  networkType: '5G',
);

final _simTravel1 = SimProfile(
  id: 'sim1',
  label: 'SIM 1',
  slotIndex: 0,
  carrier: 'Vodafone UK',
  number: '+447700900123',
  iccid: '89445000123456789013',
  active: true,
  signalLevel: 3,
  signalDbm: -81,
  networkType: '5G',
);

final _simStudy1 = SimProfile(
  id: 'sim1',
  label: 'SIM 1',
  slotIndex: 0,
  carrier: tr('中国广电'),
  number: '+8619200137000',
  iccid: '89861500123456789991',
  active: true,
  signalLevel: 0,
  signalDbm: -113,
  networkType: '—',
  voiceRegistered: false,
  dataRegistered: false,
);

class SeedData {
  SeedData({
    required this.devices,
    required this.messages,
    required this.unread,
    required this.callHistory,
    required this.host,
    required this.incomingCalls,
  });

  final List<TailPhoneDevice> devices;
  final List<SmsMessage> messages;
  final Map<String, int> unread;
  final List<CallRecord> callHistory;
  final HostSnapshot host;
  final List<IncomingCall> incomingCalls;
}

SeedData buildSeedData(DateTime now) {
  final devices = <TailPhoneDevice>[
    TailPhoneDevice(
      hostId: 'home',
      nodeId: 'n_home_7c1a9f02',
      alias: tr('家用机'),
      model: 'Pixel 8 Pro',
      osVersion: 'Android 15',
      online: true,
      batteryLevel: 82,
      charging: true,
      networkLabel: tr('家庭 Wi-Fi'),
      quality: ConnectionQuality.direct,
      tailnetIp: '100.64.12.31',
      latencyMs: 18,
      lastSeen: now,
      pairedAt: now.subtract(const Duration(days: 6)),
      sims: [_simHome1, _simHome2],
      permissions: allPermissions,
      authorized: true,
      eventSeq: 41,
      lastSyncCursor: 'sms:2041',
    ),
    TailPhoneDevice(
      hostId: 'work',
      nodeId: 'n_work_3b92d814',
      alias: tr('工作机'),
      model: 'Xiaomi 14',
      osVersion: 'HyperOS · Android 15',
      online: true,
      batteryLevel: 64,
      charging: false,
      networkLabel: tr('5G · 中国移动'),
      quality: ConnectionQuality.relayed,
      tailnetIp: '100.64.12.32',
      latencyMs: 42,
      lastSeen: now,
      pairedAt: now.subtract(const Duration(days: 4)),
      sims: [_simWork1, _simWork2],
      permissions: allPermissions,
      authorized: true,
      eventSeq: 27,
      lastSyncCursor: 'sms:3120',
      temperatureC: 36.4,
    ),
    TailPhoneDevice(
      hostId: 'travel',
      nodeId: 'n_travel_b118e40c',
      alias: tr('海外机'),
      model: 'Galaxy S24',
      osVersion: 'Android 14',
      online: true,
      batteryLevel: 47,
      charging: false,
      networkLabel: '5G · Vodafone',
      quality: ConnectionQuality.direct,
      tailnetIp: '100.64.12.33',
      latencyMs: 31,
      lastSeen: now,
      pairedAt: now.subtract(const Duration(days: 2)),
      sims: [_simTravel1],
      permissions: {
        PermissionScope.smsRead,
        PermissionScope.smsSend,
        PermissionScope.dial,
        PermissionScope.callAudio,
        PermissionScope.callControl,
      },
      authorized: true,
      eventSeq: 12,
      lastSyncCursor: 'sms:1183',
      temperatureC: 33.1,
    ),
    TailPhoneDevice(
      hostId: 'study',
      nodeId: 'n_study_5e11c0aa',
      alias: tr('书房机'),
      model: 'Pixel 6a',
      osVersion: 'Android 14',
      online: false,
      batteryLevel: 28,
      charging: false,
      networkLabel: tr('上次 · 家庭 Wi-Fi'),
      quality: ConnectionQuality.unknown,
      tailnetIp: '100.64.12.34',
      latencyMs: 0,
      lastSeen: now.subtract(const Duration(hours: 2, minutes: 14)),
      pairedAt: now.subtract(const Duration(days: 18)),
      sims: [_simStudy1],
      permissions: {
        PermissionScope.smsRead,
        PermissionScope.smsSend,
        PermissionScope.dial,
        PermissionScope.callControl,
      },
      authorized: true,
      eventSeq: 9,
      lastSyncCursor: 'sms:640',
    ),
  ];

  SmsMessage msg({
    required String id,
    required String hostId,
    required String profileId,
    required String localNumber,
    required String address,
    required String body,
    required Duration ago,
    required bool incoming,
    SmsStatus status = SmsStatus.delivered,
  }) {
    return SmsMessage(
      id: id,
      hostId: hostId,
      profileId: profileId,
      address: address,
      localNumber: localNumber,
      body: body,
      timestamp: now.subtract(ago),
      incoming: incoming,
      status: status,
      receiptAt: incoming ? null : now.subtract(ago).add(const Duration(seconds: 2)),
    );
  }

  final messages = <SmsMessage>[
    msg(
      id: 'm-2041',
      hostId: 'home',
      profileId: 'sim1',
      localNumber: _simHome1.number,
      address: '10086',
      body: tr('【中国移动】您本月已使用 12.6 GB 流量。账户校验码 482913，5 分钟内有效，请勿转发他人。'),
      ago: const Duration(minutes: 6),
      incoming: true,
    ),
    msg(
      id: 'm-3108',
      hostId: 'work',
      profileId: 'sim2',
      localNumber: _simWork2.number,
      address: '+8613912345678',
      body: tr('晚点把设计稿发你，今晚辛苦啦。'),
      ago: const Duration(minutes: 18),
      incoming: true,
    ),
    msg(
      id: 'm-3107',
      hostId: 'work',
      profileId: 'sim2',
      localNumber: _simWork2.number,
      address: '+8613912345678',
      body: tr('收到，我看完回复你。'),
      ago: const Duration(minutes: 32),
      incoming: false,
    ),
    msg(
      id: 'm-1178',
      hostId: 'travel',
      profileId: 'sim1',
      localNumber: _simTravel1.number,
      address: '+447700900222',
      body: 'Vodafone: Your verification code is 731905. Never share this code.',
      ago: const Duration(minutes: 11),
      incoming: true,
    ),
    msg(
      id: 'm-9001',
      hostId: 'home',
      profileId: 'sim1',
      localNumber: _simHome1.number,
      address: '+8613988880000',
      body: tr('周末聚餐定在老地方，收到请回复。'),
      ago: const Duration(minutes: 25),
      incoming: true,
    ),
    msg(
      id: 'm-9001',
      hostId: 'work',
      profileId: 'sim1',
      localNumber: _simWork1.number,
      address: '+8613988880000',
      body: tr('周末聚餐定在老地方，收到请回复。'),
      ago: const Duration(minutes: 25),
      incoming: true,
    ),
    msg(
      id: 'm-9001',
      hostId: 'travel',
      profileId: 'sim1',
      localNumber: _simTravel1.number,
      address: '+8613988880000',
      body: tr('周末聚餐定在老地方，收到请回复。'),
      ago: const Duration(minutes: 25),
      incoming: true,
    ),
    msg(
      id: 'm-3096',
      hostId: 'work',
      profileId: 'sim1',
      localNumber: _simWork1.number,
      address: '+8613811112222',
      body: tr('到楼下了吗？'),
      ago: const Duration(minutes: 47),
      incoming: true,
    ),
    msg(
      id: 'm-3095',
      hostId: 'work',
      profileId: 'sim1',
      localNumber: _simWork1.number,
      address: '+8613811112222',
      body: tr('马上到，等我两分钟。'),
      ago: const Duration(minutes: 50),
      incoming: false,
    ),
    msg(
      id: 'm-3094',
      hostId: 'work',
      profileId: 'sim1',
      localNumber: _simWork1.number,
      address: '+8613811112222',
      body: tr('今天降温，穿厚点。'),
      ago: const Duration(minutes: 62),
      incoming: true,
    ),
    msg(
      id: 'm-2038',
      hostId: 'home',
      profileId: 'sim1',
      localNumber: _simHome1.number,
      address: '+12025550101',
      body: tr('资料已收到，谢谢！'),
      ago: const Duration(hours: 2, minutes: 3),
      incoming: false,
    ),
    msg(
      id: 'm-2037',
      hostId: 'home',
      profileId: 'sim1',
      localNumber: _simHome1.number,
      address: '+12025550101',
      body: 'Sent the files over — let me know if anything is missing.',
      ago: const Duration(hours: 2, minutes: 5),
      incoming: true,
    ),
    msg(
      id: 'm-3087',
      hostId: 'work',
      profileId: 'sim2',
      localNumber: _simWork2.number,
      address: '10010',
      body: tr('【中国联通】话费余额提醒：当前可用余额 86.40 元。'),
      ago: const Duration(hours: 5),
      incoming: true,
    ),
  ];

  final unread = <String, int>{
    const ConversationKey(hostId: 'home', profileId: 'sim1', address: '10086').value: 1,
    const ConversationKey(hostId: 'work', profileId: 'sim2', address: '+8613912345678').value: 1,
    const ConversationKey(hostId: 'travel', profileId: 'sim1', address: '+447700900222').value: 1,
    const ConversationKey(hostId: 'home', profileId: 'sim1', address: '+8613988880000').value: 1,
    const ConversationKey(hostId: 'work', profileId: 'sim1', address: '+8613988880000').value: 1,
    const ConversationKey(hostId: 'travel', profileId: 'sim1', address: '+8613988880000').value: 1,
  };

  final callHistory = <CallRecord>[
    CallRecord(
      id: 'rec-01',
      hostId: 'home',
      callId: 'call-seed-01',
      profileId: 'sim1',
      address: '+8613811112222',
      direction: CallDirection.incoming,
      startedAt: now.subtract(const Duration(minutes: 42)),
      durationSeconds: 252,
      outcome: CallOutcome.answered,
    ),
    CallRecord(
      id: 'rec-02',
      hostId: 'work',
      callId: 'call-seed-02',
      profileId: 'sim2',
      address: '+8613912345678',
      direction: CallDirection.outgoing,
      startedAt: now.subtract(const Duration(hours: 1, minutes: 14)),
      durationSeconds: 125,
      outcome: CallOutcome.answered,
    ),
    CallRecord(
      id: 'rec-03',
      hostId: 'travel',
      callId: 'call-seed-03',
      profileId: 'sim1',
      address: '+447700900222',
      direction: CallDirection.incoming,
      startedAt: now.subtract(const Duration(hours: 3, minutes: 6)),
      durationSeconds: 0,
      outcome: CallOutcome.missed,
    ),
    CallRecord(
      id: 'rec-04',
      hostId: 'home',
      callId: 'call-seed-04',
      profileId: 'sim2',
      address: '+8613912345678',
      direction: CallDirection.outgoing,
      startedAt: now.subtract(const Duration(days: 1, hours: 2)),
      durationSeconds: 64,
      outcome: CallOutcome.answered,
    ),
  ];

  final authorized = <AuthorizedDevice>[
    AuthorizedDevice(
      clientId: 'client-main-a83f',
      name: tr('主力机 · Xiaomi 15'),
      model: 'Xiaomi 15 · Android 15',
      fingerprint: 'SHA256:9f3a71c8d401b25e8aa6c21e',
      pairedAt: now.subtract(const Duration(days: 2, hours: 4)),
      lastSeen: now,
      permissions: allPermissions,
    ),
  ];

  final host = HostSnapshot(
    hostId: 'home',
    name: tr('家用机'),
    model: 'Pixel 8 Pro',
    osLabel: 'Android 15 · arm64-v8a',
    nodeId: 'n_home_7c1a9f02',
    nodeName: 'tailphone-home',
    nodeIp: '100.64.12.31',
    activation: ActivationPhase.requiresActivation,
    hosting: false,
    batteryLevel: 82,
    charging: true,
    sims: [_simHome1, _simHome2],
    authorizedDevices: authorized,
    pendingPairs: [],
    activationMessage: tr('重启手机或进程后，需要重新通过 USB 执行 ADB 激活。'),
  );

  final incomingCalls = <IncomingCall>[
    IncomingCall(
      hostId: 'home',
      callId: 'call-in-home-001',
      profileId: 'sim1',
      address: '+8613811112222',
      receivedAt: now.subtract(const Duration(seconds: 4)),
      eventSeq: 42,
    ),
  ];

  return SeedData(
    devices: devices,
    messages: messages,
    unread: unread,
    callHistory: callHistory,
    host: host,
    incomingCalls: incomingCalls,
  );
}
