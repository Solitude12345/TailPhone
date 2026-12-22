import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

/// 模式感知的电话能力面板。
///
/// 公开 API 模式同样可以开启托管，只是拿不到通话语音与切卡；因此这里不把
/// 「先完成 ADB 激活」当作硬前提，而是如实列出当前可用能力与三条提升通道。
class HostCapabilityPanel extends ConsumerStatefulWidget {
  const HostCapabilityPanel({
    super.key,
    required this.onRefresh,
    required this.onCopyCommand,
  });

  final Future<void> Function() onRefresh;
  final Future<void> Function(String command) onCopyCommand;

  @override
  ConsumerState<HostCapabilityPanel> createState() => _HostCapabilityPanelState();
}

class _HostCapabilityPanelState extends ConsumerState<HostCapabilityPanel> {
  bool _busy = false;
  bool _showAdbCommand = false;
  String? _adbCommand;

  Future<void> _run(Future<CommandResult> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    final result = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    showTpSnack(
      context,
      result.message ?? (result.ok ? '操作已完成。' : '操作未完成。'),
      error: !result.ok,
    );
  }

  Future<void> _grantPermissions() =>
      _run(ref.read(appControllerProvider).requestTelephonyPermissions);

  Future<void> _probeRoot() =>
      _run(ref.read(appControllerProvider).probeRoot);

  Future<void> _activateRoot() =>
      _run(() => ref.read(appControllerProvider).activatePrivileged('root'));

  Future<void> _activateAdb() async {
    final controller = ref.read(appControllerProvider);
    setState(() => _showAdbCommand = true);
    await _run(() => controller.activatePrivileged('adb'));
    if (!mounted) return;
    setState(() => _adbCommand = controller.activationCommand);
  }

  Future<void> _grantShizuku() =>
      _run(ref.read(appControllerProvider).requestShizukuPermission);

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    final c = context.tp;
    final snapshot = controller.telephonyCapabilitySnapshot;
    final privileged = host.activation == ActivationPhase.active;
    final activating = host.activation == ActivationPhase.activating;
    final failed = host.activation == ActivationPhase.failed;
    final ops = TelephonyOp.values
        .where(snapshot.capabilities.contains)
        .toList(growable: false);
    final modeLabel = privileged
        ? '特权已激活'
        : (activating
            ? '检查中'
            : (failed
                ? '激活失败'
                : (host.activation == ActivationPhase.publicApi ? '公开 API 模式' : '需要激活')));
    final command = _adbCommand ?? controller.activationCommand;

    return TpCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(13)),
                child: Icon(Icons.tune_rounded, size: 20, color: c.accent),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText('电话能力分级', style: context.texts.titleMedium),
                    const SizedBox(height: 2),
                    TpText(
                      '托管只依赖可用的电话能力，不再强制要求 ADB 激活',
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted),
                    ),
                  ],
                ),
              ),
              TpBadge(
                modeLabel,
                tone: privileged
                    ? TpBadgeTone.success
                    : (failed ? TpBadgeTone.danger : TpBadgeTone.warning),
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 16),
          TpText('当前可用能力', style: context.texts.labelSmall?.copyWith(color: c.inkMuted)),
          const SizedBox(height: 8),
          if (ops.isEmpty)
            TpText(
              '尚未读取到可用电话能力。',
              style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5),
            )
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final op in ops)
                  TpBadge(op.label, tone: TpBadgeTone.primary, icon: Icons.check_rounded, dense: true),
              ],
            ),
          if (!privileged) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(14)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 16, color: c.warning),
                      const SizedBox(width: 7),
                      TpText(
                        '通话语音与切卡不可用',
                        style: context.texts.titleSmall?.copyWith(color: c.warning, fontSize: 13),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  TpText(
                    '公开 API 模式支持短信收发、拨号、接听/挂断与通话记录；通话语音和切卡必须使用 root 或 ADB 特权激活。',
                    style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.55, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
          if (!privileged && !snapshot.publicApiReady) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                key: const ValueKey('host-request-permissions-button'),
                onPressed: _busy ? null : _grantPermissions,
                style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
                icon: const Icon(Icons.verified_user_outlined, size: 18),
                label: const TpText('授予短信/电话权限'),
              ),
            ),
          ],
          const SizedBox(height: 20),
          TpText('提升能力', style: context.texts.titleSmall?.copyWith(fontSize: 14)),
          const SizedBox(height: 4),
          TpText(
            '通道状态来自原生探测；状态未知时先探测，再决定是否激活。',
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5, fontSize: 12),
          ),
          const SizedBox(height: 12),
          for (final channel in snapshot.channels) ...[
            _ChannelCard(
              channel: channel,
              busy: _busy,
              actionLabel: _actionLabelFor(channel),
              onAction: _actionFor(channel),
              note: channel.id == 'shizuku' && channel.available == false
                  ? 'Shizuku 未安装，无法授权。'
                  : null,
            ),
            const SizedBox(height: 10),
          ],
          if (_showAdbCommand) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
              decoration: BoxDecoration(color: c.callStart, borderRadius: BorderRadius.circular(14)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(Icons.terminal_rounded, size: 16, color: Color(0xFF64E8CF)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      command,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontFamilyFallback: ['NotoSansSC'],
                        fontSize: 10.5,
                        height: 1.65,
                        color: Color(0xFFD5F3EC),
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => widget.onCopyCommand(command),
                    tooltip: tr('复制激活命令'),
                    icon: const Icon(Icons.copy_rounded, size: 16, color: Color(0xFF9AD8CB)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('host-activate-button'),
              onPressed: activating || _busy ? null : () => widget.onRefresh(),
              style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
              icon: activating
                  ? SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2, color: c.onPrimary),
                    )
                  : Icon(controller.isDemo ? Icons.science_outlined : Icons.refresh_rounded, size: 17),
              label: TpText(
                controller.isDemo ? '模拟完成 ADB 激活' : '重新检查激活状态',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 14, color: c.inkFaint),
              const SizedBox(width: 6),
              Expanded(
                child: TpText(
                  controller.isDemo
                      ? '预览模式不连接真实特权桥。“模拟完成”只用于体验后续授权与托管流程。'
                      : (host.activationMessage ?? '请按上方通道完成激活，然后点击“重新检查激活状态”。'),
                  style: context.texts.bodySmall?.copyWith(color: c.inkFaint, height: 1.5, fontSize: 11.8),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String? _actionLabelFor(TelephonyChannel channel) {
    if (channel.active) return null;
    switch (channel.id) {
      case 'root':
        if (channel.available == null) return '检测 root';
        if (channel.available == false) return '重新检测 root';
        return '用 root 激活';
      case 'adb':
        return '显示 ADB 命令';
      case 'shizuku':
        return '授权 Shizuku';
      default:
        return null;
    }
  }

  Future<void> Function()? _actionFor(TelephonyChannel channel) {
    if (channel.active) return null;
    switch (channel.id) {
      case 'root':
        return channel.available == true ? _activateRoot : _probeRoot;
      case 'adb':
        return _activateAdb;
      case 'shizuku':
        if (channel.available == false) return null;
        return _grantShizuku;
      default:
        return null;
    }
  }
}

class _ChannelCard extends StatelessWidget {
  const _ChannelCard({
    required this.channel,
    required this.busy,
    required this.actionLabel,
    required this.onAction,
    this.note,
  });

  final TelephonyChannel channel;
  final bool busy;
  final String? actionLabel;
  final Future<void> Function()? onAction;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final String statusLabel;
    final TpBadgeTone statusTone;
    if (channel.active) {
      statusLabel = '已在使用';
      statusTone = TpBadgeTone.success;
    } else if (channel.available == false) {
      statusLabel = '不可用';
      statusTone = TpBadgeTone.neutral;
    } else if (channel.available == null) {
      statusLabel = '未探测';
      statusTone = TpBadgeTone.neutral;
    } else {
      statusLabel = '可用';
      statusTone = TpBadgeTone.primary;
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: channel.active ? c.success.withValues(alpha: 0.32) : c.border.withValues(alpha: 0.8),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 7,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TpText(channel.label, style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
              TpBadge(statusLabel, tone: statusTone, dense: true),
            ],
          ),
          const SizedBox(height: 5),
          TpText(
            channel.detail,
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5, fontSize: 12),
          ),
          if (note != null) ...[
            const SizedBox(height: 5),
            TpText(
              note!,
              style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.5, fontSize: 12),
            ),
          ],
          if (actionLabel != null) ...[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                key: ValueKey('host-channel-${channel.id}-button'),
                onPressed: busy || onAction == null ? null : () => onAction!(),
                style: OutlinedButton.styleFrom(minimumSize: const Size(0, 44)),
                icon: const Icon(Icons.arrow_circle_up_outlined, size: 17),
                label: TpText(actionLabel!),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
