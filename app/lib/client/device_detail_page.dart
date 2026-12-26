import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class DeviceDetailPage extends ConsumerWidget {
  const DeviceDetailPage({super.key, required this.hostId});

  final String hostId;

  Future<void> _rename(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    final text = TextEditingController(text: device.alias);
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: TpText('重命名 ${device.alias}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const TpText('只改变主控上的显示别名，不会修改备用机本身。'),
            const SizedBox(height: 14),
            TextField(
              controller: text,
              autofocus: true,
              maxLength: 20,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(labelText: tr('设备名称'), hintText: tr('例如：家用机')),
              onSubmitted: (_) => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('取消')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const TpText('保存')),
        ],
      ),
    );
    if (result == true && context.mounted) {
      final renamed = await ref.read(appControllerProvider).renameDevice(device.hostId, text.text);
      if (context.mounted) {
        showTpSnack(context, renamed.message ?? (renamed.ok ? '已保存。' : '保存失败。'), error: !renamed.ok);
      }
    }
    text.dispose();
  }

  Future<void> _reconnect(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    final result = await ref.read(appControllerProvider).reconnectDevice(device.hostId);
    if (context.mounted) showTpSnack(context, result.message ?? '重连完成。', error: !result.ok);
  }

  /// 路径小提示框：展示传输方式、双方 IP 与实测端到端往返延迟。
  Future<void> _showPathDetails(BuildContext context, TailPhoneDevice device) async {
    final online = device.reachable;
    final transport = device.connectionTransport;
    final localIp = device.localAddress.trim().isEmpty ? '未知' : device.localAddress.trim();
    final remoteIp = device.remoteAddress.trim().isNotEmpty
        ? device.remoteAddress.trim()
        : (device.tailnetIp.trim().isEmpty ? '未知' : device.tailnetIp.trim());
    final latencyText = !online
        ? '—'
        : (device.latencyMs > 0 ? '${device.latencyMs} ms' : '测量中…');
    final pathNote = switch (transport) {
      'system-tailnet' => '系统 Tailscale 负责底层路由，直连或 DERP 中继由系统选择，应用只能测量端到端延迟。',
      'lan' => '局域网明文 TCP 直连，不经过 Tailnet。',
      _ => device.quality == ConnectionQuality.relayed
          ? '流量经 DERP 中继；当前仅显示端到端往返延迟。'
          : (device.quality == ConnectionQuality.direct
              ? '直连路径；当前仅显示端到端往返延迟。'
              : '尚未取得该连接的直连/DERP 类型与分段延迟。'),
    };
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.tp;
        final pathDirect = device.quality == ConnectionQuality.direct || device.isLanDirect;
        final tone = pathDirect
            ? TpBadgeTone.success
            : (device.quality == ConnectionQuality.relayed
                ? TpBadgeTone.info
                : (device.usesSystemTailscale ? TpBadgeTone.primary : TpBadgeTone.neutral));
        return AlertDialog(
          title: const TpText('连接路径'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpBadge(device.pathLabel, tone: tone, dense: true),
                const SizedBox(height: 14),
                TpInfoRow(label: '本机 IP', value: localIp, mono: true),
                const Divider(),
                TpInfoRow(label: '对端 IP', value: remoteIp, mono: true),
                const Divider(),
                TpInfoRow(label: '往返延迟', value: latencyText, mono: true),
                const SizedBox(height: 10),
                TpText(
                  pathNote,
                  style: dialogContext.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const TpText('关闭'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _toggleEnabled(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    if (!device.enabled) {
      final result = await ref.read(appControllerProvider).setDeviceEnabled(device.hostId, true);
      if (context.mounted) showTpSnack(context, result.ok ? '已启用 ${device.alias}。' : '启用失败。', error: !result.ok);
      return;
    }
    final controller = ref.read(appControllerProvider);
    final hasCall = controller.activeCall?.hostId == device.hostId ||
        controller.incomingCalls.any((call) => call.hostId == device.hostId);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: TpText('单独停用 ${device.alias}？'),
        content: TpText(
          hasCall
              ? '这台设备上有正在进行的通话或待接来电。停用会结束它的媒体会话并取消对应通知，其他设备不受影响。'
              : '将停止这台设备的连接并拒绝新的远程操作。主控节点与其他备用机的连接不会重建；之后可以随时重新启用。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('取消')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: FilledButton.styleFrom(backgroundColor: dialogContext.tp.danger),
            child: const TpText('停用设备'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await controller.setDeviceEnabled(device.hostId, false);
    if (context.mounted) showTpSnack(context, result.ok ? '已单独停用 ${device.alias}。' : '停用失败。', error: !result.ok);
  }

  Future<void> _revoke(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.tp;
        return AlertDialog(
          icon: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(color: c.dangerSoft, shape: BoxShape.circle),
            child: Icon(Icons.link_off_rounded, color: c.danger),
          ),
          title: TpText('撤销 ${device.alias} 的授权？'),
          content: const TpText(
            '此操作不可撤销。该设备的连接与来电会立即终止，主控上的短信、通话记录与草稿缓存也会清除。'
            '之后若要再次使用，必须在备用机上重新生成配对码并确认授权。',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('保留设备')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: c.danger, foregroundColor: c.surface),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const TpText('撤销授权'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !context.mounted) return;
    final result = await ref.read(appControllerProvider).revokeDevice(device.hostId);
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? '已撤销。', error: !result.ok);
    if (result.ok && context.canPop()) context.pop();
  }

  /// 远程控制入口的禁用原因；返回 null 表示可以进入。
  ///
  /// 这里**不**用本机缓存的权限集合拦截：远程控制是「被控端授予主控」的权限，
  /// 权威来源在被控端（Go paired-client store），主控本地可能是配对时的旧快照。
  /// 允许进入后由 `remote_ticket` 的真实响应给出准确原因，避免被控端已授权
  /// 但主控本地仍显示未授权而无法使用。
  static String? _remoteBlockReason(TailPhoneController controller, TailPhoneDevice device) {
    if (!device.authorized) return '此设备的授权已撤销，请重新配对。';
    if (!device.enabled) return '${device.alias} 已被单独停用，请先启用。';
    if (!device.online) return '${device.alias} 当前离线，无法建立远程屏幕通道。';
    final hasCall = controller.activeCall != null ||
        controller.incomingCalls.any((call) => call.hostId == device.hostId);
    if (hasCall) return '这台设备上有正在进行的通话，通话结束后才能远程控制。';
    return null;
  }

  /// 可进入但可能尚未授权的提示；仅用于文案，不阻止进入。
  static String? _remoteHint(TailPhoneController controller, TailPhoneDevice device) {
    if (device.can(PermissionScope.remoteControl)) return null;
    return '若被控端尚未在「已授权主控」里开启远程控制权限，进入后会提示未授权。';
  }

  Future<void> _openRemote(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    final controller = ref.read(appControllerProvider);
    final reason = _remoteBlockReason(controller, device);
    if (reason != null) {
      showTpSnack(context, reason, error: true);
      return;
    }
    context.go('/client/devices/${device.hostId}/remote');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final device = controller.deviceById(hostId);
    final c = context.tp;
    if (device == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              TpPageHeader(title: '设备详情', onBack: () => context.canPop() ? context.pop() : context.go('/client/devices')),
              Expanded(
                child: TpEmptyState(
                  icon: Icons.device_unknown_outlined,
                  title: '找不到这台设备',
                  message: '它可能已被移除或授权已撤销。',
                  actionLabel: '返回设备列表',
                  onAction: () => context.go('/client/devices'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final online = device.reachable;
    final remoteBlockReason = _remoteBlockReason(controller, device);
    final remoteHint = remoteBlockReason ?? _remoteHint(controller, device);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TpPageHeader(
              title: device.alias,
              eyebrow: '设备详情',
              onBack: () => context.canPop() ? context.pop() : context.go('/client/devices'),
              actions: [
                SoftIconButton(
                  icon: Icons.edit_outlined,
                  tooltip: '重命名',
                  onPressed: () => _rename(context, ref, device),
                ),
              ],
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 680),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpCard(
                          padding: const EdgeInsets.all(18),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  DeviceAvatar(hostId: device.hostId, size: 56, online: online),
                                  const SizedBox(width: 13),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText(device.alias, style: context.texts.headlineMedium?.copyWith(fontSize: 22)),
                                        const SizedBox(height: 3),
                                        TpText('${device.model} · ${device.osVersion}', style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                                        const SizedBox(height: 7),
                                        Wrap(
                                          spacing: 6,
                                          runSpacing: 5,
                                          children: [
                                            TpBadge(
                                              online ? '在线' : (device.enabled ? '离线' : '已停用'),
                                              tone: online ? TpBadgeTone.success : TpBadgeTone.neutral,
                                              dense: true,
                                            ),
                                            TpBadge(
                                              device.pathLabel,
                                              tone: device.quality == ConnectionQuality.direct ||
                                                      device.isLanDirect ||
                                                      device.usesSystemTailscale
                                                  ? TpBadgeTone.primary
                                                  : TpBadgeTone.info,
                                              dense: true,
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (!online && device.enabled) ...[
                                const SizedBox(height: 14),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    onPressed: () => _reconnect(context, ref, device),
                                    icon: const Icon(Icons.refresh_rounded, size: 18),
                                    label: const TpText('重新连接'),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),
                              Container(
                                decoration: BoxDecoration(
                                  color: c.surfaceRaised,
                                  borderRadius: BorderRadius.circular(18),
                                ),
                                padding: const EdgeInsets.symmetric(vertical: 12),
                                child: Row(
                                  children: [
                                    _Stat(
                                      icon: device.charging ? Icons.battery_charging_full_rounded : Icons.battery_5_bar_rounded,
                                      value: device.batteryLevel >= 0 ? '${device.batteryLevel}%' : '—',
                                      label: device.charging ? '充电中' : '电量',
                                    ),
                                    _Stat(
                                      icon: Icons.wifi_rounded,
                                      value: online && device.latencyMs > 0 ? '${device.latencyMs} ms' : '—',
                                      label: online ? '往返延迟' : '当前不可达',
                                    ),
                                    _Stat(
                                      icon: Icons.sync_rounded,
                                      valueWidget: _SyncAgeText(time: device.lastSeen),
                                      label: online ? '同步状态' : '上次同步',
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: 'SIM 与号码',
                          subtitle: '读到的号码与活动订阅均绑定稳定 ICCID，不按卡槽猜测',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                        ),
                        for (final sim in device.sims)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _SimDetailCard(sim: sim, online: online),
                          ),
                        const SizedBox(height: 14),
                        SectionTitle(
                          title: '连接与路径',
                          subtitle: '路径未知不会被标记为已验证直连',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                        ),
                        TpCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          child: Column(
                            children: [
                              TpInfoRow(label: '线路标识 hostId', value: device.hostId, mono: true),
                              const Divider(),
                              TpInfoRow(label: 'Tailnet IPv4', value: device.tailnetIp, mono: true),
                              const Divider(),
                              TpInfoRow(label: '节点身份', value: device.nodeId, mono: true),
                              const Divider(),
                              TpInfoRow(
                                label: '外层连接',
                                value: online
                                    ? (device.networkLabel.trim().isEmpty
                                        ? device.pathLabel
                                        : '${device.pathLabel} · ${device.networkLabel}')
                                    : '未知 · 设备离线',
                                valueColor: online &&
                                        (device.quality == ConnectionQuality.direct || device.isLanDirect)
                                    ? c.success
                                    : c.ink,
                              ),
                              const Divider(),
                              TpInfoRow(
                                label: '连接路径',
                                value: online ? device.pathLabel : '未知 · 设备离线',
                                icon: Icons.alt_route_rounded,
                                valueColor: online && (device.quality == ConnectionQuality.direct || device.isLanDirect)
                                    ? c.success
                                    : c.ink,
                                onTap: online ? () => _showPathDetails(context, device) : null,
                                trailing: Icon(Icons.info_outline_rounded, size: 17, color: c.inkMuted),
                              ),
                              const Divider(),
                              // 存储是可选信息：总量未知时明确显示「— · 未知」，
                              // 绝不把 0 当成真实容量（那是在编造读数）。
                              TpInfoRow(
                                label: '存储',
                                value: device.hasStorage
                                    ? tr('已用 {0} / 共 {1}', [
                                        formatBytes(device.storageUsedBytes),
                                        formatBytes(device.storageTotalBytes),
                                      ])
                                    : '— · ${tr('未知')}',
                                mono: true,
                              ),
                              const Divider(),
                              TpInfoRow(label: '同步游标', value: device.lastSyncCursor ?? '尚无', mono: true),
                              const Divider(),
                              TpInfoRow(label: '事件序号', value: '${device.eventSeq}', mono: true),
                              const Divider(),
                              TpInfoRow(label: '应用版本', value: 'TailPhone ${device.appVersion}'),
                              const Divider(),
                              TpInfoRow(label: '配对时间', value: '${device.pairedAt.year}-${device.pairedAt.month.toString().padLeft(2, '0')}-${device.pairedAt.day.toString().padLeft(2, '0')}'),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '远程授权范围',
                          subtitle: '同一 Tailnet 内的设备默认没有任何业务权限',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 7,
                                runSpacing: 7,
                                children: [
                                  for (final permission in PermissionScope.values)
                                    TpBadge(
                                      permission.label,
                                      tone: device.permissions.contains(permission) ? TpBadgeTone.primary : TpBadgeTone.neutral,
                                      icon: device.permissions.contains(permission) ? Icons.check_rounded : Icons.remove_rounded,
                                      dense: true,
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              TpText(
                                '权限由被控端确认，主控不能转授给第三台设备。撤销或停用后，原会话与媒体资源立即失效。',
                                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '远程控制',
                          subtitle: '查看被控手机实时屏幕，并模拟点击、返回与输入',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TpText(
                                remoteHint ?? '已获得远程控制权限，可以打开实时屏幕。',
                                style: context.texts.bodySmall?.copyWith(
                                  color: remoteBlockReason == null
                                      ? (remoteHint == null ? c.success : c.inkMuted)
                                      : c.inkMuted,
                                  height: 1.55,
                                ),
                              ),
                              const SizedBox(height: 12),
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: remoteBlockReason == null
                                      ? () => _openRemote(context, ref, device)
                                      : null,
                                  icon: const Icon(Icons.screen_share_outlined, size: 18),
                                  label: const TpText('远程控制'),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(title: '设备管理', padding: const EdgeInsets.fromLTRB(4, 0, 4, 10)),
                        TpCard(
                          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
                          child: Column(
                            children: [
                              TpActionTile(
                                icon: Icons.drive_file_rename_outline_rounded,
                                title: '重命名设备',
                                subtitle: '当前显示为“${device.alias}”',
                                onTap: () => _rename(context, ref, device),
                              ),
                              Padding(
                                padding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
                                child: SwitchCard(
                                  icon: device.enabled ? Icons.toggle_on_outlined : Icons.toggle_off_outlined,
                                  title: device.enabled ? '启用这台设备' : '已单独停用',
                                  subtitle: device.enabled ? '关闭只影响这一条线路，不注销主控节点' : '重新启用后需要重新同步快照',
                                  value: device.enabled,
                                  onChanged: (_) => _toggleEnabled(context, ref, device),
                                ),
                              ),
                              const Divider(height: 18, indent: 16, endIndent: 16),
                              TpActionTile(
                                icon: Icons.link_off_rounded,
                                title: '撤销配对与授权',
                                subtitle: '清除主控上的缓存，需重新扫码配对',
                                danger: true,
                                onTap: () => _revoke(context, ref, device),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.icon, this.value, this.valueWidget, required this.label})
      : assert(value != null || valueWidget != null);

  final IconData icon;
  final String? value;
  final Widget? valueWidget;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Expanded(
      child: Column(
        children: [
          Icon(icon, size: 18, color: c.primary),
          const SizedBox(height: 5),
          valueWidget ??
              TpText(value!, textAlign: TextAlign.center, style: context.texts.labelLarge?.copyWith(fontSize: 13.5)),
          const SizedBox(height: 2),
          TpText(label, textAlign: TextAlign.center, style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5)),
        ],
      ),
    );
  }
}

/// 每秒刷新一次「x秒前 / x分钟前」，让「最后同步时间」保持实时递增。
class _SyncAgeText extends StatefulWidget {
  const _SyncAgeText({required this.time});

  final DateTime time;

  @override
  State<_SyncAgeText> createState() => _SyncAgeTextState();
}

class _SyncAgeTextState extends State<_SyncAgeText> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TpText(
      syncRelativeTime(widget.time),
      textAlign: TextAlign.center,
      style: context.texts.labelLarge?.copyWith(fontSize: 13.5),
    );
  }
}

class _SimDetailCard extends StatelessWidget {
  const _SimDetailCard({required this.sim, required this.online});

  final SimProfile sim;
  final bool online;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final active = sim.enabled && sim.active && online;
    return TpCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: active ? c.primarySoft : c.surfaceSunken,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(Icons.sim_card_outlined, size: 20, color: active ? c.primary : c.inkMuted),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        TpText('${sim.label} · ${sim.carrier}', style: context.texts.titleSmall),
                        const SizedBox(width: 7),
                        TpBadge(
                          !sim.enabled ? '已停用' : (sim.active ? (online ? '活动号码' : '上次活动') : '待机'),
                          tone: active ? TpBadgeTone.primary : TpBadgeTone.neutral,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      sim.number,
                      style: context.texts.bodySmall?.copyWith(
                        color: c.inkMuted,
                        fontSize: 13,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SignalBars(level: sim.signalLevel),
                  const SizedBox(height: 4),
                  TpText(
                    '${sim.signalDbm} dBm',
                    style: context.texts.bodySmall?.copyWith(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10,
                      color: c.inkMuted,
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(12)),
            child: Row(
              children: [
                Expanded(
                  child: TpText(
                    'ICCID  ${sim.maskedIccid}',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10.5,
                      color: c.inkMuted,
                    ),
                  ),
                ),
                TpBadge(sim.networkType, tone: TpBadgeTone.neutral, dense: true),
                const SizedBox(width: 5),
                TpBadge(
                  sim.voiceRegistered ? '语音已注册' : '未注册',
                  tone: sim.voiceRegistered ? TpBadgeTone.success : TpBadgeTone.warning,
                  dense: true,
                ),
              ],
            ),
          ),
          if (sim.enabled && !sim.active) ...[
            const SizedBox(height: 9),
            Row(
              children: [
                Icon(Icons.info_outline_rounded, size: 14, color: c.inkFaint),
                const SizedBox(width: 5),
                Expanded(
                  child: TpText(
                    '当前不是活动号码，主控不会用这张卡发信或拨号。请在被控端确认后再切换。',
                    style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 11.8),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
