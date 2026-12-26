import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'host_capability_panel.dart';

class HostOverviewPage extends ConsumerWidget {
  const HostOverviewPage({super.key});

  Future<void> _refreshActivation(BuildContext context, WidgetRef ref, {required bool demoComplete}) async {
    final result = await ref.read(appControllerProvider).refreshActivation(demoComplete: demoComplete);
    if (!context.mounted) return;
    showTpSnack(
      context,
      result.message ?? (result.ok ? '特权桥已激活。' : '尚未检测到已激活的特权桥。'),
      error: !result.ok,
    );
  }

  Future<void> _toggleHosting(BuildContext context, WidgetRef ref, bool enable) async {
    final controller = ref.read(appControllerProvider);
    final host = controller.host;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.tp;
        return AlertDialog(
          icon: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: enable ? c.primarySoft : c.accentSoft,
              shape: BoxShape.circle,
            ),
            child: Icon(enable ? Icons.shield_outlined : Icons.pause_rounded, color: enable ? c.primary : c.accent),
          ),
          title: TpText(enable ? '开始托管这台手机？' : '暂停远程托管？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TpText(
                enable
                    ? '开启后，已授权的主控可以通过 Tailnet 使用以下能力：'
                    : '新命令会被立即拒绝，当前配对二维码失效，远程媒体会话会关闭。已授权设备列表与 Tailnet 节点登录会保留。',
              ),
              if (enable) ...[
                const SizedBox(height: 12),
                if (host.authorizedDevices.isEmpty)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(12)),
                    child: TpText('尚无已授权主控。开启托管后需要先生成二维码并完成配对。', style: dialogContext.texts.bodySmall),
                  )
                else
                  for (final device in host.authorizedDevices)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(12)),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TpText(device.name, style: dialogContext.texts.titleSmall),
                            const SizedBox(height: 3),
                            TpText(
                              device.permissions.map((p) => p.label).join(' · '),
                              style: dialogContext.texts.bodySmall?.copyWith(fontSize: 11.5, height: 1.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                TpText(
                  '开启托管不会自动授权新设备。每次配对仍需你在本机核对名称、公钥与权限范围。',
                  style: dialogContext.texts.bodySmall?.copyWith(height: 1.55),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('取消')),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: TpText(enable ? '确认并开始托管' : '暂停托管'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !context.mounted) return;
    final result = await controller.setHosting(enable);
    if (!context.mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '已更新托管状态。' : '操作未完成。'), error: !result.ok);
  }

  Future<void> _copyCommand(BuildContext context, String command) async {
    await Clipboard.setData(ClipboardData(text: command));
    if (context.mounted) showTpSnack(context, 'ADB 激活命令已复制，请在连接本机的电脑终端运行。');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    final c = context.tp;
    final privileged = host.activation == ActivationPhase.active;
    final capable = host.canStartHosting;
    final hosting = host.canHost;
    final statusLabel = hosting
        ? '托管中'
        : (capable ? (privileged ? '已激活' : '公开 API 模式') : '未托管');
    final statusTone = hosting
        ? TpBadgeTone.success
        : (capable ? TpBadgeTone.primary : TpBadgeTone.neutral);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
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
                        TpText('托管概览', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          hosting
                              ? '本机正在共享 ${host.primarySim?.label ?? '活动号码'} · ${host.primarySim?.tailLabel ?? '尾号未知'}'
                              : (privileged
                                  ? '特权桥已就绪，等待你确认开启托管'
                                  : (capable
                                      ? '公开 API 模式已就绪，通话语音与切卡不可用'
                                      : '未完成 ADB 激活前，远程托管保持关闭')),
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TpBadge(statusLabel, tone: statusTone, icon: hosting ? Icons.sensors_rounded : Icons.shield_outlined),
                ],
              ),
              const SizedBox(height: 18),
              _HostHero(
                controller: controller,
                onToggleHosting: () => _toggleHosting(context, ref, !hosting),
              ),
              const SizedBox(height: 16),
              HostCapabilityPanel(
                onCopyCommand: (command) => _copyCommand(context, command),
                onRefresh: () => _refreshActivation(context, ref, demoComplete: controller.isDemo),
              ),
              const SizedBox(height: 16),
              _TailnetCard(controller: controller),
              const SizedBox(height: 16),
              _QuickStats(controller: controller),
              const SizedBox(height: 16),
              _StorageCard(host: host),
              const SizedBox(height: 16),
              _SubscriptionsCard(controller: controller),
              if (!capable || !hosting) ...[
                const SizedBox(height: 16),
                _NextStepNotice(controller: controller, onGoAuth: () => context.go('/host/authorization')),
              ],
              const SizedBox(height: 24),
              SectionTitle(
                title: '最近事件',
                subtitle: '仅在本机记录角色、授权与号码切换等必要生命周期事件',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              _AuditCard(entries: controller.audit.take(4).toList()),
              const SizedBox(height: 16),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded, size: 15, color: c.inkFaint),
                    const SizedBox(width: 7),
                    Expanded(
                      child: TpText(
                        '开启托管后会记住托管意图：应用进程重启或手机重启后，公开 API 模式或 root 自动激活会自动恢复托管；'
                        '只有手动暂停托管或 ADB 激活失效时才需要重新操作。不会自动接听、重拨或恢复旧命令。',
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

class _HostHero extends StatelessWidget {
  const _HostHero({required this.controller, required this.onToggleHosting});

  final TailPhoneController controller;
  final VoidCallback onToggleHosting;

  @override
  Widget build(BuildContext context) {
    final host = controller.host;
    final privileged = host.activation == ActivationPhase.active;
    final capable = host.canStartHosting;
    final hosting = host.canHost;
    final activating = host.activation == ActivationPhase.activating;
    final List<Color> colors;
    final Color accent;
    final String eyebrow;
    final String title;
    final String description;
    final IconData glyph;
    if (hosting) {
      colors = const [Color(0xFF0F4B3F), Color(0xFF0A3029), Color(0xFF06231F)];
      accent = const Color(0xFF7BF1DB);
      eyebrow = 'HOST · LIVE';
      title = '本机正在被托管';
      description = '仅 ${host.authorizedDevices.length} 台已授权主控可连接。暂停后会立即拒绝新命令，并关闭远程会话与媒体。';
      glyph = Icons.sensors_rounded;
    } else if (privileged) {
      colors = const [Color(0xFF123B36), Color(0xFF0A2724), Color(0xFF071D1A)];
      accent = const Color(0xFF70E7D1);
      eyebrow = 'HOST · READY';
      title = '已就绪，等待开启托管';
      description = 'Tailnet 节点在线，特权桥已激活。远程托管当前关闭，不会接受任何主控连接。';
      glyph = Icons.shield_outlined;
    } else if (capable) {
      colors = const [Color(0xFF123B36), Color(0xFF0A2724), Color(0xFF071D1A)];
      accent = const Color(0xFF70E7D1);
      eyebrow = 'HOST · PUBLIC API';
      title = '公开 API 模式已就绪';
      description = '短信、拨号与接听可用，通话语音与切卡不可用。远程托管当前关闭，不会接受任何主控连接。';
      glyph = Icons.shield_outlined;
    } else {
      colors = const [Color(0xFF4A2F12), Color(0xFF2E1F0E), Color(0xFF1D1409)];
      accent = const Color(0xFFFFC57E);
      eyebrow = 'HOST · SETUP';
      title = activating ? '正在检查特权桥…' : '先完成 ADB 激活';
      description = '开启托管需要先获得电话能力：公开 API 模式无需电脑，root 或 ADB 激活可获得全部能力。';
      glyph = Icons.usb_rounded;
    }
    return TpCard(
      padding: const EdgeInsets.all(20),
      radius: 28,
      gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: colors),
      borderColor: Colors.white.withValues(alpha: 0.08),
      boxShadow: [
        BoxShadow(color: (hosting ? const Color(0xFF18B79D) : const Color(0xFFE39A3B)).withValues(alpha: 0.13), blurRadius: 32, offset: const Offset(0, 14)),
      ],
      child: Stack(
        children: [
          Positioned(
            right: -40,
            top: -30,
            bottom: -30,
            width: 168,
            child: IgnorePointer(
              child: Opacity(opacity: 0.22, child: const NetworkMesh(height: 210)),
            ),
          ),
          // 深色渐变遮罩压在装饰拓扑图上，保证状态标题、说明与指标文字清晰可读。
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      colors.first.withValues(alpha: 0.95),
                      colors.first.withValues(alpha: 0.74),
                      colors.first.withValues(alpha: 0.0),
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
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Icon(glyph, size: 17, color: accent),
                  ),
                  const SizedBox(width: 8),
                  TpText(
                    eyebrow,
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.2,
                      color: accent.withValues(alpha: 0.9),
                    ),
                  ),
                  const Spacer(),
                  TpBadge(
                    hosting ? 'LIVE · 托管中' : (privileged ? 'READY · 已激活' : (capable ? 'PUBLIC API · 能力受限' : 'PAUSED · 未托管')),
                    tone: TpBadgeTone.onDark,
                    icon: hosting ? Icons.circle : Icons.lock_outline_rounded,
                    dense: true,
                  ),
                ],
              ),
              const SizedBox(height: 22),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: TpText(
                  title,
                  style: const TextStyle(
                    fontFamily: 'Manrope',
                    fontFamilyFallback: ['NotoSansSC'],
                    fontSize: 27,
                    height: 1.25,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.6,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: TpText(
                  description,
                  style: const TextStyle(fontSize: 13, height: 1.6, color: Color(0xFFD2D6CB)),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                children: [
                  Expanded(
                    child: _HeroFact(
                      label: hosting ? '当前活动号码' : '活动号码',
                      value: host.primarySim == null
                          ? '无'
                          : host.primarySim!.titleLine,
                      accent: accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _HeroFact(
                      label: '已授权主控',
                      value: '${host.authorizedDevices.length} 台',
                      accent: accent,
                    ),
                  ),
                ],
              ),
              if (capable) ...[
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: hosting
                          ? OutlinedButton.icon(
                              key: const ValueKey('host-pause-button'),
                              onPressed: onToggleHosting,
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                backgroundColor: Colors.white.withValues(alpha: 0.06),
                                side: BorderSide(color: Colors.white.withValues(alpha: 0.22)),
                              ),
                              icon: const Icon(Icons.pause_rounded, size: 18),
                              label: const TpText('暂停托管'),
                            )
                          : FilledButton.icon(
                              key: const ValueKey('host-start-button'),
                              onPressed: onToggleHosting,
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: const Color(0xFF062A24),
                                minimumSize: const Size(0, 50),
                              ),
                              icon: const Icon(Icons.shield_rounded, size: 18),
                              label: const TpText('开始托管'),
                            ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(
                      hosting ? Icons.verified_user_outlined : Icons.lock_outline_rounded,
                      size: 14,
                      color: Colors.white.withValues(alpha: 0.55),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TpText(
                        hosting ? '随时可以暂停；暂停后已配对关系保留，但不会接受远程操作。' : '开启前会再次显示授权范围，由你明确确认。',
                        style: TextStyle(fontSize: 11.3, height: 1.45, color: Colors.white.withValues(alpha: 0.58)),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _HeroFact extends StatelessWidget {
  const _HeroFact({required this.label, required this.value, required this.accent});

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TpText(label, style: TextStyle(fontSize: 10.5, color: Colors.white.withValues(alpha: 0.52))),
          const SizedBox(height: 3),
          TpText(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontFamily: 'Manrope', fontFamilyFallback: const ['NotoSansSC'], fontSize: 13, fontWeight: FontWeight.w700, color: accent),
          ),
        ],
      ),
    );
  }
}

class _TailnetCard extends StatelessWidget {
  const _TailnetCard({required this.controller});

  final TailPhoneController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final tailnet = controller.tailnet;
    final host = controller.host;
    return TpCard(
      onTap: () => context.go('/host/diagnostics'),
      padding: const EdgeInsets.all(15),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
            child: Icon(Icons.hub_rounded, size: 21, color: c.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    TpText('内置 Tailnet', style: context.texts.titleSmall),
                    const SizedBox(width: 7),
                    TpBadge(tailnet.phase.label, tone: TpBadgeTone.success, dense: true),
                  ],
                ),
                const SizedBox(height: 4),
                TpText(
                  host.nodeIp.isEmpty ? tailnet.nodeName : '${tailnet.nodeName} · ${host.nodeIp}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodySmall?.copyWith(
                    color: c.inkMuted,
                    fontFamily: 'JetBrainsMono',
                    fontSize: 11.3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(Icons.chevron_right_rounded, size: 20, color: c.inkFaint),
        ],
      ),
    );
  }
}

class _QuickStats extends StatelessWidget {
  const _QuickStats({required this.controller});

  final TailPhoneController controller;

  @override
  Widget build(BuildContext context) {
    final host = controller.host;
    final items = [
      (icon: Icons.verified_user_outlined, value: '${host.authorizedDevices.length}', label: '已授权主控', color: context.tp.primary),
      (icon: Icons.sim_card_outlined, value: host.primarySim?.label ?? '—', label: '活动号码', color: context.tp.accent),
      (icon: Icons.battery_charging_full_rounded, value: host.batteryLevel >= 0 ? '${host.batteryLevel}%' : '—', label: host.charging ? '电量 · 充电中' : '当前电量', color: context.tp.success),
    ];
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 10),
          Expanded(
            child: TpCard(
              padding: const EdgeInsets.fromLTRB(12, 13, 10, 12),
              radius: 20,
              boxShadow: [BoxShadow(color: context.tp.shadow, blurRadius: 16, offset: const Offset(0, 6))],
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(items[i].icon, size: 18, color: items[i].color),
                  const SizedBox(height: 10),
                  TpText(
                    items[i].value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.titleLarge?.copyWith(fontSize: 19),
                  ),
                  const SizedBox(height: 2),
                  TpText(
                    items[i].label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(color: context.tp.inkMuted, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// 本机内部存储的一行摘要。
///
/// 存储是可选的诊断信息：原生层取不到（老版本 / 无权限）时显示「— · 未知」，
/// 绝不显示 0 B —— 那会让用户以为手机真的存满了。
class _StorageCard extends StatelessWidget {
  const _StorageCard({required this.host});

  final HostSnapshot host;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Row(
        children: [
          Icon(Icons.storage_rounded, size: 18, color: c.primary),
          const SizedBox(width: 10),
          Expanded(
            child: TpText('存储', style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
          ),
          const SizedBox(width: 10),
          TpText(
            host.hasStorage
                ? tr('已用 {0} / 共 {1}', [
                    formatBytes(host.storageUsedBytes),
                    formatBytes(host.storageTotalBytes),
                  ])
                : '— · ${tr('未知')}',
            style: context.texts.bodySmall?.copyWith(
              color: host.hasStorage ? c.ink : c.inkMuted,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// 本机全部订阅的简表。
///
/// 概览页的「活动号码」只反映一张卡，多卡设备必须能在这里看到全部订阅，
/// 否则用户会以为这台手机只有一张卡。数据来自 `refreshHostSims()` 写入的真实订阅。
class _SubscriptionsCard extends StatelessWidget {
  const _SubscriptionsCard({required this.controller});

  final TailPhoneController controller;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final sims = controller.host.sims;
    return TpCard(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.sim_card_outlined, size: 18, color: c.primary),
              const SizedBox(width: 8),
              TpText('本机号码', style: context.texts.titleSmall),
              const SizedBox(width: 8),
              if (sims.isNotEmpty)
                TpBadge('${sims.length} 张卡', tone: TpBadgeTone.neutral, dense: true),
            ],
          ),
          const SizedBox(height: 10),
          if (sims.isEmpty)
            TpText(
              '尚未读取到本机订阅；开启托管后可读取号码。',
              style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12.5),
            )
          else
            for (var i = 0; i < sims.length; i++) ...[
              if (i > 0) const Divider(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText(sims[i].titleLine, style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
                        const SizedBox(height: 3),
                        TpText(
                          '${sims[i].numberLabel} · ${sims[i].tailLabel}',
                          style: context.texts.bodySmall?.copyWith(
                            color: c.inkMuted,
                            fontSize: 12,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  TpBadge(
                    sims[i].active ? '当前活动' : '待机',
                    tone: sims[i].active ? TpBadgeTone.accent : TpBadgeTone.neutral,
                    dense: true,
                  ),
                ],
              ),
            ],
        ],
      ),
    );
  }
}

class _NextStepNotice extends StatelessWidget {
  const _NextStepNotice({required this.controller, required this.onGoAuth});

  final TailPhoneController controller;
  final VoidCallback onGoAuth;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final host = controller.host;
    final capable = host.canStartHosting;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: c.border.withValues(alpha: 0.8)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: c.accentSoft, borderRadius: BorderRadius.circular(12)),
            child: Icon(Icons.flag_outlined, size: 18, color: c.accent),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpText('下一步', style: context.texts.labelSmall?.copyWith(color: c.inkMuted, letterSpacing: 0.4)),
                const SizedBox(height: 3),
                TpText(
                  !capable
                      ? '获得电话能力后，你还需要主动开启托管。'
                      : (host.authorizedDevices.isEmpty
                          ? '托管已就绪。生成配对二维码，让主控扫码并在这里确认授权。'
                          : '托管已就绪。开启后，已授权主控才能使用本机的电话与短信。'),
                  style: context.texts.bodySmall?.copyWith(color: c.ink, fontSize: 12.5, height: 1.5, fontWeight: FontWeight.w500),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: capable && host.hosting ? onGoAuth : null,
            child: const TpText('去授权'),
          ),
        ],
      ),
    );
  }
}

class _AuditCard extends StatelessWidget {
  const _AuditCard({required this.entries});

  final List<({DateTime at, String text})> entries;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    if (entries.isEmpty) {
      return const TpCard(
        padding: EdgeInsets.all(8),
        child: TpEmptyState(
          icon: Icons.history_rounded,
          title: '还没有事件',
          message: '激活、开启托管、配对与切卡等关键操作会显示在这里。',
          compact: true,
        ),
      );
    }
    return TpCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Column(
        children: [
          for (var i = 0; i < entries.length; i++) ...[
            if (i > 0) const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(top: 5),
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: i == 0 ? c.primary : c.inkFaint, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TpText(
                      entries[i].text,
                      style: context.texts.bodySmall?.copyWith(color: c.ink, fontSize: 12.5, height: 1.55),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TpText(
                    relativeTime(entries[i].at),
                    style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
