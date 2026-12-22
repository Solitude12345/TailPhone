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

class CallLogPage extends ConsumerStatefulWidget {
  const CallLogPage({super.key});

  @override
  ConsumerState<CallLogPage> createState() => _CallLogPageState();
}

class _CallLogPageState extends ConsumerState<CallLogPage> {
  /// 进入页面只自动拉一次远端记录：用户可能只是想回看本地记录，
  /// 不该在每次重建（切换语言、来电通知等）时都重新请求被控端。
  bool _autoFetchTriggered = false;

  @override
  void initState() {
    super.initState();
    // 首帧之后再发请求：此时控制器与 SnackBar 的 Scaffold 都已就绪。
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoFetchRemote());
  }

  Future<void> _autoFetchRemote() async {
    if (_autoFetchTriggered || !mounted) return;
    final controller = ref.read(appControllerProvider);
    // 预览模式与被控角色下没有远端可拉：直接用本地会话记录。
    if (controller.isDemo || controller.role != DeviceRole.client) return;
    _autoFetchTriggered = true;
    final result = await controller.requestCallLog();
    if (!mounted || result.ok) return;
    showTpSnack(context, result.message ?? '无法读取系统通话记录。', error: true);
  }

  /// 下拉刷新：这是允许 restart 的显式路径之一（另两条是角色切换与重连同步）。
  Future<void> _refreshRemote() async {
    final controller = ref.read(appControllerProvider);
    if (controller.isDemo || controller.role != DeviceRole.client) return;
    _autoFetchTriggered = true;
    final result = await controller.requestCallLog(restart: true);
    if (!mounted || result.ok) return;
    showTpSnack(context, result.message ?? '无法读取系统通话记录。', error: true);
  }

  Future<void> _callBack(BuildContext context, WidgetRef ref, _CallLogRow row) async {
    final controller = ref.read(appControllerProvider);
    if (controller.activeCall != null) {
      showTpSnack(context, '正在通话中，请先结束当前通话。', error: true);
      return;
    }
    if (!controller.routeReadyForCall(row.hostId, row.profileId)) {
      showTpSnack(context, controller.routeBlockReason(row.hostId, row.profileId), error: true);
      return;
    }
    final result = await controller.dial(
      hostId: row.hostId,
      profileId: row.profileId,
      number: row.address,
    );
    if (!context.mounted) return;
    if (result.ok) {
      context.push('/client/call');
    } else {
      showTpSnack(context, result.message ?? '无法回拨。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    // 数据源：远端系统通话记录优先；权限不足或 op 不支持时静默回退本地会话记录。
    final remoteAvailable = controller.callLogRemoteAvailable;
    final rows = <_CallLogRow>[
      if (remoteAvailable)
        for (final entry in controller.remoteCallLog) _CallLogRow.fromEntry(entry)
      else
        for (final record in controller.callHistory) _CallLogRow.fromRecord(record),
    ]..sort((a, b) {
        final byTime = b.startedAt.compareTo(a.startedAt);
        if (byTime != 0) return byTime;
        return b.key.compareTo(a.key);
      });
    final missed = rows.where((row) => row.unanswered).length;
    // 按自然日分组，键与界面语言无关；标题再用 formatDayLabel 本地化。
    final groups = <DateTime, List<_CallLogRow>>{};
    for (final row in rows) {
      final at = row.startedAt;
      groups.putIfAbsent(DateTime(at.year, at.month, at.day), () => []).add(row);
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    return RefreshIndicator(
      onRefresh: _refreshRemote,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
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
                            '${rows.length} 通通话 · ${controller.onlineDeviceCount} 台在线设备独立记录',
                            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    if (missed > 0)
                      TpBadge('$missed 通未接/拒接', tone: TpBadgeTone.danger, icon: Icons.phone_missed_rounded),
                  ],
                ),
                const SizedBox(height: 10),
                // 数据来源必须写在页面上：远端系统记录与本地会话记录的可信范围不同，
                // 用户需要知道「这条记录是谁记的」，而不是被一个模糊的列表误导。
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      remoteAvailable ? Icons.cloud_done_outlined : Icons.smartphone_rounded,
                      size: 15,
                      color: c.inkFaint,
                    ),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TpText(
                        remoteAvailable ? '来自被控端系统通话记录' : '仅本机会话内记录',
                        style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (rows.isEmpty)
                  TpCard(
                    padding: const EdgeInsets.all(6),
                    child: TpEmptyState(
                      icon: Icons.history_rounded,
                      title: remoteAvailable ? '还没有系统通话记录' : '还没有通话记录',
                      message: remoteAvailable
                          ? '被控端的系统通话记录为空，或读取通话记录权限尚未授予。'
                          : '接听、拨出或拒接后，通话会按设备和原卡归位保存在这里。',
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
                            _CallLogTile(
                              row: entry.value[i],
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
      ),
    );
  }
}

/// 通话记录页的统一展示行。
///
/// 远端系统记录（[CallLogEntry]）与本地会话记录（[CallRecord]）语义不同
/// （前者只有 Android 的通话类型，后者带主控自己的呼叫结果），但列表、分组与
/// 回拨只需要一组共同字段，所以在页面内归一到这一层，避免两套渲染分支漂移。
class _CallLogRow {
  const _CallLogRow({
    required this.key,
    required this.hostId,
    required this.profileId,
    required this.address,
    required this.startedAt,
    required this.durationSec,
    required this.direction,
    required this.statusText,
    required this.unanswered,
    required this.failed,
  });

  final String key;
  final String hostId;
  final String profileId;
  final String address;
  final DateTime startedAt;
  final int durationSec;
  final CallDirection direction;

  /// 第二行右侧的结果文案：本地用呼叫结果，远端用系统记录的通话类型。
  final String statusText;
  final bool unanswered;
  final bool failed;

  factory _CallLogRow.fromRecord(CallRecord record) => _CallLogRow(
        key: '${record.hostId}:${record.id}',
        hostId: record.hostId,
        profileId: record.profileId,
        address: record.address,
        startedAt: record.startedAt,
        durationSec: record.durationSeconds,
        direction: record.direction,
        statusText: record.outcome.label,
        unanswered: record.outcome == CallOutcome.missed || record.outcome == CallOutcome.declined,
        failed: record.outcome == CallOutcome.failed,
      );

  factory _CallLogRow.fromEntry(CallLogEntry entry) => _CallLogRow(
        key: entry.key,
        hostId: entry.hostId,
        profileId: entry.profileId,
        address: entry.number,
        startedAt: entry.startedAt,
        durationSec: entry.durationSec,
        // missed / rejected / unknown 都是「来电」，只有 outgoing 是拨出。
        direction: entry.direction == CallLogDirection.outgoing
            ? CallDirection.outgoing
            : CallDirection.incoming,
        statusText: entry.direction.label,
        unanswered: entry.direction.isUnanswered,
        failed: false,
      );
}

class _CallLogTile extends StatelessWidget {
  const _CallLogTile({
    required this.row,
    required this.controller,
    required this.onCallBack,
  });

  final _CallLogRow row;
  final TailPhoneController controller;
  final VoidCallback onCallBack;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final device = controller.deviceById(row.hostId);
    final sim = device?.simById(row.profileId);
    final missed = row.unanswered;
    final failed = row.failed;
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
    } else if (row.direction == CallDirection.outgoing) {
      icon = Icons.call_made_rounded;
      fg = c.primary;
      bg = c.primarySoft;
    } else {
      icon = Icons.call_received_rounded;
      fg = c.success;
      bg = c.successSoft;
    }
    // 方向/结果文案必须先翻译再插值：整句插值后不会命中 kEnExact，只能靠片段表，
    // 而「已接来电」「呼出」「方向未知」这类新词条没有对应片段。
    final statusText = tr(row.statusText);
    final durationText = row.durationSec > 0
        ? controller.formatDuration(Duration(seconds: row.durationSec))
        : null;
    final name = contactNameFor(row.address);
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
                          // 电话层 date 列缺失时会给出 0（1970-01-01）。那种行没有可用时间，
                          // 显示占位符，而不是把一个明显错误的时间当成事实展示给用户。
                          row.startedAt.millisecondsSinceEpoch <= 0
                              ? '—'
                              : formatClock(row.startedAt),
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
                      // 尾号片段也要显式翻译：'尾号未知'（无空格）命中不了「尾号 」片段。
                      '${device?.alias ?? row.hostId} · ${sim?.label ?? row.profileId} · '
                      '${sim == null ? tr('尾号未知') : tr(sim.tailLabel)}  ·  ${formatPhoneNumber(row.address)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.8),
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      durationText == null ? statusText : '$statusText · $durationText',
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
                label: tr('回拨 ${contactNameFor(row.address)}'),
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
