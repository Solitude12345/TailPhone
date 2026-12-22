import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class HostShell extends ConsumerWidget {
  const HostShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  static const _destinations = [
    (label: '概览', icon: Icons.space_dashboard_outlined, activeIcon: Icons.space_dashboard_rounded),
    (label: '授权', icon: Icons.verified_user_outlined, activeIcon: Icons.verified_user_rounded),
    (label: '号码', icon: Icons.sim_card_outlined, activeIcon: Icons.sim_card_rounded),
    (label: '诊断', icon: Icons.monitor_heart_outlined, activeIcon: Icons.monitor_heart_rounded),
  ];

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final index = navigationShell.currentIndex;
    final topBar = _HostTopBar(compact: MediaQuery.sizeOf(context).width < 720);
    final content = Column(
      children: [
        topBar,
        Expanded(child: navigationShell),
      ],
    );
    return Scaffold(
      backgroundColor: context.tp.background,
      body: SafeArea(
        bottom: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 960;
            if (wide) {
              return Row(
                children: [
                  _HostSideRail(
                    currentIndex: index,
                    pendingPairs: controller.host.pendingPairs.length,
                    hosting: controller.host.canHost,
                    onSelect: (target) => navigationShell.goBranch(target, initialLocation: target == index),
                  ),
                  Expanded(child: content),
                ],
              );
            }
            return Column(
              children: [
                Expanded(child: content),
                _HostBottomDock(
                  currentIndex: index,
                  pendingPairs: controller.host.pendingPairs.length,
                  hosting: controller.host.canHost,
                  bottomPadding: MediaQuery.paddingOf(context).bottom,
                  onSelect: (target) => navigationShell.goBranch(target, initialLocation: target == index),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _HostTopBar extends ConsumerWidget {
  const _HostTopBar({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 8, 14, 6),
      child: Row(
        children: [
          BrandLockup(compact: compact, showBadge: false),
          const SizedBox(width: 10),
          // 英文角色名更长：徽标在剩余空间内收缩省略，避免窄屏溢出。
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TpBadge(
                '被控 · 托管本机',
                tone: TpBadgeTone.accent,
                icon: Icons.account_tree_rounded,
                dense: true,
              ),
            ),
          ),
          if (host.canHost)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: TpBadge('托管中', tone: TpBadgeTone.success, icon: Icons.sensors_rounded, dense: true),
            ),
          SoftIconButton(
            icon: Icons.settings_outlined,
            tooltip: '设置',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
    );
  }
}

class _HostBottomDock extends StatelessWidget {
  const _HostBottomDock({
    required this.currentIndex,
    required this.pendingPairs,
    required this.hosting,
    required this.bottomPadding,
    required this.onSelect,
  });

  final int currentIndex;
  final int pendingPairs;
  final bool hosting;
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
          boxShadow: [BoxShadow(color: c.shadow, blurRadius: 26, offset: const Offset(0, 10))],
        ),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Row(
            children: List.generate(HostShell._destinations.length, (index) {
              final item = HostShell._destinations[index];
              final selected = index == currentIndex;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: item.label,
                  child: Material(
                    color: selected ? c.accentSoft : Colors.transparent,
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
                                  color: selected ? c.accent : c.inkMuted,
                                ),
                                if (index == 1 && pendingPairs > 0)
                                  Positioned(
                                    right: -9,
                                    top: -6,
                                    child: Container(
                                      constraints: const BoxConstraints(minWidth: 17, minHeight: 17),
                                      padding: const EdgeInsets.symmetric(horizontal: 4),
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: c.accentBright,
                                        borderRadius: BorderRadius.circular(9),
                                        border: Border.all(color: c.surface, width: 1.4),
                                      ),
                                      child: TpText(
                                        '$pendingPairs',
                                        style: TextStyle(
                                          fontFamily: 'Manrope',
                                          fontSize: 9,
                                          fontWeight: FontWeight.w800,
                                          height: 1.1,
                                          color: c.onAccent,
                                        ),
                                      ),
                                    ),
                                  )
                                else if (index == 0 && hosting)
                                  Positioned(
                                    right: -6,
                                    top: -2,
                                    child: Container(
                                      width: 8,
                                      height: 8,
                                      decoration: BoxDecoration(
                                        color: c.success,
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
                                color: selected ? c.accent : c.inkMuted,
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

class _HostSideRail extends StatelessWidget {
  const _HostSideRail({
    required this.currentIndex,
    required this.pendingPairs,
    required this.hosting,
    required this.onSelect,
  });

  final int currentIndex;
  final int pendingPairs;
  final bool hosting;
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
                  TpText('被控台', style: context.texts.titleMedium),
                  const SizedBox(height: 3),
                  TpText('只共享你确认过的权限', style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            for (var i = 0; i < HostShell._destinations.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: _HostSideItem(
                  label: HostShell._destinations[i].label,
                  icon: i == currentIndex ? HostShell._destinations[i].activeIcon : HostShell._destinations[i].icon,
                  selected: i == currentIndex,
                  badge: i == 1 ? pendingPairs : 0,
                  dot: i == 0 && hosting,
                  onTap: () => onSelect(i),
                ),
              ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(18)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.phonelink_lock_outlined, size: 15, color: c.accent),
                      const SizedBox(width: 6),
                      TpText(
                        '本地优先',
                        style: context.texts.labelSmall?.copyWith(color: c.accent, fontWeight: FontWeight.w800, fontSize: 11.5),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  TpText(
                    '未授权设备不能读取短信、拨号或切卡。',
                    style: context.texts.bodySmall?.copyWith(color: c.accent, fontSize: 11, height: 1.5),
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

class _HostSideItem extends StatelessWidget {
  const _HostSideItem({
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
        color: selected ? c.accentSoft : Colors.transparent,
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
                  Icon(icon, size: 20, color: selected ? c.accent : c.inkMuted),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TpText(
                      label,
                      style: context.texts.labelLarge?.copyWith(
                        color: selected ? c.accent : c.inkMuted,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  if (badge > 0)
                    Container(
                      constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                      padding: const EdgeInsets.symmetric(horizontal: 5),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(color: c.accentBright, borderRadius: BorderRadius.circular(9)),
                      child: TpText(
                        '$badge',
                        style: TextStyle(
                          fontFamily: 'Manrope',
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: c.onAccent,
                        ),
                      ),
                    )
                  else if (dot)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(color: c.success, shape: BoxShape.circle),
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
