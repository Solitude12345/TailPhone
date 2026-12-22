import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class RoleSwitchPage extends ConsumerStatefulWidget {
  const RoleSwitchPage({super.key, required this.target});

  final DeviceRole target;

  @override
  ConsumerState<RoleSwitchPage> createState() => _RoleSwitchPageState();
}

class _RoleSwitchPageState extends ConsumerState<RoleSwitchPage> {
  bool _started = false;
  bool _requesting = false;
  DeviceRole? _initialRole;

  @override
  void initState() {
    super.initState();
    _initialRole = ref.read(appControllerProvider).role;
  }

  Future<void> _start() async {
    if (_requesting) return;
    final controller = ref.read(appControllerProvider);
    setState(() {
      _started = true;
      _requesting = true;
    });
    final result = await controller.switchRole(widget.target);
    if (!mounted) return;
    setState(() => _requesting = false);
    if (!result.ok && controller.switchProgress.step == RoleSwitchStep.idle) {
      setState(() => _started = false);
      showTpSnack(context, result.message ?? '当前无法切换角色。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final progress = controller.switchProgress;
    final inProgress = progress.inProgress;
    final from = _initialRole ?? controller.role;
    final target = widget.target;
    final done = _started && progress.step == RoleSwitchStep.done;
    final failed = _started && progress.step == RoleSwitchStep.failed;
    final blockers = controller.activeInteractionSummary;
    final c = context.tp;
    final targetColor = target == DeviceRole.client ? c.primary : c.accent;
    final targetSoft = target == DeviceRole.client ? c.primarySoft : c.accentSoft;

    return PopScope(
      canPop: !inProgress,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              TpPageHeader(
                title: '切换本机角色',
                eyebrow: 'ROLE SWITCH',
                subtitle: '不用卸载，也不用重新下载 APK',
                onBack: inProgress ? null : () => context.canPop() ? context.pop() : context.go('/settings'),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 32),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _RoleTransitionCard(from: from, to: target),
                          const SizedBox(height: 18),
                          AnimatedSwitcher(
                            duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 260),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: done
                                ? _SuccessView(
                                    key: const ValueKey('role-switch-done'),
                                    target: target,
                                    message: progress.message ?? '角色切换完成。',
                                    onEnter: () => context.go(target == DeviceRole.client ? '/client/devices' : '/host/overview'),
                                    onSettings: () => context.canPop() ? context.pop() : context.go('/settings'),
                                  )
                                : failed
                                    ? _FailedView(
                                        key: const ValueKey('role-switch-failed'),
                                        message: progress.message ?? '切换被中断，本机保持未托管状态。',
                                        onReset: () => context.go('/'),
                                      )
                                    : _started
                                        ? _ProgressView(
                                            key: const ValueKey('role-switch-progress'),
                                            progress: progress,
                                            target: target,
                                          )
                                        : _ConfirmView(
                                            key: const ValueKey('role-switch-confirm'),
                                            target: target,
                                            blockers: blockers,
                                            controller: controller,
                                            requesting: _requesting,
                                            onConfirm: _start,
                                            onCancel: () => context.canPop() ? context.pop() : context.go('/settings'),
                                          ),
                          ),
                          const SizedBox(height: 18),
                          Container(
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: c.surfaceRaised,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: c.border.withValues(alpha: 0.85)),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.lock_outline_rounded, size: 16, color: c.inkMuted),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: TpText(
                                    '角色切换只由本机用户发起。切换前若存在通话、来电、切卡或未决短信，系统会阻止并等待你处理，'
                                    '不会自动挂断、重发或强制切换。Tailnet 节点登录状态会保留。',
                                    style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.62, fontSize: 12),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (done) ...[
                            const SizedBox(height: 10),
                            Center(
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: targetSoft,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: TpText(
                                  '本机角色 · ${target.title}',
                                  style: context.texts.labelSmall?.copyWith(color: targetColor, fontWeight: FontWeight.w800),
                                ),
                              ),
                            ),
                          ],
                        ],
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

class _RoleTransitionCard extends StatelessWidget {
  const _RoleTransitionCard({required this.from, required this.to});

  final DeviceRole? from;
  final DeviceRole to;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
      radius: 26,
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: _RoleNode(role: from, label: '当前角色', highlighted: false)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: c.primarySoft,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(Icons.arrow_forward_rounded, size: 19, color: c.primary),
                    ),
                    const SizedBox(height: 4),
                    TpText('切换', style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5)),
                  ],
                ),
              ),
              Expanded(child: _RoleNode(role: to, label: '目标角色', highlighted: true)),
            ],
          ),
        ],
      ),
    );
  }
}

class _RoleNode extends StatelessWidget {
  const _RoleNode({required this.role, required this.label, required this.highlighted});

  final DeviceRole? role;
  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final isHost = role == DeviceRole.host;
    final color = role == null ? c.inkMuted : (isHost ? c.accent : c.primary);
    final soft = role == null ? c.surfaceSunken : (isHost ? c.accentSoft : c.primarySoft);
    return AnimatedContainer(
      duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 240),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      decoration: BoxDecoration(
        color: highlighted ? soft.withValues(alpha: 0.65) : c.surfaceRaised,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: highlighted ? color.withValues(alpha: 0.36) : c.border,
          width: highlighted ? 1.3 : 1,
        ),
      ),
      child: Column(
        children: [
          TpText(label, style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5, letterSpacing: 0.4)),
          const SizedBox(height: 9),
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: soft, borderRadius: BorderRadius.circular(14)),
            child: Icon(
              isHost ? Icons.account_tree_rounded : (role == null ? Icons.hourglass_empty_rounded : Icons.devices_rounded),
              size: 22,
              color: color,
            ),
          ),
          const SizedBox(height: 9),
          TpText(
            role == null ? '未选择' : role!.title,
            style: context.texts.titleMedium?.copyWith(fontSize: 16, color: highlighted ? color : c.ink),
          ),
          const SizedBox(height: 3),
          TpText(
            role == null ? '等待选择' : role!.subtitle,
            textAlign: TextAlign.center,
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5),
          ),
        ],
      ),
    );
  }
}

class _ConfirmView extends StatelessWidget {
  const _ConfirmView({
    super.key,
    required this.target,
    required this.blockers,
    required this.controller,
    required this.requesting,
    required this.onConfirm,
    required this.onCancel,
  });

  final DeviceRole target;
  final ActiveInteractionSummary blockers;
  final TailPhoneController controller;
  final bool requesting;
  final VoidCallback onConfirm;
  final VoidCallback onCancel;

  String? _blockerReason() {
    if (controller.activeCall != null) return '当前有一通正在进行的通话，请先结束通话。';
    if (controller.incomingCalls.isNotEmpty) return '还有 ${controller.incomingCalls.length} 通待接来电，请先接听或拒接。';
    if (controller.pendingSendCount > 0) return '还有 ${controller.pendingSendCount} 条未决短信，请等待回执或核实结果。';
    if (controller.role == DeviceRole.host && controller.host.switchingSim) {
      return '号码正在切换中，请等待激活与业务注册完成。';
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final reason = _blockerReason();
    final blocked = reason != null || blockers.blocked;
    final steps = [
      (icon: Icons.fact_check_outlined, title: '检查活动操作', detail: '核对通话、来电、切卡与未决发信结果。'),
      (icon: Icons.stop_circle_outlined, title: '停用旧角色', detail: '停止接收新命令，关闭旧会话、通知与媒体，递增角色代次。'),
      (icon: Icons.cleaning_services_outlined, title: '清理原生资源', detail: '回收音频焦点、监听器与特权桥；旧回调不再生效。'),
      (icon: Icons.switch_account_outlined, title: '启用新角色', detail: '复用 Tailnet 节点登录，按新角色恢复界面。'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TpText('切换时将执行', style: context.texts.titleMedium),
        const SizedBox(height: 10),
        TpCard(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 4),
          child: Column(
            children: [
              for (var i = 0; i < steps.length; i++) ...[
                if (i > 0) const Divider(),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: i == 0 ? c.primarySoft : c.surfaceSunken,
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: Icon(steps[i].icon, size: 17, color: i == 0 ? c.primary : c.inkMuted),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TpText('${i + 1}. ${steps[i].title}', style: context.texts.titleSmall?.copyWith(fontSize: 13.5)),
                            const SizedBox(height: 3),
                            TpText(steps[i].detail, style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12)),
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
        if (blocked) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: c.warningSoft,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: c.warning.withValues(alpha: 0.22)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.hourglass_top_rounded, size: 20, color: c.warning),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TpText('现在不能切换', style: context.texts.titleSmall?.copyWith(color: c.warning)),
                      const SizedBox(height: 4),
                      TpText(
                        '${reason ?? '有活动中的操作尚未完成。'}系统不会自动挂断、重发或强行切换，请处理后再返回。',
                        style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.55, fontSize: 12.3),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        if (blocked) ...[
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: onCancel,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const TpText('返回处理'),
            ),
          ),
        ] else ...[
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey('confirm-role-switch-button'),
              onPressed: requesting ? null : onConfirm,
              icon: const Icon(Icons.swap_horiz_rounded, size: 19),
              label: TpText('确认并切换为${target.title} · ${target.subtitle}'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: TextButton(onPressed: requesting ? null : onCancel, child: const TpText('暂不切换')),
          ),
        ],
      ],
    );
  }
}

class _ProgressView extends StatelessWidget {
  const _ProgressView({super.key, required this.progress, required this.target});

  final RoleSwitchProgress progress;
  final DeviceRole target;

  int get _ordinal {
    switch (progress.step) {
      case RoleSwitchStep.idle:
      case RoleSwitchStep.checking:
        return 0;
      case RoleSwitchStep.stoppingOldRole:
        return 1;
      case RoleSwitchStep.cleaning:
        return 2;
      case RoleSwitchStep.enablingNewRole:
        return 3;
      case RoleSwitchStep.done:
        return 4;
      case RoleSwitchStep.failed:
        return -1;
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final ordinal = _ordinal;
    final title = switch (progress.step) {
      RoleSwitchStep.idle || RoleSwitchStep.checking => '检查活动操作',
      RoleSwitchStep.stoppingOldRole => '停用旧角色',
      RoleSwitchStep.cleaning => '清理原生资源',
      RoleSwitchStep.enablingNewRole => '启用新角色',
      RoleSwitchStep.done => '切换完成',
      RoleSwitchStep.failed => '切换中断',
    };
    final steps = [
      '检查通话、切卡与未决短信',
      '停止旧角色的会话、通知与媒体',
      '回收特权桥或主控监听资源',
      '启用${target.title}并恢复界面',
    ];
    final fraction = ((ordinal + 1) / 4).clamp(0.15, 1.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TpCard(
          padding: const EdgeInsets.all(18),
          borderColor: c.primary.withValues(alpha: 0.26),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.4, color: c.primary),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText(title, style: context.texts.titleMedium),
                        const SizedBox(height: 2),
                        TpText('正在切换，请保持本机解锁并停留在前台', style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 12)),
                      ],
                    ),
                  ),
                  TpText(
                    '${ordinal + 1} / 4',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.primary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              ClipRRect(
                borderRadius: BorderRadius.circular(99),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0.08, end: fraction.toDouble()),
                  duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 380),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, _) => LinearProgressIndicator(
                    value: value,
                    minHeight: 6,
                    backgroundColor: c.surfaceSunken,
                    color: c.primary,
                  ),
                ),
              ),
              const SizedBox(height: 15),
              AnimatedSwitcher(
                duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                child: Container(
                  key: ValueKey(progress.message),
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(13)),
                  child: TpText(
                    progress.message ?? '正在检查当前状态…',
                    style: context.texts.bodySmall?.copyWith(color: c.ink, height: 1.6, fontSize: 12.5),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              for (var i = 0; i < steps.length; i++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 9),
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: i < ordinal ? c.successSoft : (i == ordinal ? c.primarySoft : c.surfaceSunken),
                          shape: BoxShape.circle,
                        ),
                        child: i < ordinal
                            ? Icon(Icons.check_rounded, size: 13, color: c.success)
                            : (i == ordinal
                                ? Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: CircularProgressIndicator(strokeWidth: 1.8, color: c.primary),
                                  )
                                : Icon(Icons.circle_outlined, size: 12, color: c.inkFaint)),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TpText(
                          steps[i],
                          style: context.texts.bodySmall?.copyWith(
                            color: i <= ordinal ? c.ink : c.inkFaint,
                            fontWeight: i == ordinal ? FontWeight.w700 : FontWeight.w500,
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.info_outline_rounded, size: 15, color: c.inkFaint),
            const SizedBox(width: 7),
            Expanded(
              child: TpText(
                '如果进程在中途被终止，下次启动会先进入未托管状态并清理旧资源，不会重放拨号、发信或切卡。',
                style: context.texts.bodySmall?.copyWith(color: c.inkFaint, height: 1.6, fontSize: 12),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _SuccessView extends StatelessWidget {
  const _SuccessView({
    super.key,
    required this.target,
    required this.message,
    required this.onEnter,
    required this.onSettings,
  });

  final DeviceRole target;
  final String message;
  final VoidCallback onEnter;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final color = target == DeviceRole.client ? c.primary : c.accent;
    final soft = target == DeviceRole.client ? c.primarySoft : c.accentSoft;
    return Column(
      children: [
        TpCard(
          padding: const EdgeInsets.all(22),
          borderColor: color.withValues(alpha: 0.28),
          child: Column(
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(color: soft, shape: BoxShape.circle),
                child: Icon(Icons.check_rounded, size: 36, color: color),
              ),
              const SizedBox(height: 15),
              TpText('已切换为${target.title}', style: context.texts.headlineMedium?.copyWith(fontSize: 23), textAlign: TextAlign.center),
              const SizedBox(height: 7),
              TpText(message, textAlign: TextAlign.center, style: context.texts.bodyMedium?.copyWith(color: c.inkMuted, height: 1.6)),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: BorderRadius.circular(14)),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      target == DeviceRole.host ? Icons.usb_rounded : Icons.hub_rounded,
                      size: 17,
                      color: color,
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: TpText(
                        target == DeviceRole.host
                            ? '远程托管保持关闭。请在概览页重新确认 ADB 激活与授权范围后再开启。'
                            : 'Tailnet 节点登录状态已复用，已配对的备用机重新可用；主控不会启动被控特权进程。',
                        style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12.3),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 17),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('role-switch-enter-button'),
                  onPressed: onEnter,
                  style: FilledButton.styleFrom(backgroundColor: color, foregroundColor: Colors.white),
                  icon: Icon(target == DeviceRole.host ? Icons.account_tree_rounded : Icons.devices_rounded, size: 19),
                  label: TpText(target == DeviceRole.host ? '进入被控概览' : '进入主控设备页'),
                ),
              ),
              const SizedBox(height: 6),
              TextButton(onPressed: onSettings, child: const TpText('返回设置')),
            ],
          ),
        ),
      ],
    );
  }
}

class _FailedView extends StatelessWidget {
  const _FailedView({super.key, required this.message, required this.onReset});

  final String message;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return TpCard(
      padding: const EdgeInsets.all(22),
      borderColor: c.danger.withValues(alpha: 0.3),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(color: c.dangerSoft, shape: BoxShape.circle),
            child: Icon(Icons.restart_alt_rounded, size: 36, color: c.danger),
          ),
          const SizedBox(height: 15),
          TpText('切换未完成', style: context.texts.headlineMedium?.copyWith(fontSize: 23)),
          const SizedBox(height: 7),
          TpText(message, textAlign: TextAlign.center, style: context.texts.bodyMedium?.copyWith(color: c.inkMuted, height: 1.6)),
          const SizedBox(height: 10),
          TpText(
            '为保证安全，本机现在处于未托管状态。旧角色的通知、会话和特权桥均不会继续工作。',
            textAlign: TextAlign.center,
            style: context.texts.bodySmall?.copyWith(color: c.danger, height: 1.55, fontSize: 12.3),
          ),
          const SizedBox(height: 18),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onReset,
              icon: const Icon(Icons.home_outlined, size: 18),
              label: const TpText('返回角色选择'),
            ),
          ),
        ],
      ),
    );
  }
}
