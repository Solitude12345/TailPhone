import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'devices_page.dart';

class IncomingPage extends ConsumerStatefulWidget {
  const IncomingPage({super.key});

  @override
  ConsumerState<IncomingPage> createState() => _IncomingPageState();
}

class _IncomingPageState extends ConsumerState<IncomingPage> {
  String? _busyKey;

  Future<void> _accept(IncomingCall call) async {
    if (_busyKey != null) return;
    final controller = ref.read(appControllerProvider);
    var replace = false;
    final current = controller.activeCall;
    if (current != null) {
      final currentDevice = controller.deviceById(current.hostId);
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
            title: TpText('结束${currentDevice?.alias ?? '当前设备'}的通话并接听？'),
            content: TpText(
              '先确认 ${contactNameFor(current.address)} 的通话结束，再核对 ${contactNameFor(call.address)} 仍在响铃，随后建立新会话。'
              '任一步结果不确定时不会强行切换。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const TpText('保持当前通话'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const TpText('结束并接听'),
              ),
            ],
          );
        },
      );
      if (confirmed != true) return;
      replace = true;
    }
    if (!mounted) return;
    final callKey = '${call.hostId}:${call.callId}';
    setState(() => _busyKey = callKey);
    final CallActionResult result = replace
        ? await controller.replaceActiveWithIncoming(call.hostId, call.callId)
        : await controller.acceptCall(call.hostId, call.callId);
    if (!mounted) return;
    setState(() => _busyKey = null);
    if (result.ok) {
      context.pushReplacement('/client/call');
    } else {
      showTpSnack(context, result.message ?? '无法接听这通来电。', error: true);
    }
  }

  Future<void> _decline(IncomingCall call) async {
    if (_busyKey != null) return;
    final callKey = '${call.hostId}:${call.callId}';
    setState(() => _busyKey = callKey);
    final result = await ref.read(appControllerProvider).declineCall(call.hostId, call.callId);
    if (!mounted) return;
    setState(() => _busyKey = null);
    if (!mounted) return;
    if (!result.ok) {
      showTpSnack(context, result.message ?? '拒接失败。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final calls = controller.incomingCalls;
    final c = context.tp;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF061A18),
        body: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [c.callStart, const Color(0xFF071C19), c.callEnd],
            ),
          ),
          child: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                      child: Row(
                        children: [
                          SoftIconButton(
                            icon: Icons.arrow_back_rounded,
                            tooltip: '返回',
                            onDark: true,
                            onPressed: () => context.canPop() ? context.pop() : context.go('/client/devices'),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const TpText(
                                  '来电',
                                  style: TextStyle(
                                    fontFamily: 'Manrope',
                                    fontFamilyFallback: ['NotoSansSC'],
                                    fontSize: 22,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                TpText(
                                  controller.activeCall == null ? '所有在线备用机并行上报，每通独立处理' : '当前通话继续保留，选择另一通前需先确认',
                                  style: const TextStyle(fontSize: 11.5, color: Color(0xFF9AC6BC)),
                                ),
                              ],
                            ),
                          ),
                          TpBadge(
                            calls.isEmpty ? '无待接' : '${calls.length} 路待接',
                            tone: TpBadgeTone.onDark,
                            icon: Icons.ring_volume_outlined,
                            dense: true,
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: calls.isEmpty
                          ? _NoIncoming(onBack: () => context.canPop() ? context.pop() : context.go('/client/devices'))
                          : ListView(
                              padding: const EdgeInsets.fromLTRB(18, 24, 18, 28),
                              children: [
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 4),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      TpText(
                                        '谁在找你？',
                                        style: TextStyle(
                                          fontFamily: 'Manrope',
                                          fontFamilyFallback: ['NotoSansSC'],
                                          fontSize: 29,
                                          height: 1.2,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.6,
                                          color: Colors.white,
                                        ),
                                      ),
                                      SizedBox(height: 7),
                                      TpText(
                                        '只播放一份铃声，只接通一路双向语音。其余来电会继续保留，直到处理或自行挂断。',
                                        style: TextStyle(fontSize: 13, height: 1.6, color: Color(0xFFA4CBC2)),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 20),
                                for (final call in calls)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 12),
                                    child: _IncomingFullCard(
                                      key: ValueKey('full-incoming-${call.hostId}-${call.callId}'),
                                      call: call,
                                      controller: controller,
                                      busy: _busyKey == '${call.hostId}:${call.callId}',
                                      disabled: _busyKey != null,
                                      hasActiveCall: controller.activeCall != null,
                                      onAccept: () => _accept(call),
                                      onDecline: () => _decline(call),
                                    ),
                                  ),
                              ],
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: TpText(
                        '来电只显示内部标识与通话信息 · 不向锁屏通知输出验证码',
                        style: TextStyle(fontSize: 10.5, color: Colors.white.withValues(alpha: 0.4)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _IncomingFullCard extends StatefulWidget {
  const _IncomingFullCard({
    super.key,
    required this.call,
    required this.controller,
    required this.busy,
    required this.disabled,
    required this.hasActiveCall,
    required this.onAccept,
    required this.onDecline,
  });

  final IncomingCall call;
  final TailPhoneController controller;
  final bool busy;
  final bool disabled;
  final bool hasActiveCall;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  State<_IncomingFullCard> createState() => _IncomingFullCardState();
}

class _IncomingFullCardState extends State<_IncomingFullCard> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final device = widget.controller.deviceById(call.hostId);
    final sim = device?.simById(call.profileId);
    final waited = DateTime.now().difference(call.receivedAt);
    final waitText = waited.isNegative ? '00:00' : widget.controller.formatDuration(waited);
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Colors.white.withValues(alpha: 0.11), Colors.white.withValues(alpha: 0.055)],
        ),
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: const Color(0xFF64E8CF).withValues(alpha: 0.26)),
        boxShadow: [
          BoxShadow(color: const Color(0xFF18B79D).withValues(alpha: 0.12), blurRadius: 30, offset: const Offset(0, 12)),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              DeviceAvatar(hostId: call.hostId, size: 36, online: true, icon: Icons.smartphone_rounded),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText(
                      '${device?.alias ?? '备用机'} · ${sim?.label ?? 'SIM'} · ${sim?.tailLabel ?? '尾号未知'}',
                      style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.white),
                    ),
                    const SizedBox(height: 2),
                    TpText(
                      '${sim?.carrier ?? ''} · 响铃 $waitText',
                      style: const TextStyle(fontSize: 11.5, color: Color(0xFFA5CDC4)),
                    ),
                  ],
                ),
              ),
              const TpBadge('正在来电', tone: TpBadgeTone.accent, icon: Icons.ring_volume_rounded, dense: true),
            ],
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              ContactAvatar(
                address: call.address,
                size: 60,
                background: const Color(0xFFE3F1EC),
                foreground: const Color(0xFF0B4C43),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText(
                      contactNameFor(call.address),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'Manrope',
                        fontFamilyFallback: ['NotoSansSC'],
                        fontSize: 24,
                        height: 1.2,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 4),
                    TpText(
                      formatPhoneNumber(call.address),
                      style: const TextStyle(
                        fontSize: 13.5,
                        color: Color(0xFFA8CFC6),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (widget.hasActiveCall) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFFFFBD68).withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(11),
              ),
              child: const Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline_rounded, size: 14, color: Color(0xFFFFC57E)),
                  SizedBox(width: 6),
                  Expanded(
                    child: TpText(
                      '接听这通来电需要先结束当前通话；可以只拒接，不打断正在使用的音频。',
                      style: TextStyle(fontSize: 11.5, height: 1.5, color: Color(0xFFFFD8B0)),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: widget.disabled ? null : widget.onDecline,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFFFA8A8),
                    backgroundColor: const Color(0xFFE85555).withValues(alpha: 0.12),
                    side: BorderSide(color: const Color(0xFFFF8585).withValues(alpha: 0.25)),
                    minimumSize: const Size(0, 50),
                  ),
                  icon: const Icon(Icons.call_end_rounded, size: 18),
                  label: const TpText('拒接'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                flex: 2,
                child: FilledButton.icon(
                  key: ValueKey('full-accept-${call.hostId}-${call.callId}'),
                  onPressed: widget.disabled ? null : widget.onAccept,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF64E8CF),
                    foregroundColor: const Color(0xFF062A24),
                    minimumSize: const Size(0, 50),
                  ),
                  icon: widget.busy
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: cOnPrimary(context)),
                        )
                      : const Icon(Icons.phone_in_talk_rounded, size: 18),
                  label: TpText(widget.hasActiveCall ? '结束当前并接听' : '接听来电'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Color cOnPrimary(BuildContext context) => const Color(0xFF062A24);
}

class _NoIncoming extends StatelessWidget {
  const _NoIncoming({required this.onBack});

  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 82,
              height: 82,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: const Icon(Icons.phone_missed_outlined, size: 34, color: Color(0xFF9BC8BE)),
            ),
            const SizedBox(height: 20),
            const TpText(
              '来电已结束',
              style: TextStyle(
                fontFamily: 'Manrope',
                fontFamilyFallback: ['NotoSansSC'],
                fontSize: 24,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
            const SizedBox(height: 8),
            const TpText(
              '这通电话已挂断、被拒接或超时。\n旧通知上的接听按钮不会再作用于下一通来电。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13.5, height: 1.65, color: Color(0xFF9BC5BC)),
            ),
            const SizedBox(height: 22),
            FilledButton(
              onPressed: onBack,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF64E8CF),
                foregroundColor: const Color(0xFF062A24),
              ),
              child: const TpText('返回应用'),
            ),
          ],
        ),
      ),
    );
  }
}
