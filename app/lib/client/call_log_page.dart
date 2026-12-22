import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'devices_page.dart';

class CallLogPage extends ConsumerWidget {
  const CallLogPage({super.key});

  Future<void> _callBack(BuildContext context, WidgetRef ref, CallRecord record) async {
    final controller = ref.read(appControllerProvider);
    if (controller.activeCall != null) {
      showTpSnack(context, '正在通话中，请先结束当前通话。', error: true);
      return;
    }
    if (!controller.routeReadyForCall(record.hostId, record.profileId)) {
      showTpSnack(context, controller.routeBlockReason(record.hostId, record.profileId), error: true);
      return;
    }
    final result = await controller.dial(
      hostId: record.hostId,
      profileId: record.profileId,
      number: record.address,
    );
    if (!context.mounted) return;
    if (result.ok) {
      context.push('/client/call');
    } else {
      showTpSnack(context, result.message ?? '无法回拨。', error: true);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final records = List<CallRecord>.of(controller.callHistory)
      ..sort((a, b) {
        final byTime = b.startedAt.compareTo(a.startedAt);
        if (byTime != 0) return byTime;
        return b.id.compareTo(a.id);
      });
    final missed = records.where((r) => r.outcome == CallOutcome.missed || r.outcome == CallOutcome.declined).length;
    // 按自然日分组，键与界面语言无关；标题再用 formatDayLabel 本地化。
    final groups = <DateTime, List<CallRecord>>{};
    for (final record in records) {
      final at = record.startedAt;
      groups.putIfAbsent(DateTime(at.year, at.month, at.day), () => []).add(record);
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText('通话记录', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '${records.length} 通通话 · ${controller.onlineDeviceCount} 台在线设备独立记录',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  if (missed > 0)
                    TpBadge('$missed 通未接/拒接', tone: TpBadgeTone.danger, icon: Icons.phone_missed_rounded),
                ],
              ),
              const SizedBox(height: 18),
              if (records.isEmpty)
                TpCard(
                  padding: const EdgeInsets.all(6),
                  child: TpEmptyState(
                    icon: Icons.history_rounded,
                    title: '还没有通话记录',
                    message: '接听、拨出或拒接后，通话会按设备和原卡归位保存在这里。',
                    actionLabel: '去拨号',
                    onAction: () => context.go('/client/dialer'),
                    compact: true,
                  ),
                )
              else ...[
                for (final entry in groups.entries) ...[
                  SectionTitle(
                    title: formatDayLabel(entry.key),
                    subtitle: entry.key == today ? '${entry.value.length} 通 · 按时间倒序' : '${entry.value.length} 通',
                    padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                  ),
                  TpCard(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Column(
                      children: [
                        for (var i = 0; i < entry.value.length; i++) ...[
                          if (i > 0)
                            const Divider(height: 1, indent: 68, endIndent: 14),
                          _CallRecordTile(
                            record: entry.value[i],
                            controller: controller,
                            onCallBack: () => _callBack(context, ref, entry.value[i]),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
              ],
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.history_toggle_off_rounded, size: 15, color: c.inkFaint),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TpText(
                        '回拨默认沿用记录中的设备与 SIM；若原卡已停用或设备离线，会阻止拨出并提示重新选择。',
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

class _CallRecordTile extends StatelessWidget {
  const _CallRecordTile({
    required this.record,
    required this.controller,
    required this.onCallBack,
  });

  final CallRecord record;
  final TailPhoneController controller;
  final VoidCallback onCallBack;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final device = controller.deviceById(record.hostId);
    final sim = device?.simById(record.profileId);
    final missed = record.outcome == CallOutcome.missed || record.outcome == CallOutcome.declined;
    final failed = record.outcome == CallOutcome.failed;
    late final IconData icon;
    late final Color fg;
    late final Color bg;
    if (missed) {
      icon = Icons.call_missed_rounded;
      fg = c.danger;
      bg = c.dangerSoft;
    } else if (failed) {
      icon = Icons.phone_disabled_rounded;
      fg = c.warning;
      bg = c.warningSoft;
    } else if (record.direction == CallDirection.outgoing) {
      icon = Icons.call_made_rounded;
      fg = c.primary;
      bg = c.primarySoft;
    } else {
      icon = Icons.call_received_rounded;
      fg = c.success;
      bg = c.successSoft;
    }
    final durationText = record.durationSeconds > 0
        ? controller.formatDuration(Duration(seconds: record.durationSeconds))
        : record.outcome.label;
    final name = contactNameFor(record.address);
    final nameColor = missed ? c.danger : (failed ? c.warning : c.ink);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onCallBack,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, size: 19, color: fg),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TpText(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.titleSmall?.copyWith(
                              fontSize: 14.5,
                              color: nameColor,
                              fontWeight: missed ? FontWeight.w800 : FontWeight.w700,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TpText(
                          formatClock(record.startedAt),
                          style: context.texts.bodySmall?.copyWith(
                            color: c.inkMuted,
                            fontSize: 11.5,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      '${device?.alias ?? record.hostId} · ${sim?.label ?? record.profileId} · ${sim?.tailLabel ?? '尾号未知'}  ·  '
                      '${name == record.address ? formatPhoneNumber(record.address) : formatPhoneNumber(record.address)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.8),
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      '${record.outcome.label} · $durationText',
                      style: context.texts.bodySmall?.copyWith(
                        color: missed ? c.danger : c.inkFaint,
                        fontSize: 11.5,
                        fontWeight: missed ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Semantics(
                button: true,
                label: tr('回拨 ${contactNameFor(record.address)}'),
                child: Tooltip(
                  message: tr('通过原线路回拨'),
                  child: Material(
                    color: c.primarySoft,
                    shape: const CircleBorder(),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onCallBack,
                      child: SizedBox(
                        width: 42,
                        height: 42,
                        child: Icon(Icons.call_rounded, size: 18, color: c.primary),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
