import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../shared/components.dart';
import '../shared/route_picker.dart';
import '../theme/app_theme.dart';

class DialerPage extends ConsumerStatefulWidget {
  const DialerPage({super.key});

  @override
  ConsumerState<DialerPage> createState() => _DialerPageState();
}

class _DialerPageState extends ConsumerState<DialerPage> {
  final TextEditingController _number = TextEditingController();
  String? _hostId;
  String? _profileId;
  String? _error;
  bool _dialing = false;

  static const _keys = [
    (digit: '1', sub: ''),
    (digit: '2', sub: 'ABC'),
    (digit: '3', sub: 'DEF'),
    (digit: '4', sub: 'GHI'),
    (digit: '5', sub: 'JKL'),
    (digit: '6', sub: 'MNO'),
    (digit: '7', sub: 'PQRS'),
    (digit: '8', sub: 'TUV'),
    (digit: '9', sub: 'WXYZ'),
    (digit: '*', sub: ''),
    (digit: '0', sub: '+'),
    (digit: '#', sub: ''),
  ];

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _append(String digit) {
    if (_number.text.length >= 24 || _dialing) return;
    HapticFeedback.selectionClick();
    final text = _number.text + digit;
    _number.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    setState(() => _error = null);
  }

  void _backspace() {
    if (_number.text.isEmpty || _dialing) return;
    final text = _number.text.substring(0, _number.text.length - 1);
    _number.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
    setState(() => _error = null);
  }

  List<TailPhoneDevice> _eligible(TailPhoneController controller) {
    return controller.devices.where((device) {
      if (!device.reachable) return false;
      if (!device.permissions.contains(PermissionScope.dial) ||
          !device.permissions.contains(PermissionScope.callAudio)) {
        return false;
      }
      return device.activeSims.any((sim) => sim.enabled);
    }).toList(growable: false);
  }

  Future<void> _pickRoute(TailPhoneController controller) async {
    final choice = await showRoutePicker(
      context,
      controller,
      forCall: true,
      selectedHostId: _hostId,
      selectedProfileId: _profileId,
      title: '选择呼出线路',
      subtitle: '将使用所选备用机与活动 SIM 原卡拨出，不会自动换卡',
    );
    if (choice == null || !mounted) return;
    setState(() {
      _hostId = choice.hostId;
      _profileId = choice.profileId;
      _error = null;
    });
  }

  Future<void> _placeCall({
    required TailPhoneController controller,
    required String? hostId,
    required String? profileId,
  }) async {
    if (_dialing) return;
    if (controller.activeCall != null) {
      showTpSnack(context, '正在通话中。请先结束当前通话再拨打下一通。', error: true);
      return;
    }
    if (hostId == null || profileId == null) {
      setState(() => _error = '请先选择呼出线路。');
      return;
    }
    final number = _number.text.trim();
    if (!RegExp(r'^\+?[0-9\s\-()]{3,24}$').hasMatch(number)) {
      setState(() => _error = '请输入 3–20 位有效电话号码。');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _dialing = true;
      _error = null;
    });
    final result = await controller.dial(hostId: hostId, profileId: profileId, number: number);
    if (!mounted) return;
    setState(() => _dialing = false);
    if (result.ok) {
      context.push('/client/call');
    } else {
      setState(() => _error = result.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final eligible = _eligible(controller);
    TailPhoneDevice? device;
    SimProfile? sim;
    if (_hostId != null) {
      final selected = controller.deviceById(_hostId!);
      if (selected != null && eligible.any((d) => d.hostId == selected.hostId)) {
        device = selected;
        sim = selected.simById(_profileId ?? '') ?? selected.activeSims.firstOrNull;
      }
    }
    if (device == null && eligible.isNotEmpty) {
      device = eligible.first;
      sim = device.activeSims.firstOrNull;
    }
    final hostId = device?.hostId;
    final profileId = sim?.id;
    final text = _number.text.trim();
    final numberFontSize = text.length > 12
        ? 23.0
        : (text.length > 9 ? 26.0 : 31.0);
    final contact = kContacts[text];
    final callBusy = controller.activeCall != null;
    final canCall = device != null &&
        sim != null &&
        controller.routeReadyForCall(hostId, profileId) &&
        text.isNotEmpty &&
        !_dialing &&
        !callBusy;

    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 130),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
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
                        TpText('拨号', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '通过备用机的原卡拨出，接通前保持上行静音',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const TpBadge('DTLS-SRTP', tone: TpBadgeTone.primary, icon: Icons.lock_outline_rounded, dense: true),
                ],
              ),
              const SizedBox(height: 14),
              if (eligible.isEmpty)
                TpEmptyState(
                  icon: Icons.dialpad_rounded,
                  title: '没有可拨号的线路',
                  message: '需要至少一台在线的备用机、一个活动 SIM，以及拨号与通话语音授权。',
                  actionLabel: '返回设备',
                  onAction: () => context.go('/client/devices'),
                  compact: true,
                )
              else ...[
                _RouteCard(
                  device: device!,
                  sim: sim!,
                  onTap: () => _pickRoute(controller),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: _error != null ? c.danger.withValues(alpha: 0.5) : c.border),
                    boxShadow: [BoxShadow(color: c.shadow, blurRadius: 20, offset: const Offset(0, 8))],
                  ),
                  child: Column(
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          const SizedBox(width: 40),
                          Expanded(
                            child: TextField(
                              key: const ValueKey('dial-number-field'),
                              controller: _number,
                              textAlign: TextAlign.center,
                              keyboardType: TextInputType.phone,
                              textInputAction: TextInputAction.done,
                              autofocus: false,
                              maxLength: 24,
                              onChanged: (_) => setState(() => _error = null),
                              onSubmitted: (_) => _placeCall(
                                controller: controller,
                                hostId: hostId,
                                profileId: profileId,
                              ),
                              style: TextStyle(
                                fontFamily: 'Manrope',
                                fontSize: numberFontSize,
                                height: 1.25,
                                fontWeight: FontWeight.w700,
                                letterSpacing: text.length > 12 ? 0.3 : 0.7,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                              decoration: InputDecoration(
                                hintText: tr('输入电话号码'),
                                hintStyle: TextStyle(
                                  fontFamily: 'Manrope',
                                  fontFamilyFallback: const ['NotoSansSC'],
                                  fontSize: 22,
                                  fontWeight: FontWeight.w600,
                                  color: c.inkFaint,
                                  letterSpacing: 0,
                                ),
                                counterText: '',
                                filled: false,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 0),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                              ),
                            ),
                          ),
                          SizedBox(
                            width: 40,
                            child: _number.text.isNotEmpty
                                ? IconButton(
                                    onPressed: _backspace,
                                    tooltip: tr('删除一位'),
                                    icon: Icon(Icons.backspace_outlined, size: 20, color: c.inkMuted),
                                  )
                                : null,
                          ),
                        ],
                      ),
                      AnimatedSwitcher(
                        duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 180),
                        child: _error != null
                            ? Padding(
                                key: ValueKey(_error),
                                padding: const EdgeInsets.only(top: 4, bottom: 2, left: 8, right: 8),
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.error_outline_rounded, size: 14, color: c.danger),
                                    const SizedBox(width: 5),
                                    Flexible(
                                      child: TpText(
                                        _error!,
                                        textAlign: TextAlign.center,
                                        style: context.texts.bodySmall?.copyWith(color: c.danger, fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : TpText(
                                key: ValueKey(text.isEmpty ? 'empty' : (contact ?? 'number')),
                                text.isEmpty
                                    ? '主控同一时间只保留一路双向语音'
                                    : (contact != null
                                        ? '$contact · ${formatDialNumber(text)}'
                                        : (callBusy ? '当前有通话进行中，结束通话后才能拨打' : '将通过 ${device.alias} 的 ${sim.label} 拨出')),
                                style: context.texts.bodySmall?.copyWith(
                                  color: contact != null ? c.primary : c.inkMuted,
                                  fontSize: 12.5,
                                  fontWeight: contact != null ? FontWeight.w700 : FontWeight.w400,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                _DialPad(keys: _keys, onTap: _append),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('dial-call-button'),
                    onPressed: canCall
                        ? () => _placeCall(controller: controller, hostId: hostId, profileId: profileId)
                        : null,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(56),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                      backgroundColor: c.primary,
                      textStyle: context.texts.labelLarge?.copyWith(fontSize: 15.5, fontWeight: FontWeight.w800),
                    ),
                    icon: _dialing
                        ? SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: c.onPrimary),
                          )
                        : Icon(callBusy ? Icons.phone_in_talk_rounded : Icons.call_rounded, size: 20),
                    label: TpText(
                      _dialing
                          ? '正在准备加密语音…'
                          : (callBusy ? '通话进行中' : '拨出电话${contact != null ? ' · $contact' : ''}'),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.shield_outlined, size: 14, color: c.inkFaint),
                    const SizedBox(width: 6),
                    Flexible(
                      child: TpText(
                        '先验证媒体就绪，再提交拨号；不会把网络 JSON 直接交给电话桥。',
                        textAlign: TextAlign.center,
                        style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteCard extends StatelessWidget {
  const _RouteCard({required this.device, required this.sim, required this.onTap});

  final TailPhoneDevice device;
  final SimProfile sim;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Material(
      color: c.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: c.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('dial-route-picker'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              DeviceAvatar(hostId: device.hostId, size: 42, online: true),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText('呼出线路 · 点击更换', style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5)),
                    const SizedBox(height: 2),
                    TpText(
                      '${device.alias} · ${sim.label} · ${sim.tailLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: context.texts.titleSmall?.copyWith(fontSize: 14),
                    ),
                    const SizedBox(height: 2),
                    TpText(
                      '${sim.carrier} · ${sim.networkType} · ${device.quality.label}',
                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(color: c.primarySoft, shape: BoxShape.circle),
                child: Icon(Icons.swap_horiz_rounded, size: 18, color: c.primary),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DialPad extends StatelessWidget {
  const _DialPad({required this.keys, required this.onTap});

  final List<({String digit, String sub})> keys;
  final ValueChanged<String> onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        for (var row = 0; row < 4; row++)
          Padding(
            padding: EdgeInsets.only(bottom: row == 3 ? 0 : 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                for (var col = 0; col < 3; col++)
                  _DialKey(
                    digit: keys[row * 3 + col].digit,
                    sub: keys[row * 3 + col].sub,
                    onTap: () => onTap(keys[row * 3 + col].digit),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _DialKey extends StatelessWidget {
  const _DialKey({required this.digit, required this.sub, required this.onTap});

  final String digit;
  final String sub;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Semantics(
      button: true,
      label: tr('数字 $digit${sub.isNotEmpty ? '，$sub' : ''}'),
      child: Material(
        color: c.surface,
        shape: CircleBorder(side: BorderSide(color: c.border)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey('dial-key-$digit'),
          onTap: onTap,
          child: Container(
            width: 64,
            height: 64,
            alignment: Alignment.center,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TpText(
                  digit,
                  style: TextStyle(
                    fontFamily: 'Manrope',
                    fontSize: 25,
                    height: 1.05,
                    fontWeight: FontWeight.w700,
                    color: c.ink,
                  ),
                ),
                if (sub.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: TpText(
                      sub,
                      style: TextStyle(
                        fontFamily: 'Manrope',
                        fontSize: 8.5,
                        height: 1,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.1,
                        color: c.inkMuted,
                      ),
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

String formatDialNumber(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[\s\-()]'), '');
  if (cleaned.startsWith('+86') && cleaned.length == 14) {
    return '${cleaned.substring(0, 3)} ${cleaned.substring(3, 6)} ${cleaned.substring(6, 10)} ${cleaned.substring(10)}';
  }
  return raw;
}
