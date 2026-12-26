import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class ClientShell extends ConsumerWidget {
  const ClientShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const _destinations = [
    (label: '设备', icon: Icons.devices_outlined, activeIcon: Icons.devices_rounded),
    (label: '电话', icon: Icons.dialpad_outlined, activeIcon: Icons.dialpad_rounded),
    (label: '信息', icon: Icons.chat_bubble_outline_rounded, activeIcon: Icons.chat_bubble_rounded),
    (label: '记录', icon: Icons.history_rounded, activeIcon: Icons.history_rounded),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    if (controller.remoteFullscreen) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: navigationShell,
      );
    }
    final index = navigationShell.currentIndex;
    final active = controller.activeCall;
    final hasIncoming = controller.incomingCalls.isNotEmpty;
    final showIncomingRibbon = hasIncoming && index != 0;

    final topBar = _ClientTopBar(compact: MediaQuery.sizeOf(context).width < 720);
    final ribbon = showIncomingRibbon
        ? _IncomingRibbon(controller: controller)
        : const SizedBox.shrink();

    return Scaffold(
      backgroundColor: context.tp.background,
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 960;
            final content = Column(
              children: [
                topBar,
                ribbon,
                Expanded(child: navigationShell),
              ],
            );
            if (wide) {
              return Row(
                children: [
                  _SideRail(
                    currentIndex: index,
                    unread: controller.totalUnread,
                    hasIncoming: hasIncoming,
                    onSelect: (target) => navigationShell.goBranch(
                      target,
                      initialLocation: target == index,
                    ),
                  ),
                  Expanded(
                    child: Stack(
                      children: [
                        content,
                        if (active != null)
                          Positioned(
                            left: 24,
                            right: 24,
                            bottom: 18,
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 560),
                                child: const CallBanner(),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              );
            }
            return Stack(
              children: [
                Column(
                  children: [
                    Expanded(child: content),
                    _BottomDock(
                      currentIndex: index,
                      unread: controller.totalUnread,
                      hasIncoming: hasIncoming,
                      bottomPadding: MediaQuery.paddingOf(context).bottom,
                      onSelect: (target) => navigationShell.goBranch(
                        target,
                        initialLocation: target == index,
                      ),
                    ),
                  ],
                ),
                if (active != null)
                  Positioned(
                    left: 14,
                    right: 14,
                    bottom: 92 + MediaQuery.paddingOf(context).bottom,
                    child: const CallBanner(),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ClientTopBar extends ConsumerWidget {
  const _ClientTopBar({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final systemTailscale = controller.usesSystemTailnetClient && !controller.tailnetOnline;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 14, 6),
      child: Row(
        children: [
          BrandLockup(compact: compact, showBadge: false),
          const SizedBox(width: 10),
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TailnetStatusBar(
                tailnet: controller.tailnet,
                label: systemTailscale ? '系统 Tailscale' : null,
                onlineOverride: systemTailscale ? true : null,
                onTap: () => _showTailnetSheet(context, ref),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SoftIconButton(
            icon: Icons.settings_outlined,
            tooltip: '设置',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
    );
  }

  void _showTailnetSheet(BuildContext context, WidgetRef ref) {
    final controller = ref.read(appControllerProvider);
    final tailnet = controller.tailnet;
    final systemTailscale = controller.usesSystemTailnetClient && !controller.tailnetOnline;
    showActionSheet(
      context,
      title: systemTailscale ? '系统 Tailscale' : 'Tailnet 节点',
      subtitle: systemTailscale ? '主控通过系统 Tailscale 连接已配对备用机' : '一个节点连接所有已配对备用机',
      children: [
        TpCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              if (systemTailscale) ...[
                const TpInfoRow(label: '连接方式', value: '系统 Tailnet 直连'),
                const Divider(),
                TpInfoRow(
                  label: '当前状态',
                  value: controller.onlineDeviceCount > 0 ? '已连接被控手机' : '等待连接被控手机',
                  valueColor: context.tp.primary,
                ),
                const Divider(),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: TpText(
                    '主控不加入内置 tsnet 节点；系统 Tailscale 负责底层路由，应用使用端到端延迟。',
                    style: context.texts.bodySmall?.copyWith(color: context.tp.inkMuted, height: 1.55),
                  ),
                ),
              ] else ...[
                TpInfoRow(label: '节点名称', value: tailnet.nodeName, mono: true),
                const Divider(),
                TpInfoRow(label: 'Tailnet IPv4', value: tailnet.nodeIp ?? '尚未分配', mono: true),
                const Divider(),
                TpInfoRow(label: '当前状态', value: tailnet.phase.label, valueColor: context.tp.primary),
                if (tailnet.message != null) ...[
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TpText(
                      tailnet.message!,
                      style: context.texts.bodySmall?.copyWith(color: context.tp.inkMuted, height: 1.55),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        TpActionTile(
          icon: Icons.settings_ethernet_rounded,
          title: '网络与诊断设置',
          subtitle: '节点状态、角色切换与诊断',
          onTap: () {
            Navigator.of(context).pop();
            context.push('/settings');
          },
        ),
      ],
    );
  }
}

class _BottomDock extends StatelessWidget {
  const _BottomDock({
    required this.currentIndex,
    required this.unread,
    required this.hasIncoming,
    required this.bottomPadding,
    required this.onSelect,
  });

  final int currentIndex;
  final int unread;
  final bool hasIncoming;
  final double bottomPadding;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 4, 14, 10 + bottomPadding),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: c.border),
          boxShadow: [
            BoxShadow(color: c.shadow, blurRadius: 26, offset: const Offset(0, 10)),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Row(
            children: List.generate(ClientShell._destinations.length, (index) {
              final item = ClientShell._destinations[index];
              final selected = index == currentIndex;
              final badge = index == 2 ? unread : 0;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: item.label,
                  child: Material(
                    color: selected ? c.primarySoft : Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => onSelect(index),
                      child: SizedBox(
                        height: 54,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Icon(
                                  selected ? item.activeIcon : item.icon,
                                  size: 23,
                                  color: selected ? c.primary : c.inkMuted,
                                ),
                                if (badge > 0)
                                  Positioned(
                                    right: -12,
                                    top: -5,
                                    child: _CountDot(count: badge),
                                  )
                                else if (index == 0 && hasIncoming)
                                  Positioned(
                                    right: -5,
                                    top: -2,
                                    child: Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: c.accentBright,
                                        shape: BoxShape.circle,
                                        border: Border.all(color: c.surface, width: 1.5),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            TpText(
                              item.label,
                              style: context.texts.labelSmall?.copyWith(
                                fontSize: 11,
                                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                                color: selected ? c.primary : c.inkMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }),
          ),
        ),
      ),
    );
  }
}

class _SideRail extends StatelessWidget {
  const _SideRail({
    required this.currentIndex,
    required this.unread,
    required this.hasIncoming,
    required this.onSelect,
  });

  final int currentIndex;
  final int unread;
  final bool hasIncoming;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 0, 18),
      child: Container(
        width: 216,
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(26),
          border: Border.all(color: c.border),
        ),
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TpText('主控台', style: context.texts.titleMedium),
                  const SizedBox(height: 3),
                  TpText('所有号码，都在手边', style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < ClientShell._destinations.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: _SideNavItem(
                  label: ClientShell._destinations[i].label,
                  icon: i == currentIndex
                      ? ClientShell._destinations[i].activeIcon
                      : ClientShell._destinations[i].icon,
                  selected: i == currentIndex,
                  badge: i == 2 ? unread : 0,
                  dot: i == 0 && hasIncoming,
                  onTap: () => onSelect(i),
                ),
              ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.callStart,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.lock_outline_rounded, size: 14, color: Color(0xFF6FE8D3)),
                      SizedBox(width: 6),
                      TpText(
                        '端到端语音',
                        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TpText(
                    'DTLS-SRTP · 空闲时无媒体流',
                    style: TextStyle(fontSize: 10.5, height: 1.45, color: Colors.white.withValues(alpha: 0.62)),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SideNavItem extends StatelessWidget {
  const _SideNavItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.badge,
    required this.dot,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final int badge;
  final bool dot;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? c.primarySoft : Colors.transparent,
        borderRadius: BorderRadius.circular(15),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            height: 48,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: selected ? c.primary : c.inkMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TpText(
                      label,
                      style: context.texts.labelLarge?.copyWith(
                        color: selected ? c.primary : c.inkMuted,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  if (badge > 0)
                    _CountDot(count: badge)
                  else if (dot)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: c.accentBright, shape: BoxShape.circle),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CountDot extends StatelessWidget {
  const _CountDot({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Container(
      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.accentBright,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.surface, width: 1.5),
      ),
      child: TpText(
        count > 99 ? '99+' : '$count',
        style: TextStyle(
          fontFamily: 'Manrope',
          fontSize: 9.5,
          height: 1.1,
          fontWeight: FontWeight.w800,
          color: c.onAccent,
        ),
      ),
    );
  }
}

class _IncomingRibbon extends StatelessWidget {
  const _IncomingRibbon({required this.controller});

  final TailPhoneController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final first = controller.incomingCalls.first;
    final device = controller.deviceById(first.hostId);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
      child: Material(
        color: c.accentSoft,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => context.push('/client/incoming'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(color: c.accentBright.withValues(alpha: 0.22), shape: BoxShape.circle),
                  child: Icon(Icons.ring_volume_outlined, size: 18, color: c.accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TpText(
                    controller.incomingCalls.length > 1
                        ? '${controller.incomingCalls.length} 通来电等待接听'
                        : '${device?.alias ?? '备用机'} 来电 · ${contactNameFor(first.address)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.titleSmall?.copyWith(fontSize: 13, color: c.accent),
                  ),
                ),
                TpText('查看', style: context.texts.labelMedium?.copyWith(color: c.accent)),
                Icon(Icons.chevron_right_rounded, size: 18, color: c.accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 所有主控 Tab 共享的通话条；它始终绑定当前唯一的活动通话。
class CallBanner extends ConsumerStatefulWidget {
  const CallBanner({super.key});

  @override
  ConsumerState<CallBanner> createState() => _CallBannerState();
}

class _CallBannerState extends ConsumerState<CallBanner> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && ref.read(appControllerProvider).activeCall != null) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final call = controller.activeCall;
    if (call == null) return const SizedBox.shrink();
    final c = context.tp;
    final device = controller.deviceById(call.hostId);
    final active = call.isActive;
    return Semantics(
      container: true,
      label: tr('${active ? '正在通话' : '正在接通'}，${contactNameFor(call.address)}，${device?.alias ?? ''}'),
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [c.callStart, c.callEnd]),
          borderRadius: BorderRadius.circular(22),
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 22, offset: const Offset(0, 8))],
          border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(22),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => context.push('/client/call'),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 8, 9),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: const Color(0xFF64E8CF).withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      active ? Icons.graphic_eq_rounded : Icons.phone_in_talk_rounded,
                      color: const Color(0xFF64E8CF),
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TpText(
                          contactNameFor(call.address),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14.5,
                            height: 1.25,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        TpText(
                          active
                              ? '通话中 · ${controller.formatDuration(call.elapsed(DateTime.now()))} · ${device?.alias ?? ''}'
                              : '正在准备加密语音…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11.5,
                            height: 1.25,
                            color: Color(0xFFA7CFC6),
                          ),
                        ),
                      ],
                    ),
                  ),
                  _BannerControl(
                    icon: call.muted ? Icons.mic_off_rounded : Icons.mic_none_rounded,
                    tooltip: call.muted ? '取消静音' : '静音',
                    active: call.muted,
                    onTap: () => controller.setMuted(!call.muted),
                  ),
                  _BannerControl(
                    icon: call.audioRoute == AudioRoute.speaker
                        ? Icons.volume_up_rounded
                        : Icons.hearing_rounded,
                    tooltip: call.audioRoute == AudioRoute.speaker ? '切换听筒' : '切换免提',
                    active: call.audioRoute == AudioRoute.speaker,
                    onTap: controller.toggleSpeaker,
                  ),
                  _BannerControl(
                    icon: Icons.call_end_rounded,
                    tooltip: '挂断',
                    danger: true,
                    onTap: controller.hangupActive,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BannerControl extends StatelessWidget {
  const _BannerControl({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
    this.danger = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? const Color(0xFFE85D5D)
        : (active ? Colors.white.withValues(alpha: 0.2) : Colors.white.withValues(alpha: 0.07));
    return Semantics(
      button: true,
      label: tr(tooltip),
      child: Tooltip(
        message: tr(tooltip),
        child: Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Material(
            color: bg,
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(width: 38, height: 38, child: Icon(icon, color: Colors.white, size: 18)),
            ),
          ),
        ),
      ),
    );
  }
}
