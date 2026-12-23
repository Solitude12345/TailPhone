import 'package:material_ui/material_ui.dart';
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
import 'devices_page.dart';

class ConversationPage extends ConsumerStatefulWidget {
  const ConversationPage({super.key, required this.conversation});

  final ConversationKey conversation;

  @override
  ConsumerState<ConversationPage> createState() => _ConversationPageState();
}

class _ConversationPageState extends ConsumerState<ConversationPage> {
  late final TextEditingController _input;
  final ScrollController _scroll = ScrollController();
  bool _sending = false;
  bool _draftListenerActive = true;

  ConversationKey get _key => widget.conversation;

  @override
  void initState() {
    super.initState();
    final controller = ref.read(appControllerProvider);
    _input = TextEditingController(text: controller.threadDraft(_key)?.body ?? '');
    _input.addListener(_onInputChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      controller.markThreadRead(_key);
      _jumpToBottom();
    });
  }

  @override
  void dispose() {
    _input.removeListener(_onInputChanged);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onInputChanged() {
    if (!_draftListenerActive) return;
    final controller = ref.read(appControllerProvider);
    final existing = controller.threadDraft(_key);
    controller.saveDraft(
      draftId: DraftMessage.threadDraftId(_key),
      hostId: existing?.hostId ?? _key.hostId,
      profileId: existing?.profileId ?? _key.profileId,
      address: _key.address,
      body: _input.text,
    );
  }

  void _jumpToBottom({bool animate = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = _scroll.position.maxScrollExtent;
      if (animate && !context.reduceMotion) {
        _scroll.animateTo(
          target,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _scroll.jumpTo(target);
      }
    });
  }

  Future<void> _pickRoute(TailPhoneController controller) async {
    final draft = controller.threadDraft(_key);
    final choice = await showRoutePicker(
      context,
      controller,
      forCall: false,
      selectedHostId: draft?.hostId ?? _key.hostId,
      selectedProfileId: draft?.profileId ?? _key.profileId,
      title: '选择回复线路',
      subtitle: '默认沿用原机原卡。改选后会通过新线路新建会话，草稿内容保留。',
    );
    if (choice == null || !mounted) return;
    controller.saveDraft(
      draftId: DraftMessage.threadDraftId(_key),
      hostId: choice.hostId,
      profileId: choice.profileId,
      address: _key.address,
      body: _input.text,
    );
  }

  Future<void> _send(TailPhoneController controller) async {
    if (_sending) return;
    final draftId = DraftMessage.threadDraftId(_key);
    final existing = controller.threadDraft(_key);
    final hostId = existing?.hostId ?? _key.hostId;
    final profileId = existing?.profileId ?? _key.profileId;
    if (_input.text.trim().isEmpty) {
      showTpSnack(context, '请输入短信内容。', error: true);
      return;
    }
    controller.saveDraft(
      draftId: draftId,
      hostId: hostId,
      profileId: profileId,
      address: _key.address,
      body: _input.text,
    );
    FocusScope.of(context).unfocus();
    setState(() => _sending = true);
    final result = await controller.sendDraft(draftId);
    if (!mounted) return;
    setState(() => _sending = false);
    if (!result.ok) {
      showTpSnack(context, result.message ?? '短信未提交。', error: true);
      return;
    }
    _draftListenerActive = false;
    _input.clear();
    _draftListenerActive = true;
    final routeChanged = hostId != _key.hostId || profileId != _key.profileId;
    if (routeChanged && mounted) {
      final uri = Uri(
        path: '/client/inbox/thread',
        queryParameters: {'host': hostId, 'profile': profileId, 'address': _key.address},
      );
      context.pushReplacement(uri.toString());
    } else {
      _jumpToBottom(animate: true);
    }
  }

  Future<void> _callBack(TailPhoneController controller) async {
    if (controller.activeCall != null) {
      showTpSnack(context, '正在通话中，请先结束当前通话。', error: true);
      return;
    }
    final draft = controller.threadDraft(_key);
    final hostId = draft?.hostId ?? _key.hostId;
    final profileId = draft?.profileId ?? _key.profileId;
    if (!controller.routeReadyForCall(hostId, profileId)) {
      showTpSnack(context, controller.routeBlockReason(hostId, profileId), error: true);
      return;
    }
    final result = await controller.dial(hostId: hostId, profileId: profileId, number: _key.address);
    if (!mounted) return;
    if (result.ok) {
      context.push('/client/call');
    } else {
      showTpSnack(context, result.message ?? '无法拨打。', error: true);
    }
  }

  Future<void> _retry(TailPhoneController controller, SmsMessage message) async {
    final result = await controller.retrySms(message.key);
    if (!mounted) return;
    showTpSnack(context, result.message ?? (result.ok ? '已重新提交。' : '无法重试。'), error: !result.ok);
    if (result.ok) _jumpToBottom(animate: true);
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final messages = controller.messagesForThread(_key);
    final device = controller.deviceById(_key.hostId);
    final sim = device?.simById(_key.profileId);
    if (device == null || sim == null) {
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              TpPageHeader(
                title: '短信会话',
                onBack: () => context.canPop() ? context.pop() : context.go('/client/inbox'),
              ),
              Expanded(
                child: TpEmptyState(
                  icon: Icons.message_outlined,
                  title: '会话已不可用',
                  message: '原设备或 SIM 卡已被移除，草稿不会发送到其他线路。',
                  actionLabel: '返回收件箱',
                  onAction: () => context.go('/client/inbox'),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final draft = controller.threadDraft(_key);
    final hostId = draft?.hostId ?? _key.hostId;
    final profileId = draft?.profileId ?? _key.profileId;
    final routeReady = controller.routeReadyForSms(hostId, profileId);
    final routeChanged = hostId != _key.hostId || profileId != _key.profileId;
    final canSend = routeReady && _input.text.trim().isNotEmpty && !_sending;
    final callName = contactNameFor(_key.address);

    return Scaffold(
      resizeToAvoidBottomInset: true,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            TpPageHeader(
              title: callName,
              eyebrow: callName == _key.address ? null : formatPhoneNumber(_key.address),
              subtitle: '${device.alias} · ${sim.label} · ${sim.tailLabel}',
              onBack: () => context.canPop() ? context.pop() : context.go('/client/inbox'),
              actions: [
                SoftIconButton(
                  icon: Icons.call_outlined,
                  tooltip: '拨打此号码',
                  filled: true,
                  onPressed: () => _callBack(controller),
                ),
              ],
            ),
            Expanded(
              child: messages.isEmpty
                  ? const TpEmptyState(
                      icon: Icons.forum_outlined,
                      title: '还没有消息',
                      message: '发送第一条短信开始这个会话。',
                    )
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                      itemCount: messages.length + 2,
                      addAutomaticKeepAlives: false,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return _ThreadNotice(
                            deviceAlias: device.alias,
                            simLabel: sim.label,
                            tailLabel: sim.tailLabel,
                            address: _key.address,
                          );
                        }
                        if (index == 1) return const SizedBox(height: 14);
                        final messageIndex = index - 2;
                        final message = messages[messageIndex];
                        final day = '${message.timestamp.year}-${message.timestamp.month}-${message.timestamp.day}';
                        final previousDay = messageIndex > 0
                            ? '${messages[messageIndex - 1].timestamp.year}-${messages[messageIndex - 1].timestamp.month}-${messages[messageIndex - 1].timestamp.day}'
                            : null;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (day != previousDay)
                              _DayDivider(label: formatDayLabel(message.timestamp)),
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: _MessageBubble(
                                key: ValueKey('sms-${message.key}'),
                                message: message,
                                controller: controller,
                                onRetry: message.incoming ? null : () => _retry(controller, message),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            _Composer(
              input: _input,
              routeLabel: controller.routeLabel(hostId, profileId),
              routeReady: routeReady,
              routeChanged: routeChanged,
              routeProblem: routeReady ? null : controller.routeBlockReason(hostId, profileId),
              sending: _sending,
              canSend: canSend,
              onInputChanged: () => setState(() {}),
              onPickRoute: () => _pickRoute(controller),
              onSend: () => _send(controller),
            ),
          ],
        ),
      ),
    );
  }

}

class _ThreadNotice extends StatelessWidget {
  const _ThreadNotice({
    required this.deviceAlias,
    required this.simLabel,
    required this.tailLabel,
    required this.address,
  });

  final String deviceAlias;
  final String simLabel;
  final String tailLabel;
  final String address;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: c.primarySoft.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.lock_outline_rounded, size: 14, color: c.primary),
          const SizedBox(width: 7),
          Expanded(
            child: TpText(
              '$deviceAlias · $simLabel（$tailLabel）独立收发。回复默认沿用原机原卡，切换线路会保留草稿。',
              style: context.texts.bodySmall?.copyWith(color: c.primary, fontSize: 11.5, height: 1.55),
            ),
          ),
        ],
      ),
    );
  }
}

class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, top: 4),
      child: Row(
        children: [
          Expanded(child: Container(height: 1, color: c.border.withValues(alpha: 0.7))),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: TpText(label, style: context.texts.labelSmall?.copyWith(color: c.inkMuted, fontSize: 11)),
          ),
          Expanded(child: Container(height: 1, color: c.border.withValues(alpha: 0.7))),
        ],
      ),
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    super.key,
    required this.message,
    required this.controller,
    this.onRetry,
  });

  final SmsMessage message;
  final TailPhoneController controller;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final outgoing = !message.incoming;
    final otp = message.incoming ? TailPhoneController.extractOtp(message.body) : null;
    final failed = outgoing && (message.status == SmsStatus.failed || message.status == SmsStatus.unknown);
    late final Color bubbleColor;
    late final Color textColor;
    Border? border;
    if (!outgoing) {
      bubbleColor = c.surface;
      textColor = c.ink;
      border = Border.all(color: c.border);
    } else if (message.status == SmsStatus.failed) {
      bubbleColor = c.dangerSoft;
      textColor = c.ink;
      border = Border.all(color: c.danger.withValues(alpha: 0.28));
    } else if (message.status == SmsStatus.unknown) {
      bubbleColor = c.warningSoft;
      textColor = c.ink;
      border = Border.all(color: c.warning.withValues(alpha: 0.28));
    } else {
      bubbleColor = c.primary;
      textColor = c.onPrimary;
    }
    final radius = BorderRadius.only(
      topLeft: const Radius.circular(19),
      topRight: const Radius.circular(19),
      bottomLeft: Radius.circular(outgoing ? 19 : 5),
      bottomRight: Radius.circular(outgoing ? 5 : 19),
    );
    final width = MediaQuery.sizeOf(context).width;
    final maxBubble = (width > 760 ? 430.0 : width * 0.78);
    return Column(
      crossAxisAlignment: outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxBubble),
          child: Container(
            padding: EdgeInsets.fromLTRB(14, 10, 14, otp != null ? 9 : 10),
            decoration: BoxDecoration(
              color: bubbleColor,
              borderRadius: radius,
              border: border,
              boxShadow: outgoing
                  ? null
                  : [BoxShadow(color: c.shadow, blurRadius: 12, offset: const Offset(0, 4))],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  message.body,
                  style: context.texts.bodyMedium?.copyWith(
                    color: textColor,
                    fontSize: 14.5,
                    height: 1.55,
                  ),
                ),
                if (otp != null) ...[
                  const SizedBox(height: 9),
                  Material(
                    color: c.accentSoft,
                    borderRadius: BorderRadius.circular(10),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => copyWithFeedback(context, otp, label: '验证码已复制'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.password_rounded, size: 14, color: c.accent),
                            const SizedBox(width: 5),
                            TpText(
                              otp.split('').join(' '),
                              style: TextStyle(
                                fontFamily: 'JetBrainsMono',
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.8,
                                color: c.accent,
                              ),
                            ),
                            const SizedBox(width: 7),
                            TpText('复制', style: context.texts.labelSmall?.copyWith(color: c.accent, fontSize: 11)),
                            const SizedBox(width: 2),
                            Icon(Icons.copy_rounded, size: 12, color: c.accent),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 5),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 3),
          child: outgoing
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(_statusIcon(message.status), size: 14, color: _statusColor(c, message.status)),
                    const SizedBox(width: 4),
                    TpText(
                      message.status.label,
                      style: context.texts.labelSmall?.copyWith(
                        color: _statusColor(c, message.status),
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 6),
                    TpText(
                      formatClock(message.timestamp),
                      style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5),
                    ),
                    if (failed && onRetry != null) ...[
                      const SizedBox(width: 4),
                      InkWell(
                        onTap: onRetry,
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                          child: TpText(
                            '重新提交',
                            style: context.texts.labelSmall?.copyWith(
                              color: c.primary,
                              fontSize: 10.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                )
              : TpText(
                  formatClock(message.timestamp),
                  style: context.texts.labelSmall?.copyWith(color: c.inkFaint, fontSize: 10.5),
                ),
        ),
        if (outgoing && failed && message.error != null)
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 3, left: 3),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxBubble),
              child: TpText(
                message.error!,
                textAlign: TextAlign.right,
                style: context.texts.bodySmall?.copyWith(
                  color: message.status == SmsStatus.failed ? c.danger : c.warning,
                  fontSize: 11.2,
                  height: 1.45,
                ),
              ),
            ),
          ),
      ],
    );
  }

  IconData _statusIcon(SmsStatus status) {
    switch (status) {
      case SmsStatus.queued:
        return Icons.schedule_rounded;
      case SmsStatus.sent:
        return Icons.check_rounded;
      case SmsStatus.delivered:
        return Icons.done_all_rounded;
      case SmsStatus.failed:
        return Icons.error_outline_rounded;
      case SmsStatus.unknown:
        return Icons.help_outline_rounded;
    }
  }

  Color _statusColor(TailPhoneColors c, SmsStatus status) {
    switch (status) {
      case SmsStatus.delivered:
        return c.primary;
      case SmsStatus.failed:
        return c.danger;
      case SmsStatus.unknown:
        return c.warning;
      case SmsStatus.sent:
      case SmsStatus.queued:
        return c.inkMuted;
    }
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.input,
    required this.routeLabel,
    required this.routeReady,
    required this.routeChanged,
    required this.routeProblem,
    required this.sending,
    required this.canSend,
    required this.onInputChanged,
    required this.onPickRoute,
    required this.onSend,
  });

  final TextEditingController input;
  final String routeLabel;
  final bool routeReady;
  final bool routeChanged;
  final String? routeProblem;
  final bool sending;
  final bool canSend;
  final VoidCallback onInputChanged;
  final VoidCallback onPickRoute;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
        boxShadow: [BoxShadow(color: c.shadow, blurRadius: 18, offset: const Offset(0, -5))],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: onPickRoute,
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
                  child: Row(
                    children: [
                      Icon(
                        routeChanged ? Icons.swap_horiz_rounded : Icons.reply_rounded,
                        size: 15,
                        color: routeReady ? c.primary : c.warning,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TpText(
                          '通过 $routeLabel 发送${routeChanged ? ' · 已改选线路' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: context.texts.labelMedium?.copyWith(
                            color: routeReady ? (routeChanged ? c.accent : c.primary) : c.warning,
                            fontSize: 11.8,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Icon(Icons.expand_more_rounded, size: 16, color: c.inkMuted),
                    ],
                  ),
                ),
              ),
              if (!routeReady)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 7),
                  padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
                  decoration: BoxDecoration(
                    color: c.warningSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.info_outline_rounded, size: 14, color: c.warning),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TpText(
                          routeProblem ?? '原线路当前不可用，草稿已保留。',
                          style: context.texts.bodySmall?.copyWith(color: c.warning, fontSize: 11.5, height: 1.4),
                        ),
                      ),
                      TextButton(
                        onPressed: onPickRoute,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(44, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          foregroundColor: c.warning,
                        ),
                        child: const TpText('改选线路'),
                      ),
                    ],
                  ),
                ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('sms-reply-field'),
                      controller: input,
                      onChanged: (_) => onInputChanged(),
                      minLines: 1,
                      maxLines: 5,
                      maxLength: 2000,
                      keyboardType: TextInputType.multiline,
                      textCapitalization: TextCapitalization.sentences,
                      decoration: InputDecoration(
                        hintText: tr('输入短信内容…'),
                        counterText: '',
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide.none,
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide(color: c.border),
                        ),
                        focusedBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                          borderSide: BorderSide(color: c.primary, width: 1.4),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    enabled: canSend,
                    label: tr('发送短信'),
                    child: Material(
                      color: canSend ? c.primary : c.surfaceSunken,
                      shape: const CircleBorder(),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('send-sms-button'),
                        onTap: canSend ? onSend : null,
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: sending
                              ? Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: CircularProgressIndicator(strokeWidth: 2, color: c.onPrimary),
                                )
                              : Icon(
                                  Icons.arrow_upward_rounded,
                                  size: 21,
                                  color: canSend ? c.onPrimary : c.inkFaint,
                                ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
