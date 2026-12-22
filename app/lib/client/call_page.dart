import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/seed.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'devices_page.dart';

class CallPage extends ConsumerStatefulWidget {
  const CallPage({super.key});

  @override
  ConsumerState<CallPage> createState() => _CallPageState();
}

class _CallPageState extends ConsumerState<CallPage> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse;
  Timer? _timer;
  bool _ending = false;
  String _dtmf = '';

  @override
  void initState() {
    super.initState();
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800));
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncPulse();
      // 通知内接听：首帧且 activeCall 对应时，尽快让原生解除「正在接听…」遮罩。
      // 非通知路径下该方法立即返回，不会触达原生。
      final controller = ref.read(appControllerProvider);
      if (controller.activeCall != null) {
        unawaited(controller.confirmCallUiShownForActiveCall());
      }
    });
  }

  void _syncPulse() {
    final active = ref.read(appControllerProvider).activeCall?.isActive ?? false;
    if (active && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false)) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else if (_pulse.isAnimating) {
      _pulse.stop();
      _pulse.value = 0;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  Future<void> _endCall() async {
    if (_ending) return;
    setState(() => _ending = true);
    final result = await ref.read(appControllerProvider).hangupActive();
    if (!mounted) return;
    setState(() => _ending = false);
    if (!result.ok) {
      showTpSnack(context, result.message ?? '挂断未确认。', error: true);
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/client/devices');
    }
  }

  void _showKeypad() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0D2522),
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (context, setSheetState) {
            const keys = ['1', '2', '3', '4', '5', '6', '7', '8', '9', '*', '0', '#'];
            return SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TpText(
                      '通话键盘',
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontFamilyFallback: const ['NotoSansSC'],
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TpText(
                      _dtmf.isEmpty ? '拨号键盘输入会作为 DTMF 音发送' : _dtmf,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 20,
                        letterSpacing: 3,
                        color: Color(0xFF6FE8D3),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 16,
                      runSpacing: 12,
                      alignment: WrapAlignment.center,
                      children: [
                        for (final key in keys)
                          SizedBox(
                            width: 68,
                            height: 54,
                            child: OutlinedButton(
                              onPressed: () {
                                HapticFeedback.selectionClick();
                                final next = _dtmf.length >= 16 ? _dtmf : '$_dtmf$key';
                                setSheetState(() => _dtmf = next);
                                setState(() {});
                              },
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                backgroundColor: Colors.white.withValues(alpha: 0.06),
                                side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
                                padding: EdgeInsets.zero,
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                              ),
                              child: TpText(
                                key,
                                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final call = controller.activeCall;
    if (call == null) {
      return _EndedCallView(onClose: () => context.canPop() ? context.pop() : context.go('/client/devices'));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncPulse();
    });
    final device = controller.deviceById(call.hostId);
    final sim = device?.simById(call.profileId);
    final name = contactNameFor(call.address);
    final active = call.isActive;
    final status = switch (call.phase) {
      CallPhase.connecting => call.direction == CallDirection.incoming ? '正在建立加密语音…' : '正在准备加密语音…',
      CallPhase.ringing => '正在呼叫…',
      CallPhase.active => '通话中 · ${controller.formatDuration(call.elapsed(DateTime.now()))}',
      CallPhase.ending => '正在结束通话…',
    };
    final incomingCount = controller.incomingCalls.length;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF061A18),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [context.tp.callStart, const Color(0xFF082421), context.tp.callEnd],
            ),
          ),
          child: SafeArea(
            child: Stack(
              children: [
                Positioned(
                  top: 70,
                  left: -120,
                  right: -120,
                  child: Center(
                    child: Container(
                      width: 360,
                      height: 360,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: RadialGradient(
                          colors: [
                            const Color(0xFF2DB8A1).withValues(alpha: active ? 0.2 : 0.1),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: Row(
                        children: [
                          SoftIconButton(
                            icon: Icons.keyboard_arrow_down_rounded,
                            tooltip: '收起通话，返回应用',
                            onDark: true,
                            onPressed: () => context.canPop() ? context.pop() : context.go('/client/devices'),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.lock_outline_rounded, size: 13, color: Color(0xFF6FE8D3)),
                                SizedBox(width: 5),
                                TpText(
                                  '加密语音',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: Color(0xFFE4F8F3),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const Spacer(),
                          const SizedBox(width: 46),
                        ],
                      ),
                    ),
                    if (incomingCount > 0)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                        child: Material(
                          color: const Color(0xFFFFBD68).withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(16),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => context.push('/client/incoming'),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              child: Row(
                                children: [
                                  const Icon(Icons.ring_volume_outlined, size: 17, color: Color(0xFFFFC57E)),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: TpText(
                                      '另有 $incomingCount 通来电等待接听，当前通话不会被打断',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFFFFDEC0),
                                      ),
                                    ),
                                  ),
                                  const Icon(Icons.chevron_right_rounded, size: 18, color: Color(0xFFFFC57E)),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 520),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
                            child: Column(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.07),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      DeviceAvatar(hostId: call.hostId, size: 24, online: true, icon: Icons.smartphone_rounded),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: TpText(
                                          '${device?.alias ?? '备用机'} · ${sim?.label ?? 'SIM'} · ${sim?.tailLabel ?? '尾号未知'}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFFD5EEE8),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 28),
                                AnimatedBuilder(
                                  animation: _pulse,
                                  builder: (context, child) {
                                    final t = active ? _pulse.value : 0.0;
                                    return SizedBox(
                                      width: 190,
                                      height: 190,
                                      child: Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          Container(
                                            width: 182 + t * 8,
                                            height: 182 + t * 8,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              border: Border.all(
                                                color: const Color(0xFF64E8CF).withValues(alpha: 0.22 - t * 0.12),
                                                width: 1.2,
                                              ),
                                            ),
                                          ),
                                          Container(
                                            width: 150,
                                            height: 150,
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: Colors.white.withValues(alpha: 0.06),
                                              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                                            ),
                                            alignment: Alignment.center,
                                            child: child,
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                  child: ContactAvatar(
                                    address: call.address,
                                    size: 102,
                                    background: const Color(0xFFDDEFEA),
                                    foreground: const Color(0xFF0B4C43),
                                  ),
                                ),
                                const SizedBox(height: 22),
                                TpText(
                                  name,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontFamily: 'Manrope',
                                    fontFamilyFallback: ['NotoSansSC'],
                                    fontSize: 32,
                                    height: 1.18,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -0.8,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 7),
                                TpText(
                                  formatPhoneNumber(call.address),
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    letterSpacing: 0.4,
                                    color: Color(0xFF9BC8BE),
                                    fontFeatures: [FontFeature.tabularFigures()],
                                  ),
                                ),
                                const SizedBox(height: 14),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    if (!active)
                                      Padding(
                                        padding: const EdgeInsets.only(right: 8),
                                        child: SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: const Color(0xFF64E8CF),
                                            backgroundColor: Colors.white.withValues(alpha: 0.12),
                                          ),
                                        ),
                                      )
                                    else
                                      Container(
                                        width: 7,
                                        height: 7,
                                        margin: const EdgeInsets.only(right: 8),
                                        decoration: const BoxDecoration(
                                          color: Color(0xFF64E8CF),
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    TpText(
                                      status,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                        color: Color(0xFFCDE9E2),
                                        fontFeatures: [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 20),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.055),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        active ? Icons.verified_user_outlined : Icons.shield_outlined,
                                        size: 14,
                                        color: const Color(0xFF7DD9C8),
                                      ),
                                      const SizedBox(width: 6),
                                      Flexible(
                                        child: TpText(
                                          '${call.mediaPath} · 上行${call.audioGateOpen ? '已打开' : '静音中'}',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontFamily: 'JetBrainsMono',
                                            fontFamilyFallback: ['NotoSansSC'],
                                            fontSize: 10.2,
                                            height: 1.45,
                                            color: Color(0xFF96C8BE),
                                          ),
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
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 14),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                                children: [
                                  _CallControl(
                                    icon: call.muted ? Icons.mic_off_rounded : Icons.mic_none_rounded,
                                    label: call.muted ? '已静音' : '静音',
                                    active: call.muted,
                                    onTap: () => controller.setMuted(!call.muted),
                                  ),
                                  _CallControl(
                                    icon: call.audioRoute == AudioRoute.speaker
                                        ? Icons.volume_up_rounded
                                        : Icons.hearing_rounded,
                                    label: call.audioRoute == AudioRoute.speaker ? '免提' : '听筒',
                                    active: call.audioRoute == AudioRoute.speaker,
                                    onTap: controller.toggleSpeaker,
                                  ),
                                  _CallControl(
                                    icon: Icons.dialpad_rounded,
                                    label: '键盘',
                                    active: _dtmf.isNotEmpty,
                                    onTap: _showKeypad,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 24),
                              Semantics(
                                button: true,
                                     label: tr('挂断通话'),
                                child: Material(
                                  color: const Color(0xFFE85555),
                                  shape: const CircleBorder(),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    key: const ValueKey('end-call-button'),
                                    onTap: _ending || call.phase == CallPhase.ending ? null : _endCall,
                                    child: SizedBox(
                                      width: 72,
                                      height: 72,
                                      child: _ending || call.phase == CallPhase.ending
                                          ? const Padding(
                                              padding: EdgeInsets.all(23),
                                              child: CircularProgressIndicator(strokeWidth: 2.4, color: Colors.white),
                                            )
                                          : const Icon(Icons.call_end_rounded, size: 30, color: Colors.white),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(height: 10),
                              const TpText(
                                '挂断',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFFAAD2CA),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.lock_outline_rounded, size: 12, color: Colors.white.withValues(alpha: 0.36)),
                          const SizedBox(width: 5),
                          TpText(
                            '音频不落盘 · 空闲时关闭媒体资源',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: Colors.white.withValues(alpha: 0.42),
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CallControl extends StatelessWidget {
  const _CallControl({
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      toggled: active,
      label: label,
      child: Column(
        children: [
          Material(
            color: active ? const Color(0xFF64E8CF) : Colors.white.withValues(alpha: 0.09),
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              child: SizedBox(
                width: 62,
                height: 62,
                child: Icon(icon, size: 24, color: active ? const Color(0xFF062B25) : Colors.white),
              ),
            ),
          ),
          const SizedBox(height: 8),
          TpText(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: active ? const Color(0xFF7DF0DC) : const Color(0xFFC4E1DA),
            ),
          ),
        ],
      ),
    );
  }
}

class _EndedCallView extends StatelessWidget {
  const _EndedCallView({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF061A18),
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 84,
                    height: 84,
                    decoration: BoxDecoration(
                      color: const Color(0xFF64E8CF).withValues(alpha: 0.12),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(Icons.call_end_rounded, size: 34, color: Color(0xFF64E8CF)),
                  ),
                  const SizedBox(height: 22),
                  const TpText(
                    '通话已结束',
                    style: TextStyle(
                      fontFamily: 'Manrope',
                      fontFamilyFallback: ['NotoSansSC'],
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const TpText(
                    '音频焦点、媒体资源与上行采集均已释放。\n记录已写入通话历史。',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, height: 1.65, color: Color(0xFF9BC5BC)),
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: onClose,
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF64E8CF),
                      foregroundColor: const Color(0xFF062A24),
                    ),
                    icon: const Icon(Icons.arrow_back_rounded, size: 18),
                    label: const TpText('返回应用'),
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
