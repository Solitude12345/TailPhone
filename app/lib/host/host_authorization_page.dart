import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class HostAuthorizationPage extends ConsumerWidget {
  const HostAuthorizationPage({super.key});

  Future<void> _generate(BuildContext context, WidgetRef ref) async {
    final result = await ref.read(appControllerProvider).generatePairingCode();
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '配对码已生成。' : '无法生成配对码。'), error: !result.ok);
  }

  Future<void> _simulateRequest(BuildContext context, WidgetRef ref) async {
    final result = await ref.read(appControllerProvider).simulatePairingRequest();
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '已收到配对请求。' : '没有新的配对请求。'), error: !result.ok);
  }

  Future<void> _confirmPairing(BuildContext context, WidgetRef ref, PairRequest request) async {
    final result = await ref.read(appControllerProvider).confirmPairing(request.id);
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '配对完成。' : '确认失败。'), error: !result.ok);
  }

  Future<void> _rejectPairing(BuildContext context, WidgetRef ref, PairRequest request) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: TpText('拒绝 ${request.clientName} 的配对请求？'),
        content: const TpText('拒绝后当前二维码会同时失效，需要重新生成并让主控重新扫码。'),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('返回')),
          FilledButton(onPressed: () => Navigator.of(dialogContext).pop(true), child: const TpText('拒绝请求')),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await ref.read(appControllerProvider).rejectPairing(request.id);
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '已拒绝。' : '操作失败。'), error: !result.ok);
  }

  Future<void> _revoke(BuildContext context, WidgetRef ref, AuthorizedDevice device) async {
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
          title: TpText('撤销 ${device.name} 的授权？'),
          content: const TpText(
            '该主控的连接会被立即断开，远程媒体会话与音频资源随之释放，旧公钥不能再重连。'
            '之后若需要恢复，必须重新扫码并由你再次确认。',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('保留授权')),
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
    final result = await ref.read(appControllerProvider).revokeAuthorizedDevice(device.clientId);
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '已撤销授权。' : '撤销失败。'), error: !result.ok);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    final c = context.tp;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 780),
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
                        TpText('授权与配对', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '${host.authorizedDevices.length} 台已授权 · 一次性凭据 · 按项授权 · 可随时撤销',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  if (host.pendingPairs.isNotEmpty)
                    TpBadge('${host.pendingPairs.length} 条待确认', tone: TpBadgeTone.accent, icon: Icons.pending_actions_rounded),
                ],
              ),
              const SizedBox(height: 18),
              if (!host.canHost) ...[
                _PausedBanner(host: host, onGoOverview: () => context.go('/host/overview')),
                const SizedBox(height: 16),
              ],
              if (host.pendingPairs.isNotEmpty) ...[
                SectionTitle(
                  title: '待确认请求',
                  subtitle: '确认前先核对设备名称、公钥指纹与权限范围；不会自动接受任何主控',
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                ),
                for (final request in host.pendingPairs)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _PairRequestCard(
                      request: request,
                      onConfirm: () => _confirmPairing(context, ref, request),
                      onReject: () => _rejectPairing(context, ref, request),
                    ),
                  ),
                const SizedBox(height: 14),
              ],
              SectionTitle(
                title: '限时配对码',
                subtitle: '有效期 2 分钟 · 仅可绑定一台主控 · 不含 Tailnet 私钥',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              _PairingPanel(
                controller: controller,
                onGenerate: () => _generate(context, ref),
                onSimulate: () => _simulateRequest(context, ref),
              ),
              const SizedBox(height: 24),
              SectionTitle(
                title: '已授权主控',
                subtitle: '只有列表中的设备能连接本机，权限变更立即生效',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              if (host.authorizedDevices.isEmpty)
                const TpCard(
                  padding: EdgeInsets.all(6),
                  child: TpEmptyState(
                    icon: Icons.devices_other_rounded,
                    title: '还没有授权的主控',
                    message: '在另一台手机选择“主控”，扫描这里的配对码，然后回到本机确认授权。',
                    compact: true,
                  ),
                )
              else
                for (final device in host.authorizedDevices)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _AuthorizedDeviceCard(
                      device: device,
                      onToggle: (scope, enabled) async {
                        final result =
                            await controller.setAuthorizedPermission(device.clientId, scope, enabled);
                        if (!result.ok && context.mounted) {
                          showTpSnack(context, result.message ?? '授权范围未能生效。', error: true);
                        }
                      },
                      onRevoke: () => _revoke(context, ref, device),
                    ),
                  ),
              const SizedBox(height: 6),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.security_rounded, size: 15, color: c.inkFaint),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TpText(
                        '主控不能把本机授权转授给第三台设备。撤销或暂停托管后，旧会话、候选与通知动作全部失效。',
                        style: context.texts.bodySmall?.copyWith(color: c.inkFaint, height: 1.6),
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

class _PausedBanner extends StatelessWidget {
  const _PausedBanner({required this.host, required this.onGoOverview});

  final HostSnapshot host;
  final VoidCallback onGoOverview;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final capable = host.canStartHosting;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: c.warningSoft,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: c.warning.withValues(alpha: 0.18)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(capable ? Icons.pause_circle_outline_rounded : Icons.usb_rounded, size: 22, color: c.warning),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpText(
                  capable ? '托管已暂停' : '尚未获得电话能力',
                  style: context.texts.titleSmall?.copyWith(color: c.warning, fontSize: 13.5),
                ),
                const SizedBox(height: 3),
                TpText(
                  capable
                      ? '现在不能生成新的配对码。已授权列表保留，开启托管后可以继续管理。'
                      : '请先在概览页完成公开 API 授权或特权激活，再开启托管并生成配对二维码。',
                  style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.55, fontSize: 12),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: onGoOverview,
            style: TextButton.styleFrom(foregroundColor: c.warning),
            child: const TpText('去处理'),
          ),
        ],
      ),
    );
  }
}

class _PairingPanel extends StatelessWidget {
  const _PairingPanel({
    required this.controller,
    required this.onGenerate,
    required this.onSimulate,
  });

  final TailPhoneController controller;
  final VoidCallback onGenerate;
  final VoidCallback onSimulate;

  @override
  Widget build(BuildContext context) {
    final host = controller.host;
    final session = host.pairingSession;
    if (session == null || !host.canHost) {
      return _GenerateCard(
        enabled: host.canHost,
        expired: session != null,
        onGenerate: onGenerate,
      );
    }
    return CountdownText(
      until: session.expiresAt,
      builder: (context, remaining) {
        if (remaining == Duration.zero) {
          return _GenerateCard(enabled: host.canHost, expired: true, onGenerate: onGenerate);
        }
        return _QrCard(
          session: session,
          remaining: remaining,
          isDemo: controller.isDemo,
          hasPending: host.pendingPairs.isNotEmpty,
          onGenerate: onGenerate,
          onSimulate: onSimulate,
        );
      },
    );
  }
}

class _GenerateCard extends StatelessWidget {
  const _GenerateCard({required this.enabled, required this.expired, required this.onGenerate});

  final bool enabled;
  final bool expired;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Container(
            width: 68,
            height: 68,
            decoration: BoxDecoration(
              color: expired ? c.warningSoft : c.accentSoft,
              borderRadius: BorderRadius.circular(22),
            ),
            child: Icon(
              expired ? Icons.qr_code_2_rounded : Icons.qr_code_scanner_rounded,
              size: 32,
              color: expired ? c.warning : c.accent,
            ),
          ),
          const SizedBox(height: 14),
          TpText(expired ? '配对码已过期' : '生成一枚限时配对码', style: context.texts.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 6),
          TpText(
            expired
                ? '旧二维码不能再用于配对。重新生成后，原凭据会立即失效。'
                : '在主控上扫码后，配对请求会先出现在这里。只有你确认设备与授权范围后才会生效。',
            textAlign: TextAlign.center,
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.6, fontSize: 12.5),
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('host-generate-qr-button'),
              onPressed: enabled ? onGenerate : null,
              style: FilledButton.styleFrom(backgroundColor: c.accent, foregroundColor: c.onAccent),
              icon: Icon(expired ? Icons.refresh_rounded : Icons.qr_code_2_rounded, size: 18),
              label: TpText(expired ? '重新生成配对二维码' : '生成配对二维码'),
            ),
          ),
          if (!enabled) ...[
            const SizedBox(height: 9),
            TpText('请先在概览页获得电话能力并开启托管。', style: context.texts.bodySmall?.copyWith(color: c.warning)),
          ],
        ],
      ),
    );
  }
}

class _QrCard extends StatelessWidget {
  const _QrCard({
    required this.session,
    required this.remaining,
    required this.isDemo,
    required this.hasPending,
    required this.onGenerate,
    required this.onSimulate,
  });

  final PairingSession session;
  final Duration remaining;
  final bool isDemo;
  final bool hasPending;
  final VoidCallback onGenerate;
  final VoidCallback onSimulate;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final minutes = remaining.inMinutes.toString().padLeft(2, '0');
    final seconds = (remaining.inSeconds % 60).toString().padLeft(2, '0');
    return TpCard(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      child: Column(
        children: [
          Row(
            children: [
              // 英文状态文案更长，允许收缩省略。
              Flexible(
                child: TpBadge('限时配对中', tone: TpBadgeTone.accent, icon: Icons.timer_outlined),
              ),
              const SizedBox(width: 8),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(9)),
                child: TpText(
                  '$minutes:$seconds 后失效',
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: remaining.inSeconds <= 20 ? c.danger : c.ink,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Semantics(
            image: true,
            label: tr('配对二维码，有效期剩余 $minutes 分 $seconds 秒'),
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(22),
                boxShadow: [BoxShadow(color: c.shadow, blurRadius: 20, offset: const Offset(0, 8))],
              ),
              child: QrImageView(
                data: session.payload,
                version: QrVersions.auto,
                size: 204,
                backgroundColor: Colors.white,
                gapless: true,
                eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Color(0xFF0B3C35)),
                dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Color(0xFF0D2622)),
              ),
            ),
          ),
          const SizedBox(height: 16),
          TpText('用主控扫描此二维码', style: context.texts.titleMedium, textAlign: TextAlign.center),
          const SizedBox(height: 5),
          TpText(
            '配对请求到达后不会自动生效。请核对设备名称、公钥指纹与权限，再点击“确认授权”。',
            textAlign: TextAlign.center,
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12.3),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(12)),
            child: Column(
              children: [
                Row(
                  children: [
                    TpText('hostId', style: context.texts.labelSmall?.copyWith(color: c.inkFaint)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TpText(
                        session.hostId,
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: Color(0xFF455A54)),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    TpText('访问地址', style: context.texts.labelSmall?.copyWith(color: c.inkFaint)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TpText(
                        session.address,
                        textAlign: TextAlign.right,
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11, color: Color(0xFF455A54)),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onGenerate,
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 48), padding: const EdgeInsets.symmetric(horizontal: 10)),
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const TpText('刷新二维码', style: TextStyle(fontSize: 13)),
                ),
              ),
              if (isDemo) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    key: const ValueKey('host-simulate-scan-button'),
                    onPressed: hasPending ? null : onSimulate,
                    style: FilledButton.styleFrom(
                      backgroundColor: c.accent,
                      foregroundColor: c.onAccent,
                      minimumSize: const Size(0, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    icon: const Icon(Icons.phone_android_rounded, size: 17),
                    label: TpText(hasPending ? '已有待确认请求' : '模拟主控扫码', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                  ),
                ),
              ],
            ],
          ),
          if (isDemo) ...[
            const SizedBox(height: 9),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.science_outlined, size: 13, color: c.inkFaint),
                const SizedBox(width: 5),
                Expanded(
                  child: TpText(
                    '预览模式：点击“模拟主控扫码”会在本机生成一条待确认请求，不会连接真实另一台手机。',
                    style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 11.2, height: 1.45),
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

class _PairRequestCard extends StatelessWidget {
  const _PairRequestCard({
    required this.request,
    required this.onConfirm,
    required this.onReject,
  });

  final PairRequest request;
  final VoidCallback onConfirm;
  final VoidCallback onReject;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: c.accent.withValues(alpha: 0.36), width: 1.2),
        boxShadow: [BoxShadow(color: c.accent.withValues(alpha: 0.08), blurRadius: 22, offset: const Offset(0, 8))],
      ),
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(14)),
                  child: Icon(Icons.laptop_mac_rounded, size: 21, color: c.accent),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TpText(request.clientName, style: context.texts.titleMedium?.copyWith(fontSize: 16)),
                      const SizedBox(height: 2),
                      TpText(request.model, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                    ],
                  ),
                ),
                if (request.nodeVerified)
                  const TpBadge('WhoIs 已验证', tone: TpBadgeTone.success, icon: Icons.verified_rounded, dense: true),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(11)),
              child: Row(
                children: [
                  Icon(Icons.fingerprint_rounded, size: 15, color: c.inkMuted),
                  const SizedBox(width: 7),
                  Expanded(
                    child: TpText(
                      request.fingerprint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10.5, color: Color(0xFF455A54)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            TpText('请求权限', style: context.texts.labelSmall?.copyWith(color: c.inkMuted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final permission in request.permissions)
                  TpBadge(permission.label, tone: TpBadgeTone.primary, icon: Icons.check_rounded, dense: true),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: onReject,
                    style: OutlinedButton.styleFrom(foregroundColor: c.danger, minimumSize: const Size(0, 48)),
                    child: const TpText('拒绝'),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  flex: 2,
                  child: FilledButton.icon(
                    key: const ValueKey('host-confirm-pair-button'),
                    onPressed: onConfirm,
                    style: FilledButton.styleFrom(
                      backgroundColor: c.accent,
                      foregroundColor: c.onAccent,
                      minimumSize: const Size(0, 48),
                    ),
                    icon: const Icon(Icons.verified_user_rounded, size: 18),
                    label: const TpText('确认授权'),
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

class _AuthorizedDeviceCard extends StatelessWidget {
  const _AuthorizedDeviceCard({
    required this.device,
    required this.onToggle,
    required this.onRevoke,
  });

  final AuthorizedDevice device;
  final void Function(PermissionScope scope, bool enabled) onToggle;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
                child: Icon(Icons.laptop_mac_rounded, size: 22, color: c.primary),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: TpText(
                            device.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: context.texts.titleMedium?.copyWith(fontSize: 15.5),
                          ),
                        ),
                        const SizedBox(width: 7),
                        TpBadge(
                          device.online ? '在线' : '离线',
                          tone: device.online ? TpBadgeTone.success : TpBadgeTone.neutral,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    TpText(device.model, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                  ],
                ),
              ),
              TextButton(
                onPressed: onRevoke,
                style: TextButton.styleFrom(
                  foregroundColor: c.danger,
                  minimumSize: const Size(44, 44),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const TpText('撤销', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
              ),
            ],
          ),
          const SizedBox(height: 11),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(11)),
            child: Row(
              children: [
                Icon(Icons.key_rounded, size: 14, color: c.inkMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: TpText(
                    device.fingerprint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10.2, color: Color(0xFF455A54)),
                  ),
                ),
                const SizedBox(width: 8),
                TpText(
                  '配对于 ${device.pairedAt.month}/${device.pairedAt.day}',
                  style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5),
                ),
              ],
            ),
          ),
          const SizedBox(height: 13),
          Row(
            children: [
              TpText('授权范围', style: context.texts.labelSmall?.copyWith(color: c.inkMuted, fontWeight: FontWeight.w700)),
              const SizedBox(width: 7),
              Expanded(child: TpText('点击切换，立即生效', style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5))),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              // dial 与 callControl 在协议层同为 call.control，只展示一个合并开关。
              for (final permission in PermissionScope.values.where((p) => p != PermissionScope.dial))
                _PermissionToggle(
                  permission: permission,
                  enabled: device.permissions.contains(permission),
                  onTap: () => onToggle(permission, !device.permissions.contains(permission)),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PermissionToggle extends StatelessWidget {
  const _PermissionToggle({required this.permission, required this.enabled, required this.onTap});

  final PermissionScope permission;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Semantics(
      button: true,
      toggled: enabled,
      label: tr('${permission.label}，${enabled ? '已允许' : '未允许'}'),
      child: Tooltip(
        message: tr(permission.hint),
        child: Material(
          color: enabled ? c.primarySoft : c.surfaceSunken,
          shape: StadiumBorder(
            side: BorderSide(color: enabled ? c.primary.withValues(alpha: 0.24) : c.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: 42),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    enabled ? Icons.check_circle_rounded : Icons.remove_circle_outline_rounded,
                    size: 15,
                    color: enabled ? c.primary : c.inkFaint,
                  ),
                  const SizedBox(width: 5),
                  TpText(
                    permission.label,
                    style: context.texts.labelMedium?.copyWith(
                      color: enabled ? c.primary : c.inkMuted,
                      fontSize: 12,
                      fontWeight: enabled ? FontWeight.w700 : FontWeight.w500,
                    ),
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
