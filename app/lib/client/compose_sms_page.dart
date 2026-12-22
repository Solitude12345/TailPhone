import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../domain/seed.dart';
import '../shared/components.dart';
import '../shared/route_picker.dart';
import '../theme/app_theme.dart';

class ComposeSmsPage extends ConsumerStatefulWidget {
  const ComposeSmsPage({super.key});

  @override
  ConsumerState<ComposeSmsPage> createState() => _ComposeSmsPageState();
}

class _ComposeSmsPageState extends ConsumerState<ComposeSmsPage> {
  late final TextEditingController _to;
  late final TextEditingController _body;
  final FocusNode _bodyFocus = FocusNode();
  bool _suppressListener = false;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    final draft = ref.read(appControllerProvider).composeDraft;
    _to = TextEditingController(text: draft?.address ?? '');
    _body = TextEditingController(text: draft?.body ?? '');
    _to.addListener(_saveDraft);
    _body.addListener(_saveDraft);
  }

  @override
  void dispose() {
    _to.removeListener(_saveDraft);
    _body.removeListener(_saveDraft);
    _to.dispose();
    _body.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  void _saveDraft() {
    if (_suppressListener) return;
    final controller = ref.read(appControllerProvider);
    final existing = controller.composeDraft;
    controller.saveDraft(
      draftId: DraftMessage.composeDraftId,
      hostId: existing?.hostId,
      profileId: existing?.profileId,
      address: _to.text.trim(),
      body: _body.text,
    );
  }

  Future<void> _pickRoute() async {
    final controller = ref.read(appControllerProvider);
    final draft = controller.composeDraft;
    final choice = await showRoutePicker(
      context,
      controller,
      forCall: false,
      selectedHostId: draft?.hostId,
      selectedProfileId: draft?.profileId,
      title: '选择发信线路',
      subtitle: '选定后固定在草稿里；切换设备页、收到其他短信或接听电话都不会更改它',
    );
    if (choice == null || !mounted) return;
    controller.saveDraft(
      draftId: DraftMessage.composeDraftId,
      hostId: choice.hostId,
      profileId: choice.profileId,
      address: _to.text.trim(),
      body: _body.text,
    );
  }

  Future<void> _send() async {
    if (_sending) return;
    final controller = ref.read(appControllerProvider);
    final draft = controller.composeDraft;
    if (draft == null || draft.hostId == null || draft.profileId == null) {
      showTpSnack(context, '请先选择“设备 + SIM”发信线路。', error: true);
      return;
    }
    if (_to.text.trim().isEmpty) {
      showTpSnack(context, '请输入收件人号码。', error: true);
      return;
    }
    if (_body.text.trim().isEmpty) {
      showTpSnack(context, '请输入短信内容。', error: true);
      return;
    }
    final routeLabel = controller.routeLabel(draft.hostId, draft.profileId);
    FocusScope.of(context).unfocus();
    setState(() => _sending = true);
    final result = await controller.sendDraft(DraftMessage.composeDraftId);
    if (!mounted) return;
    setState(() => _sending = false);
    if (!result.ok) {
      showTpSnack(context, result.message ?? '短信未提交，草稿已保留。', error: true);
      return;
    }
    _suppressListener = true;
    _to.clear();
    _body.clear();
    _suppressListener = false;
    controller.discardDraft(DraftMessage.composeDraftId);
    showTpSnack(context, '已提交到 $routeLabel，正在等待运营商回执。');
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/client/inbox');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final draft = controller.composeDraft;
    final hostId = draft?.hostId;
    final profileId = draft?.profileId;
    final hasRoute = hostId != null && profileId != null;
    final routeReady = hasRoute && controller.routeReadyForSms(hostId, profileId);
    final routeProblem = hasRoute && !routeReady ? controller.routeBlockReason(hostId, profileId) : null;
    final recipient = _to.text.trim();
    final contact = kContacts[recipient];
    final validRecipient = RegExp(r'^\+?[0-9]{3,20}$').hasMatch(recipient);
    final hasBody = _body.text.trim().isNotEmpty;
    final canSend = hasRoute && routeReady && validRecipient && hasBody && !_sending;
    final device = hostId != null ? controller.deviceById(hostId) : null;
    final sim = (device != null && profileId != null) ? device.simById(profileId) : null;

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            TpPageHeader(
              title: '新建短信',
              eyebrow: 'NEW MESSAGE',
              subtitle: '先固定发信线路，再写下内容',
              onBack: () => context.canPop() ? context.pop() : context.go('/client/inbox'),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 620),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText('发信线路', style: context.texts.labelLarge?.copyWith(fontSize: 13)),
                        const SizedBox(height: 8),
                        if (!hasRoute)
                          Material(
                            color: c.surface,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(20),
                              side: BorderSide(color: c.border),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const ValueKey('compose-route-picker'),
                              onTap: _pickRoute,
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Row(
                                  children: [
                                    Container(
                                      width: 42,
                                      height: 42,
                                      decoration: BoxDecoration(
                                        color: c.primarySoft,
                                        borderRadius: BorderRadius.circular(13),
                                      ),
                                      child: Icon(Icons.sim_card_outlined, size: 21, color: c.primary),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          TpText('选择设备与 SIM', style: context.texts.titleSmall),
                                          const SizedBox(height: 2),
                                          TpText(
                                            '不同设备的号码分开显示，不会悄悄改用默认卡',
                                            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 12),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      width: 34,
                                      height: 34,
                                      decoration: BoxDecoration(color: c.primarySoft, shape: BoxShape.circle),
                                      child: Icon(Icons.add_rounded, size: 19, color: c.primary),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          )
                        else
                          TpCard(
                            key: const ValueKey('compose-route-picker'),
                            onTap: _pickRoute,
                            padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
                            radius: 20,
                            borderColor: routeReady ? c.border : c.warning.withValues(alpha: 0.45),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    DeviceAvatar(
                                      hostId: hostId,
                                      size: 42,
                                      online: device?.reachable ?? false,
                                    ),
                                    const SizedBox(width: 11),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          TpText(
                                            controller.routeLabel(hostId, profileId),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: context.texts.titleSmall?.copyWith(fontSize: 14),
                                          ),
                                          const SizedBox(height: 3),
                                          TpText(
                                            sim != null
                                                ? '${sim.carrier} · ${sim.number} · ${sim.label}'
                                                : '原号码不可用',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 11.8),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    TpBadge(
                                      routeReady ? '固定在草稿' : '不可用',
                                      tone: routeReady ? TpBadgeTone.primary : TpBadgeTone.warning,
                                      dense: true,
                                    ),
                                    const SizedBox(width: 5),
                                    Icon(Icons.swap_horiz_rounded, size: 18, color: c.inkMuted),
                                  ],
                                ),
                                if (routeProblem != null) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                    decoration: BoxDecoration(
                                      color: c.warningSoft,
                                      borderRadius: BorderRadius.circular(11),
                                    ),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Icon(Icons.info_outline_rounded, size: 14, color: c.warning),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: TpText(
                                            '$routeProblem 草稿会保留，必须由你重新选择线路。',
                                            style: context.texts.bodySmall?.copyWith(
                                              color: c.warning,
                                              fontSize: 11.8,
                                              height: 1.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 20),
                        TpText('收件人', style: context.texts.labelLarge?.copyWith(fontSize: 13)),
                        const SizedBox(height: 8),
                        TextField(
                          key: const ValueKey('compose-to-field'),
                          controller: _to,
                          keyboardType: TextInputType.phone,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) => _bodyFocus.requestFocus(),
                          maxLength: 24,
                          decoration: InputDecoration(
                            hintText: tr('手机号码或服务短号'),
                            prefixIcon: Icon(Icons.person_outline_rounded, size: 20, color: c.inkMuted),
                            counterText: '',
                            suffixIcon: recipient.isEmpty
                                ? null
                                : (validRecipient
                                    ? Icon(Icons.check_circle_rounded, size: 19, color: c.success)
                                    : Padding(
                                        padding: const EdgeInsets.only(right: 14),
                                        child: Center(
                                          widthFactor: 1,
                                          child: TpText(
                                            '号码格式',
                                            style: context.texts.labelSmall?.copyWith(color: c.warning, fontSize: 11),
                                          ),
                                        ),
                                      )),
                          ),
                        ),
                        if (contact != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              ContactAvatar(address: recipient, size: 24),
                              const SizedBox(width: 7),
                              TpText(
                                '将发送给联系人 $contact',
                                style: context.texts.bodySmall?.copyWith(color: c.primary, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            TpText('短信内容', style: context.texts.labelLarge?.copyWith(fontSize: 13)),
                            const Spacer(),
                            TpText(
                              '${_body.text.length} / 2000',
                              style: context.texts.bodySmall?.copyWith(
                                color: c.inkFaint,
                                fontFamily: 'JetBrainsMono',
                                fontSize: 10.5,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          key: const ValueKey('compose-body-field'),
                          controller: _body,
                          focusNode: _bodyFocus,
                          minLines: 5,
                          maxLines: 9,
                          maxLength: 2000,
                          keyboardType: TextInputType.multiline,
                          textCapitalization: TextCapitalization.sentences,
                          decoration: InputDecoration(
                            hintText: tr('在这里输入短信内容…'),
                            alignLabelWithHint: true,
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.all(13),
                          decoration: BoxDecoration(
                            color: c.surfaceRaised,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: c.border.withValues(alpha: 0.8)),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.receipt_long_outlined, size: 17, color: c.inkMuted),
                              const SizedBox(width: 9),
                              Expanded(
                                child: TpText(
                                  '发送后先显示“已提交”，取得运营商回执后才显示“已送达”。'
                                  '结果未知时不会自动重发或改用其他设备。',
                                  style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55, fontSize: 12),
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
            Container(
              decoration: BoxDecoration(
                color: c.surface,
                border: Border(top: BorderSide(color: c.border)),
                boxShadow: [BoxShadow(color: c.shadow, blurRadius: 18, offset: const Offset(0, -5))],
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 620),
                      child: SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          key: const ValueKey('compose-send-button'),
                          onPressed: canSend ? _send : null,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(56),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                          ),
                          icon: _sending
                              ? SizedBox(
                                  width: 17,
                                  height: 17,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: c.onPrimary),
                                )
                              : const Icon(Icons.send_rounded, size: 18),
                          label: TpText(
                            _sending
                                ? '正在提交…'
                                : (!hasRoute
                                    ? '选择线路后发送'
                                    : (!routeReady
                                        ? '线路不可用 · 请重新选择'
                                        : '通过 ${controller.routeLabel(hostId, profileId)} 发送')),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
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
