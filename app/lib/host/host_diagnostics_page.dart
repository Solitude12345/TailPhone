import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class HostDiagnosticsPage extends ConsumerWidget {
  const HostDiagnosticsPage({super.key});

  String _diagnosticText(TailPhoneController controller) {
    final host = controller.host;
    final lines = [
      'TailPhone diagnostics',
      'role=${controller.role?.wireName ?? 'none'}',
      'preview=${controller.isDemo}',
      'hostId=${host.hostId}',
      'nodeId=${host.nodeId}',
      'nodeName=${controller.tailnet.nodeName}',
      'nodePhase=${controller.tailnet.phase.name}',
      'tailnetIp=${controller.tailnet.nodeIp ?? 'none'}',
      'activation=${host.activation.name}',
      'hosting=${host.hosting}',
      'activeSim=${host.activeSim?.id ?? 'none'}',
      'simCount=${host.sims.length}',
      'simSwitchPhase=${host.simSwitchPhase.name}',
      'authorizedDevices=${host.authorizedDevices.length}',
      'pendingPairs=${host.pendingPairs.length}',
      'appVersion=0.1.0',
    ];
    return lines.join('\n');
  }

  Future<void> _copy(BuildContext context, TailPhoneController controller) async {
    await Clipboard.setData(ClipboardData(text: _diagnosticText(controller)));
    if (context.mounted) {
      showTpSnack(context, '诊断信息已复制。内容不包含号码、短信正文、验证码或节点私钥。');
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    final c = context.tp;
    final activation = host.activation;
    final tailnetOnline = controller.tailnetOnline;
    final hosting = host.canHost;
    final activationTone = activation == ActivationPhase.active
        ? TpBadgeTone.success
        : (activation == ActivationPhase.publicApi
            ? TpBadgeTone.primary
            : (activation == ActivationPhase.activating
            ? TpBadgeTone.info
            : (activation == ActivationPhase.failed ? TpBadgeTone.danger : TpBadgeTone.warning)));
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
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
                        TpText('连接诊断', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '只展示技术状态与计数，不记录号码、短信正文、验证码或凭据',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  if (controller.isDemo)
                    const TpBadge('预览数据', tone: TpBadgeTone.info, icon: Icons.science_outlined),
                ],
              ),
              const SizedBox(height: 18),
              TpCard(
                padding: const EdgeInsets.all(19),
                radius: 26,
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF103B36), Color(0xFF0A2723), Color(0xFF071C19)],
                ),
                borderColor: Colors.white.withValues(alpha: 0.08),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(17),
                        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                      ),
                      child: Icon(
                        hosting ? Icons.monitor_heart_rounded : Icons.monitor_heart_outlined,
                        size: 25,
                        color: hosting ? const Color(0xFF64E8CF) : const Color(0xFFFFC57E),
                      ),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          TpText(
                            hosting ? '被控服务运行中' : '托管未运行',
                            style: const TextStyle(
                              fontFamily: 'Manrope',
                              fontFamilyFallback: ['NotoSansSC'],
                              fontSize: 20,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 4),
                          TpText(
                            hosting
                                ? '等待已授权主控连接 · 空闲时没有远端媒体会话'
                                : (activation == ActivationPhase.active
                                    ? '特权桥已激活，等待你开启托管'
                                    : (activation == ActivationPhase.publicApi
                                        ? '公开 API 模式已就绪，等待你开启托管'
                                        : '先完成 ADB 激活并开启托管')),
                            style: const TextStyle(fontSize: 12.3, height: 1.5, color: Color(0xFFA8CEC5)),
                          ),
                        ],
                      ),
                    ),
                    TpBadge(
                      hosting ? 'LIVE' : 'IDLE',
                      tone: TpBadgeTone.onDark,
                      icon: hosting ? Icons.sensors_rounded : Icons.pause_rounded,
                      dense: true,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              SectionTitle(
                title: '能力状态',
                subtitle: '每项独立核对；未验证的能力不会显示为“可通话”',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              TpCard(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Column(
                  children: [
                    _TelephonyCapabilityRow(
                      snapshot: controller.telephonyCapabilitySnapshot,
                      privileged: activation == ActivationPhase.active,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.build_circle_outlined,
                      title: '特权电话桥',
                      detail: host.activationMessage ?? '通过同 UID Binder 校验精确通话状态与路由。',
                      badge: activation.label,
                      tone: activationTone,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.hub_outlined,
                      title: 'Tailnet 节点',
                      detail: tailnetOnline
                          ? '${controller.tailnet.nodeName} · ${controller.tailnet.nodeIp ?? '分配中'} · 节点身份已持久化'
                          : '节点未上线，无法接受或发起信令连接。',
                      badge: controller.tailnet.phase.label,
                      tone: tailnetOnline ? TpBadgeTone.success : TpBadgeTone.warning,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.lock_outline_rounded,
                      title: '控制信令监听',
                      detail: hosting
                          ? '${host.nodeIp.isEmpty ? '—' : host.nodeIp}:8443 · WebSocket over Tailnet · 仅已授权主控可认证'
                          : '未监听 · 开启托管后只允许已配对主控认证',
                      badge: hosting ? 'TCP 8443' : '未监听',
                      tone: hosting ? TpBadgeTone.primary : TpBadgeTone.neutral,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.swap_horiz_rounded,
                      title: '本机回环 TURN 适配器',
                      detail: hosting
                          ? '按通话会话启动 · 仅绑定 127.0.0.1 随机 UDP · 短期凭据不离开原生层'
                          : '空闲时关闭 · 仅在通话预留成功后按需创建',
                      badge: hosting ? '按需就绪' : '空闲',
                      tone: hosting ? TpBadgeTone.primary : TpBadgeTone.neutral,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.graphic_eq_rounded,
                      title: '语音与音频门控',
                      detail: '目标 PCMU 8 kHz / 64 kbps / 20 ms；先静音媒体准备，精确 active 后才打开上行。',
                      badge: '按需开启',
                      tone: TpBadgeTone.warning,
                    ),
                    const Divider(),
                    _CapabilityRow(
                      icon: Icons.storage_rounded,
                      title: '本地业务库与请求去重',
                      detail: '副作用命令按 requestId 记录尝试摘要；同 ID 不同参数拒绝，结果未知不自动重发。',
                      badge: '本机权威',
                      tone: TpBadgeTone.primary,
                    ),
                  ],
                ),
              ),
              if (controller.isDemo) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(color: c.infoSoft, borderRadius: BorderRadius.circular(16)),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.science_outlined, size: 17, color: c.info),
                      const SizedBox(width: 9),
                      Expanded(
                        child: TpText(
                          '当前是交互预览模式：节点在线、激活状态与媒体路径为本地模拟，不代表真实 Android WebRTC、'
                          '回环 TURN 或运营商网络。',
                          style: context.texts.bodySmall?.copyWith(color: c.info, height: 1.6, fontSize: 12.3),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 24),
              SectionTitle(
                title: '当前实例',
                subtitle: '可复制给开发者的去敏感诊断摘要',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              TpCard(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Column(
                  children: [
                    TpInfoRow(label: '本机角色', value: controller.role?.title ?? '未选择'),
                    const Divider(),
                    TpInfoRow(label: 'hostId', value: host.hostId, mono: true),
                    const Divider(),
                    TpInfoRow(label: '节点稳定标识', value: host.nodeId, mono: true),
                    const Divider(),
                    TpInfoRow(label: 'Tailnet IPv4', value: controller.tailnet.nodeIp ?? '未分配', mono: true),
                    const Divider(),
                    TpInfoRow(label: '托管状态', value: hosting ? '正在托管' : '已关闭', valueColor: hosting ? c.success : c.inkMuted),
                    const Divider(),
                      TpInfoRow(label: '活动号码', value: host.primarySim == null ? '无' : '${host.primarySim!.label} · ${host.primarySim!.tailLabel}'),
                    const Divider(),
                    TpInfoRow(label: '已授权主控', value: '${host.authorizedDevices.length} 台'),
                    const Divider(),
                    const TpInfoRow(label: '应用版本', value: 'TailPhone 0.1.0'),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('copy-diagnostics-button'),
                  onPressed: () => _copy(context, controller),
                  icon: const Icon(Icons.copy_all_rounded, size: 18),
                  label: const TpText('复制诊断摘要'),
                ),
              ),
              const SizedBox(height: 24),
              SectionTitle(
                title: '生命周期事件',
                subtitle: '最近 ${controller.audit.length.clamp(0, 8)} 条本机事件',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              if (controller.audit.isEmpty)
                const TpCard(
                  padding: EdgeInsets.all(6),
                  child: TpEmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: '暂无事件',
                    message: '激活、托管、配对与切卡会留下最小必要的审计记录。',
                    compact: true,
                  ),
                )
              else
                TpCard(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Column(
                    children: [
                      for (var i = 0; i < controller.audit.take(8).length; i++) ...[
                        if (i > 0) const Divider(),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 10),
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
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    TpText(
                                      controller.audit[i].text,
                                      style: context.texts.bodySmall?.copyWith(color: c.ink, fontSize: 12.5, height: 1.55),
                                    ),
                                    const SizedBox(height: 3),
                                    TpText(
                                      '${formatClock(controller.audit[i].at)} · ${relativeTime(controller.audit[i].at)}',
                                      style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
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

class _TelephonyCapabilityRow extends StatelessWidget {
  const _TelephonyCapabilityRow({required this.snapshot, required this.privileged});

  final TelephonyCapabilitySnapshot snapshot;
  final bool privileged;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final ops = TelephonyOp.values.where(snapshot.capabilities.contains).toList(growable: false);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(12)),
            child: Icon(Icons.tune_rounded, size: 18, color: c.inkMuted),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 7,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TpText('电话能力分级', style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
                    TpBadge(
                      privileged
                          ? '特权已激活'
                          : (snapshot.isPublicApiMode ? '公开 API 模式' : '需要激活'),
                      tone: privileged ? TpBadgeTone.success : TpBadgeTone.warning,
                      dense: true,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (ops.isEmpty)
                  TpText(
                    '尚未读取到可用电话能力。',
                    style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12),
                  )
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final op in ops)
                        TpBadge(op.label, tone: TpBadgeTone.primary, dense: true),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CapabilityRow extends StatelessWidget {
  const _CapabilityRow({
    required this.icon,
    required this.title,
    required this.detail,
    required this.badge,
    required this.tone,
  });

  final IconData icon;
  final String title;
  final String detail;
  final String badge;
  final TpBadgeTone tone;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(color: c.surfaceSunken, borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, size: 18, color: c.inkMuted),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 7,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    TpText(title, style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
                    TpBadge(badge, tone: tone, dense: true),
                  ],
                ),
                const SizedBox(height: 4),
                TpText(detail, style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
