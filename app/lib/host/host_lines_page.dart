import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class HostLinesPage extends ConsumerStatefulWidget {
  const HostLinesPage({super.key});

  @override
  ConsumerState<HostLinesPage> createState() => _HostLinesPageState();
}

class _HostLinesPageState extends ConsumerState<HostLinesPage> {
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

  Future<void> _switchTo(SimProfile target) async {
    final controller = ref.read(appControllerProvider);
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
          title: TpText('切换到 ${target.titleLine}？'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TpText(
                '将亮屏并通过系统 STK 菜单启用目标配置。切卡期间蜂窝网络可能短暂断开，'
                '完成后还需等待运营商业务注册。',
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(13)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText('目标号码', style: dialogContext.texts.labelSmall?.copyWith(color: c.inkMuted)),
                    const SizedBox(height: 4),
                    TpText('${target.label} · ${target.tailLabel} · ${target.numberLabel}', style: dialogContext.texts.titleSmall),
                    const SizedBox(height: 5),
                    TpText('ICCID  ${target.maskedIccid}', style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10.5, color: Color(0xFF455A54))),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              TpText(
                '同一时间只允许一次切卡。系统不会自动改用其他 SIM，也不会在结果未知时重复切换。',
                style: dialogContext.texts.bodySmall?.copyWith(height: 1.55),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('取消')),
            FilledButton(
              key: const ValueKey('confirm-switch-sim-button'),
              style: FilledButton.styleFrom(backgroundColor: c.accent, foregroundColor: c.onAccent),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const TpText('确认切换'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    final result = await controller.switchSim(target.id);
    if (!mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '号码已切换并完成注册。' : '切换未完成。'), error: !result.ok);
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final host = controller.host;
    final c = context.tp;
    final now = DateTime.now();
    final cooldown = host.cooldownRemaining(now);
    final active = host.primarySim;
    final canOperate = host.canHost && host.privileged;
    final blockedLabel = !host.canStartHosting
        ? '请先获得电话能力'
        : (!host.privileged ? '公开 API 模式不可切卡' : '请先开启托管');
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
                        TpText('本机号码', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '${host.sims.length} 张 SIM/eSIM · 当前 ${active == null ? '无活动号码' : '${active.label} · ${active.carrier}'}',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  TpBadge(
                    cooldown > Duration.zero ? '冷却 ${cooldown.inSeconds + 1}s' : (canOperate ? '可管理' : blockedLabel),
                    tone: cooldown > Duration.zero ? TpBadgeTone.warning : (canOperate ? TpBadgeTone.primary : TpBadgeTone.neutral),
                    icon: Icons.sim_card_outlined,
                    dense: true,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              if (!canOperate) ...[
                _DisabledNotice(activation: host.activation, hosting: host.hosting),
                const SizedBox(height: 14),
              ],
              if (host.sims.isEmpty) ...[
                const _NoSubscriptionsNotice(),
                const SizedBox(height: 14),
              ],
              if (active != null) _ActiveLineHero(sim: active, hosting: host.canHost),
              if (host.simSwitchPhase != SimSwitchPhase.idle && host.lastSimSwitchMessage != null) ...[
                const SizedBox(height: 14),
                _SwitchStatusCard(host: host, cooldown: cooldown),
              ],
              const SizedBox(height: 24),
              SectionTitle(
                title: '号码与订阅',
                subtitle: '按 ICCID 与当前活动订阅核对，不凭卡槽或默认卡猜测',
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
              ),
              for (var i = 0; i < host.sims.length; i++) ...[
                if (i > 0) const SizedBox(height: 12),
                _SimSwitchCard(
                  sim: host.sims[i],
                  canOperate: canOperate,
                  blockedLabel: blockedLabel,
                  switching: host.switchingSim,
                  switchingThis: host.simSwitchTargetId == host.sims[i].id && host.switchingSim,
                  cooldown: cooldown,
                  onSwitch: () => _switchTo(host.sims[i]),
                ),
              ],
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: c.surfaceRaised,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: c.border.withValues(alpha: 0.8)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.schedule_rounded, size: 17, color: c.accent),
                        const SizedBox(width: 8),
                        TpText('切卡保护', style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
                      ],
                    ),
                    const SizedBox(height: 9),
                    TpText(
                      '· 同一时间仅允许一个切卡操作，确认前会先核对当前没有通话占用。\n'
                      '· 单机切卡至少间隔 15 秒，避免连续触发 SIM 卡 STK 菜单卡死。\n'
                      '· 分别报告“目标 ICCID 已激活”和“运营商业务已注册”，不把前者当作可通话。\n'
                      '· 需要保持屏幕点亮并走系统 STK；不同运营商菜单与注册耗时可能不同。',
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.75, fontSize: 12.2),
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

/// 未托管或托管服务未运行时，原生会拒绝返回订阅。这里只做说明，不报错、不弹窗。
class _NoSubscriptionsNotice extends StatelessWidget {
  const _NoSubscriptionsNotice();

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(16)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.sim_card_outlined, size: 18, color: c.inkMuted),
          const SizedBox(width: 9),
          Expanded(
            child: TpText(
              '尚未读取到本机订阅；开启托管后可读取号码。',
              style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _DisabledNotice extends StatelessWidget {
  const _DisabledNotice({required this.activation, required this.hosting});

  final ActivationPhase activation;
  final bool hosting;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final String message;
    if (!activation.canHost) {
      message = '尚未获得电话能力，当前不能发起切卡。请先在概览页完成公开 API 授权或特权激活。';
    } else if (!activation.isPrivileged) {
      message = '公开 API 模式无法切卡：切换 SIM 配置需要 root 或 ADB 特权激活。';
    } else if (!hosting) {
      message = '托管已暂停，当前不能发起切卡。请在概览页重新开启托管。';
    } else {
      message = '当前不能发起切卡，请稍后重试。';
    }
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(16)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: c.warning),
          const SizedBox(width: 9),
          Expanded(
            child: TpText(
              message,
              style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.55, fontSize: 12.5),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveLineHero extends StatelessWidget {
  const _ActiveLineHero({required this.sim, required this.hosting});

  final SimProfile sim;
  final bool hosting;

  @override
  Widget build(BuildContext context) {
    return TpCard(
      padding: const EdgeInsets.all(20),
      radius: 26,
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF382711), Color(0xFF22180C), Color(0xFF181008)],
      ),
      borderColor: Colors.white.withValues(alpha: 0.08),
      boxShadow: [
        BoxShadow(color: const Color(0xFFE39A3B).withValues(alpha: 0.12), blurRadius: 28, offset: const Offset(0, 12)),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFFFBD68).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(13),
                ),
                child: const Icon(Icons.sim_card_rounded, size: 19, color: Color(0xFFFFC57E)),
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText(
                      'CURRENT ACTIVE LINE',
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.1,
                        color: Color(0xFFDBB884),
                      ),
                    ),
                    SizedBox(height: 3),
                    TpText(
                      '当前活动号码',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontFamilyFallback: ['NotoSansSC'],
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              TpBadge(
                hosting ? '可被主控使用' : '托管未开启',
                tone: TpBadgeTone.onDark,
                icon: hosting ? Icons.sensors_rounded : Icons.pause_rounded,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText(
                      sim.label,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFFFC57E),
                      ),
                    ),
                    const SizedBox(height: 4),
                    TpText(
                      sim.carrierLabel,
                      style: const TextStyle(
                        fontFamily: 'Manrope',
                        fontFamilyFallback: ['NotoSansSC'],
                        fontSize: 25,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 5),
                    TpText(
                      sim.numberLabel,
                      style: const TextStyle(
                        fontSize: 14,
                        letterSpacing: 0.4,
                        color: Color(0xFFDCECDD),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  SignalBars(level: sim.signalLevel, color: const Color(0xFFFFD08F)),
                  const SizedBox(height: 5),
                  TpText(
                    '${sim.signalDbm} dBm · ${sim.networkType}',
                    style: const TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 10,
                      color: Color(0xFFC7DCD3),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              TpBadge(sim.voiceRegistered ? '语音已注册' : '语音未注册', tone: TpBadgeTone.onDark, icon: sim.voiceRegistered ? Icons.check_rounded : Icons.error_outline_rounded, dense: true),
              TpBadge(sim.dataRegistered ? '数据已注册' : '等待网络注册', tone: TpBadgeTone.onDark, icon: sim.dataRegistered ? Icons.check_rounded : Icons.sync_rounded, dense: true),
              TpBadge(sim.iccidTailLabel, tone: TpBadgeTone.onDark, dense: true),
            ],
          ),
        ],
      ),
    );
  }
}

class _SwitchStatusCard extends StatelessWidget {
  const _SwitchStatusCard({required this.host, required this.cooldown});

  final HostSnapshot host;
  final Duration cooldown;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final phase = host.simSwitchPhase;
    if (phase == SimSwitchPhase.serviceReady) {
      return Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(color: c.successSoft, borderRadius: BorderRadius.circular(16)),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.check_circle_rounded, size: 18, color: c.success),
            const SizedBox(width: 9),
            Expanded(
              child: TpText(
                '${host.lastSimSwitchMessage ?? '号码已切换完成。'}${cooldown > Duration.zero ? ' 冷却还剩 ${cooldown.inSeconds + 1} 秒。' : ''}',
                style: context.texts.bodySmall?.copyWith(color: c.success, fontSize: 12.5, height: 1.55, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }
    if (phase == SimSwitchPhase.failed) {
      return Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(color: c.dangerSoft, borderRadius: BorderRadius.circular(16)),
        child: Row(
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: c.danger),
            const SizedBox(width: 9),
            Expanded(
              child: TpText(
                host.lastSimSwitchMessage ?? '切卡失败，请先核实当前实际活动号码。',
                style: context.texts.bodySmall?.copyWith(color: c.danger, fontSize: 12.5, height: 1.55, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(color: c.infoSoft, borderRadius: BorderRadius.circular(16)),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 17,
            height: 17,
            child: CircularProgressIndicator(strokeWidth: 2, color: c.info, backgroundColor: c.info.withValues(alpha: 0.16)),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: TpText(
              host.lastSimSwitchMessage ?? '正在切换号码，请稍候…',
              style: context.texts.bodySmall?.copyWith(color: c.info, fontSize: 12.5, height: 1.55, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}

class _SimSwitchCard extends StatelessWidget {
  const _SimSwitchCard({
    required this.sim,
    required this.canOperate,
    required this.blockedLabel,
    required this.switching,
    required this.switchingThis,
    required this.cooldown,
    required this.onSwitch,
  });

  final SimProfile sim;
  final bool canOperate;
  final String blockedLabel;
  final bool switching;
  final bool switchingThis;
  final Duration cooldown;
  final VoidCallback onSwitch;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final isActive = sim.enabled && sim.active;
    final canSwitch = canOperate && !isActive && !switching && cooldown <= Duration.zero && sim.enabled;
    final String buttonLabel;
    if (switchingThis) {
      buttonLabel = '正在切换…';
    } else if (isActive) {
      buttonLabel = '当前活动号码';
    } else if (!canOperate) {
      buttonLabel = blockedLabel;
    } else if (cooldown > Duration.zero) {
      buttonLabel = '冷却中 · ${cooldown.inSeconds + 1}s';
    } else {
      buttonLabel = '切换到此号码';
    }
    return TpCard(
      padding: const EdgeInsets.all(16),
      borderColor: isActive ? c.accent.withValues(alpha: 0.42) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: isActive ? c.accentSoft : c.surfaceSunken,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(Icons.sim_card_outlined, size: 21, color: isActive ? c.accent : c.inkMuted),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: TpText(sim.titleLine, style: context.texts.titleMedium?.copyWith(fontSize: 15.5)),
                        ),
                        const SizedBox(width: 7),
                        TpBadge(
                          isActive ? '当前活动' : '待机',
                          tone: isActive ? TpBadgeTone.accent : TpBadgeTone.neutral,
                          dense: true,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    TpText(
                      sim.numberLabel,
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
                  SignalBars(level: sim.signalLevel, color: sim.enabled ? c.ink : c.inkFaint),
                  const SizedBox(height: 3),
                  TpText(
                    sim.enabled ? '${sim.signalDbm} dBm · ${sim.networkType}' : '已停用',
                    style: context.texts.bodySmall?.copyWith(fontFamily: 'JetBrainsMono', fontSize: 10, color: c.inkMuted),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
            decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(12)),
            child: Column(
              children: [
                Row(
                  children: [
                    Icon(Icons.fingerprint_rounded, size: 14, color: c.inkFaint),
                    const SizedBox(width: 6),
                    Expanded(
                      child: TpText(
                        'ICCID  ${sim.maskedIccid}',
                        style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 10.5, color: Color(0xFF455A54)),
                      ),
                    ),
                    TpBadge(sim.voiceRegistered ? '语音 ✓' : '语音 —', tone: sim.voiceRegistered ? TpBadgeTone.success : TpBadgeTone.warning, dense: true),
                    const SizedBox(width: 5),
                    TpBadge(sim.dataRegistered ? '数据 ✓' : '数据 —', tone: sim.dataRegistered ? TpBadgeTone.success : TpBadgeTone.warning, dense: true),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: isActive
                ? OutlinedButton.icon(
                    onPressed: null,
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 46)),
                    icon: const Icon(Icons.check_circle_rounded, size: 17),
                    label: TpText(buttonLabel),
                  )
                : FilledButton.icon(
                    key: ValueKey('switch-sim-${sim.id}'),
                    onPressed: canSwitch ? onSwitch : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 46),
                      backgroundColor: c.accent,
                      foregroundColor: c.onAccent,
                    ),
                    icon: switchingThis
                        ? SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: c.onAccent))
                        : Icon(canSwitch ? Icons.swap_horiz_rounded : Icons.lock_clock_rounded, size: 18),
                    label: TpText(buttonLabel),
                  ),
          ),
        ],
      ),
    );
  }
}
