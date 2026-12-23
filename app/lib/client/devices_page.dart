import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class DevicesPage extends ConsumerStatefulWidget {
  const DevicesPage({super.key});

  @override
  ConsumerState<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends ConsumerState<DevicesPage> {
  String? _busyCallKey;

  Future<void> _accept(IncomingCall call) async {
    if (_busyCallKey != null) return;
    final controller = ref.read(appControllerProvider);
    final callKey = '${call.hostId}:${call.callId}';
    bool replace = false;
    final current = controller.activeCall;
    if (current != null) {
      final currentDevice = controller.deviceById(current.hostId);
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final c = dialogContext.tp;
          return AlertDialog(
            icon: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: c.accentSoft, shape: BoxShape.circle),
              child: Icon(Icons.swap_horiz_rounded, color: c.accent),
            ),
            title: TpText('结束${currentDevice?.alias ?? '当前设备'}的通话并接听？'),
            content: TpText(
              '${contactNameFor(current.address)} 的通话将先结束，再核对 ${contactNameFor(call.address)} 仍在响铃并建立新的语音会话。\n\n'
              '主控同一时间只保留一路双向语音，其他来电会继续显示，直到被处理或自行挂断。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const TpText('保持当前通话'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const TpText('结束并接听'),
              ),
            ],
          );
        },
      );
      if (confirmed != true) return;
      replace = true;
    }
    if (!mounted) return;
    setState(() => _busyCallKey = callKey);
    final CallActionResult result = replace
        ? await controller.replaceActiveWithIncoming(call.hostId, call.callId)
        : await controller.acceptCall(call.hostId, call.callId);
    if (!mounted) return;
    setState(() => _busyCallKey = null);
    if (result.ok) {
      context.push('/client/call');
    } else {
      showTpSnack(context, result.message ?? '无法接听这通来电。', error: true);
    }
  }

  Future<void> _decline(IncomingCall call) async {
    if (_busyCallKey != null) return;
    setState(() => _busyCallKey = '${call.hostId}:${call.callId}');
    final result = await ref.read(appControllerProvider).declineCall(call.hostId, call.callId);
    if (!mounted) return;
    setState(() => _busyCallKey = null);
    if (!result.ok) {
      showTpSnack(context, result.message ?? '拒接失败。', error: true);
    } else {
      showTpSnack(context, '已拒接 ${contactNameFor(call.address)} 的来电。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final devices = controller.devices;
    final online = controller.onlineDeviceCount;
    final offline = devices.length - online;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _PageIntro(
                online: online,
                offline: offline,
                networkLabel: controller.usesSystemTailnetClient && !controller.tailnetOnline
                    ? '系统 Tailscale'
                    : '同一 Tailnet 节点',
                onAdd: () => context.push('/client/devices/scan'),
              ),
              const SizedBox(height: 18),
              _NetworkHero(controller: controller),
              if (controller.incomingCalls.isNotEmpty) ...[
                const SizedBox(height: 26),
                SectionTitle(
                  title: '正在来电',
                  subtitle: controller.activeCall == null
                      ? '选择一路接听；其余来电会继续保留，不会相互覆盖'
                      : '当前通话继续保留；其他来电只提示，不影响正在使用的声音',
                  actionLabel: '${controller.incomingCalls.length} 路待接',
                  onAction: () {},
                  padding: const EdgeInsets.fromLTRB(4, 0, 0, 12),
                ),
                for (final call in controller.incomingCalls)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _IncomingCallCard(
                      key: ValueKey('incoming-${call.hostId}-${call.callId}'),
                      call: call,
                      controller: controller,
                      busy: _busyCallKey == '${call.hostId}:${call.callId}',
                      disabled: _busyCallKey != null,
                      hasActiveCall: controller.activeCall != null,
                      onAccept: () => _accept(call),
                      onDecline: () => _decline(call),
                    ),
                  ),
              ],
              const SizedBox(height: 26),
              SectionTitle(
                title: '已配对设备',
                subtitle: devices.isEmpty
                    ? '扫描被控手机上的配对码，开始添加第一台'
                    : '每台设备独立认证、独立重连，互不阻塞',
                actionLabel: devices.isEmpty ? null : '添加设备',
                onAction: devices.isEmpty ? null : () => context.push('/client/devices/scan'),
                padding: const EdgeInsets.fromLTRB(4, 0, 0, 12),
              ),
              if (devices.isEmpty)
                TpCard(
                  padding: const EdgeInsets.all(8),
                  child: TpEmptyState(
                    icon: Icons.devices_other_rounded,
                    title: '还没有备用机',
                    message: '在备用机上选择“托管本机”，完成激活后生成配对二维码，再回到这里扫码。',
                    actionLabel: '扫码添加设备',
                    onAction: () => context.push('/client/devices/scan'),
                    compact: true,
                  ),
                )
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    final twoColumns = constraints.maxWidth >= 720;
                    if (!twoColumns) {
                      return Column(
                        children: [
                          for (final device in devices)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 12),
                              child: _DeviceCard(
                                device: device,
                                controller: controller,
                                onTap: () => context.push('/client/devices/${device.hostId}'),
                              ),
                            ),
                        ],
                      );
                    }
                    final width = (constraints.maxWidth - 14) / 2;
                    return Wrap(
                      spacing: 14,
                      runSpacing: 14,
                      children: [
                        for (final device in devices)
                          SizedBox(
                            width: width,
                            child: _DeviceCard(
                              device: device,
                              controller: controller,
                              onTap: () => context.push('/client/devices/${device.hostId}'),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.lock_outline_rounded, size: 15, color: c.inkFaint),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TpText(
                        '空闲时没有音频流。来电与短信按 (hostId, callId / smsId) 独立标识，'
                        '单台离线不会影响其他线路。',
                        style: context.texts.bodySmall?.copyWith(color: c.inkFaint, height: 1.55),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PageIntro extends StatelessWidget {
  const _PageIntro({
    required this.online,
    required this.offline,
    required this.networkLabel,
    required this.onAdd,
  });

  final int online;
  final int offline;
  final String networkLabel;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TpText('设备总览', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
              const SizedBox(height: 5),
              Row(
                children: [
                  OnlineDot(online: online > 0, size: 6),
                  const SizedBox(width: 2),
                  Flexible(
                    child: TpText(
                      '$online 台在线${offline > 0 ? ' · $offline 台离线' : ''} · $networkLabel',
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        OutlinedButton.icon(
          onPressed: onAdd,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 44),
            padding: const EdgeInsets.symmetric(horizontal: 13),
            backgroundColor: c.surface,
          ),
          icon: const Icon(Icons.add_rounded, size: 18),
          label: const TpText('添加'),
        ),
      ],
    );
  }
}

class _NetworkHero extends StatelessWidget {
  const _NetworkHero({required this.controller});

  final TailPhoneController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final systemTailscale = controller.usesSystemTailnetClient && !controller.tailnetOnline;
    final activeSims = controller.devices
        .where((d) => d.reachable)
        .expand((d) => d.activeSims)
        .length;
    final String title;
    final String subtitle;
    final IconData glyph;
    if (controller.activeCall != null) {
      final call = controller.activeCall!;
      title = controller.deviceById(call.hostId)?.alias ?? '备用机';
      subtitle = call.isActive
          ? '正在与 ${contactNameFor(call.address)} 通话'
          : '正在接通 ${contactNameFor(call.address)}';
      glyph = Icons.graphic_eq_rounded;
    } else if (controller.incomingCalls.isNotEmpty) {
      final first = controller.incomingCalls.first;
      title = contactNameFor(first.address);
      subtitle = '${controller.deviceById(first.hostId)?.alias ?? '备用机'} 正在来电';
      glyph = Icons.ring_volume_rounded;
    } else {
      title = '所有号码，\n都在手边。';
      subtitle = systemTailscale
          ? '系统 Tailscale 已启用，随时接听与回复。'
          : '1 个节点连接 ${controller.onlineDeviceCount} 台备用机，随时接听与回复。';
      glyph = Icons.hub_rounded;
    }
    return TpCard(
      padding: const EdgeInsets.all(20),
      radius: 28,
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF0E3D38), Color(0xFF092622), Color(0xFF071B18)],
      ),
      borderColor: Colors.white.withValues(alpha: 0.08),
      boxShadow: [
        BoxShadow(color: c.primary.withValues(alpha: 0.14), blurRadius: 32, offset: const Offset(0, 14)),
      ],
      child: Stack(
        children: [
          Positioned(
            right: -24,
            top: -38,
            bottom: -38,
            width: 168,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.30,
                child: Transform.scale(
                  scale: 1.12,
                  child: const NetworkMesh(height: 190),
                ),
              ),
            ),
          ),
          // 深色渐变遮罩压在装饰拓扑图上，保证标题与指标文字始终有足够对比度。
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      const Color(0xFF0E3D38).withValues(alpha: 0.94),
                      const Color(0xFF0E3D38).withValues(alpha: 0.72),
                      const Color(0xFF0E3D38).withValues(alpha: 0.0),
                    ],
                    stops: const [0.0, 0.58, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: const Color(0xFF64E8CF).withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(glyph, size: 16, color: const Color(0xFF64E8CF)),
                  ),
                  const SizedBox(width: 8),
                  TpText(
                    systemTailscale ? 'SYSTEM TAILSCALE' : 'PRIVATE MESH',
                    style: const TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                      color: Color(0xFF74DCC9),
                    ),
                  ),
                  const Spacer(),
                  TpBadge(
                    systemTailscale ? '系统 Tailscale' : '内置 Tailnet',
                    tone: TpBadgeTone.onDark,
                    icon: Icons.lock_outline_rounded,
                    dense: true,
                  ),
                ],
              ),
              const SizedBox(height: 22),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 270),
                child: TpText(
                  title,
                  style: const TextStyle(
                    fontFamily: 'Manrope',
                    fontFamilyFallback: ['NotoSansSC'],
                    fontSize: 28,
                    height: 1.22,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.7,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: TpText(
                  subtitle,
                  style: const TextStyle(fontSize: 13, height: 1.55, color: Color(0xFFA9D0C7)),
                ),
              ),
              const SizedBox(height: 22),
              Row(
                children: [
                  _HeroMetric(value: '${controller.onlineDeviceCount}', label: '在线设备'),
                  _MetricDivider(),
                  _HeroMetric(value: '$activeSims', label: '活动号码'),
                  _MetricDivider(),
                  _HeroMetric(
                    value: '${controller.incomingCalls.length}',
                    label: '待接来电',
                    accent: controller.incomingCalls.isNotEmpty,
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroMetric extends StatelessWidget {
  const _HeroMetric({required this.value, required this.label, this.accent = false});

  final String value;
  final String label;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TpText(
            value,
            style: TextStyle(
              fontFamily: 'Manrope',
              fontSize: 24,
              height: 1.1,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: accent ? const Color(0xFFFFC57E) : Colors.white,
            ),
          ),
          const SizedBox(height: 4),
          TpText(
            label,
            style: const TextStyle(fontSize: 11.5, height: 1.25, color: Color(0xFF9BC3BA)),
          ),
        ],
      ),
    );
  }
}

class _MetricDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 32,
      margin: const EdgeInsets.only(right: 14),
      color: Colors.white.withValues(alpha: 0.1),
    );
  }
}

class _IncomingCallCard extends StatefulWidget {
  const _IncomingCallCard({
    super.key,
    required this.call,
    required this.controller,
    required this.busy,
    required this.disabled,
    required this.hasActiveCall,
    required this.onAccept,
    required this.onDecline,
  });

  final IncomingCall call;
  final TailPhoneController controller;
  final bool busy;
  final bool disabled;
  final bool hasActiveCall;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  State<_IncomingCallCard> createState() => _IncomingCallCardState();
}

class _IncomingCallCardState extends State<_IncomingCallCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final call = widget.call;
    final device = widget.controller.deviceById(call.hostId);
    final sim = device?.simById(call.profileId);
    final waiting = DateTime.now().difference(call.receivedAt);
    final waitText = waiting.inSeconds < 0 ? '00:00' : widget.controller.formatDuration(waiting);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: c.primary.withValues(alpha: 0.32), width: 1.2),
        boxShadow: [
          BoxShadow(color: c.primary.withValues(alpha: 0.09), blurRadius: 26, offset: const Offset(0, 10)),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Row(
              children: [
                DeviceAvatar(hostId: call.hostId, size: 38, online: true),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TpText(
                        '${device?.alias ?? '备用机'} · ${sim?.label ?? '线路'} · ${sim?.tailLabel ?? '尾号未知'}',
                        style: context.texts.titleSmall?.copyWith(fontSize: 13),
                      ),
                      const SizedBox(height: 2),
                      TpText(
                        widget.hasActiveCall ? '另一路通话进行中，可切换接听' : 'Tailnet 来电 · 等待接听 $waitText',
                        style: context.texts.bodySmall?.copyWith(
                          color: widget.hasActiveCall ? c.accent : c.primary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const TpBadge('来电中', tone: TpBadgeTone.accent, icon: Icons.ring_volume_rounded, dense: true),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Stack(
                  alignment: Alignment.center,
                  children: [
                    Container(
                      width: 62,
                      height: 62,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: c.primary.withValues(alpha: 0.2), width: 1.2),
                      ),
                    ),
                    ContactAvatar(address: call.address, size: 48),
                  ],
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TpText(
                        contactNameFor(call.address),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.headlineMedium?.copyWith(fontSize: 22),
                      ),
                      const SizedBox(height: 3),
                      TpText(
                        formatPhoneNumber(call.address),
                        style: context.texts.bodyMedium?.copyWith(
                          color: c.inkMuted,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          fontSize: 13.5,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  flex: 2,
                  child: OutlinedButton.icon(
                    key: ValueKey('decline-${call.hostId}-${call.callId}'),
                    onPressed: widget.disabled ? null : widget.onDecline,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: c.danger,
                      side: BorderSide(color: c.danger.withValues(alpha: 0.24)),
                      backgroundColor: c.dangerSoft.withValues(alpha: 0.55),
                      minimumSize: const Size(0, 50),
                    ),
                    icon: const Icon(Icons.call_end_rounded, size: 18),
                    label: const TpText('拒接', maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 3,
                  child: FilledButton.icon(
                    key: ValueKey('accept-${call.hostId}-${call.callId}'),
                    onPressed: widget.disabled ? null : widget.onAccept,
                    style: FilledButton.styleFrom(minimumSize: const Size(0, 50)),
                    icon: widget.busy
                        ? SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2, color: c.onPrimary),
                          )
                        : const Icon(Icons.phone_in_talk_rounded, size: 18),
                    label: TpText(widget.hasActiveCall ? '结束当前并接听' : '接听来电'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceCard extends StatelessWidget {
  const _DeviceCard({required this.device, required this.controller, required this.onTap});

  final TailPhoneDevice device;
  final TailPhoneController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final online = device.reachable;
    final pathDirect = device.quality == ConnectionQuality.direct || device.isLanDirect;
    final qualityIcon = pathDirect
        ? Icons.bolt_rounded
        : (device.quality == ConnectionQuality.relayed
            ? Icons.swap_horiz_rounded
            : (device.usesSystemTailscale ? Icons.hub_rounded : Icons.help_outline_rounded));
    final qualityTone = pathDirect
        ? TpBadgeTone.success
        : (device.quality == ConnectionQuality.relayed
            ? TpBadgeTone.info
            : (device.usesSystemTailscale ? TpBadgeTone.primary : TpBadgeTone.neutral));
    final specParts = [device.model.trim(), device.osVersion.trim()].where((part) => part.isNotEmpty).toList();
    final specText = specParts.isEmpty ? tr('正在同步设备信息') : specParts.join(' · ');
    return TpCard(
      key: ValueKey('device-card-${device.hostId}'),
      onTap: onTap,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DeviceAvatar(hostId: device.hostId, size: 48, online: online),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: TpText(
                            device.alias,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.titleMedium?.copyWith(
                              fontSize: 17,
                              color: online ? c.ink : c.inkMuted,
                            ),
                          ),
                        ),
                        if (!online) ...[
                          const SizedBox(width: 6),
                          TpBadge(device.enabled ? '离线' : '已停用', tone: TpBadgeTone.neutral, dense: true),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      specText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (device.batteryLevel >= 0) ...[
                        BatteryGlyph(level: device.batteryLevel, charging: device.charging, color: online ? c.ink : c.inkFaint),
                        const SizedBox(width: 5),
                        TpText(
                          '${device.batteryLevel}%',
                          style: context.texts.labelMedium?.copyWith(
                            fontSize: 12,
                            color: online ? c.ink : c.inkMuted,
                          ),
                        ),
                      ] else
                        TpText(
                          '—',
                          style: context.texts.labelMedium?.copyWith(
                            fontSize: 12,
                            color: c.inkMuted,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  TpText(
                    online ? (device.networkLabel.trim().isEmpty ? '—' : device.networkLabel) : relativeTime(device.lastSeen),
                    style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              TpBadge(
                online ? device.pathLabel : '上次同步 ${relativeTime(device.lastSeen)}',
                tone: online ? qualityTone : TpBadgeTone.neutral,
                icon: online ? qualityIcon : Icons.schedule_rounded,
                dense: true,
              ),
              const SizedBox(width: 7),
              if (online && device.latencyMs > 0)
                TpText(
                  '${device.latencyMs} ms',
                  style: context.texts.bodySmall?.copyWith(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 10.5,
                    color: c.inkMuted,
                  ),
                ),
              const Spacer(),
              TpText(
                '${device.sims.length} 张卡',
                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            decoration: BoxDecoration(
              color: online ? c.surfaceRaised : c.surfaceSunken.withValues(alpha: 0.6),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: c.border.withValues(alpha: 0.8)),
            ),
            padding: const EdgeInsets.all(10),
            child: Column(
              children: [
                for (var i = 0; i < device.sims.length; i++) ...[
                  if (i > 0) Divider(height: 15, color: c.border.withValues(alpha: 0.7)),
                  _SimSummary(device: device, sim: device.sims[i], online: online),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SimSummary extends StatelessWidget {
  const _SimSummary({required this.device, required this.sim, required this.online});

  final TailPhoneDevice device;
  final SimProfile sim;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final usable = online && device.permissions.contains(PermissionScope.dial) && sim.enabled && sim.active;
    return Row(
      children: [
        SignalBars(level: sim.signalLevel, color: usable ? c.ink : c.inkFaint),
        const SizedBox(width: 8),
        Expanded(
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: sim.label,
                  style: TextStyle(fontWeight: FontWeight.w700, color: usable ? c.ink : c.inkMuted),
                ),
                TextSpan(
                  text: tr('  ${sim.carrier} · ${sim.tailLabel}'),
                  style: TextStyle(color: usable ? c.inkMuted : c.inkFaint),
                ),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.texts.bodySmall?.copyWith(fontSize: 12.2),
          ),
        ),
        const SizedBox(width: 6),
        if (online && sim.enabled && sim.active)
          TpBadge(
            '${sim.networkType} · 活动',
            tone: TpBadgeTone.primary,
            dense: true,
          )
        else
          TpBadge(
            !sim.enabled ? '已停用' : (sim.active ? '不可用' : '待机'),
            tone: TpBadgeTone.neutral,
            dense: true,
          ),
      ],
    );
  }
}

String formatPhoneNumber(String address) {
  final digits = address.startsWith('+') ? address.substring(1) : address;
  if (address.startsWith('+86') && digits.length == 13) {
    return '+86 ${digits.substring(2, 5)} ${digits.substring(5, 9)} ${digits.substring(9)}';
  }
  if (address.startsWith('+44') && digits.length == 12) {
    return '+44 ${digits.substring(2, 6)} ${digits.substring(6)}';
  }
  if (address.startsWith('+1') && digits.length == 11) {
    return '+1 (${digits.substring(1, 4)}) ${digits.substring(4, 7)}-${digits.substring(7)}';
  }
  return address;
}
