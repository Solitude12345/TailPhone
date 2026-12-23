import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../l10n/l10n.dart';
import '../domain/seed.dart';
import '../domain/tailphone_controller.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class InboxPage extends ConsumerStatefulWidget {
  const InboxPage({super.key});

  @override
  ConsumerState<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends ConsumerState<InboxPage> {
  final TextEditingController _search = TextEditingController();
  bool _searchOpen = false;
  String? _hostFilter;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final query = _search.text.trim().toLowerCase();
    final all = controller.conversations;
    final visible = all.where((view) {
      if (_hostFilter != null && view.key.hostId != _hostFilter) return false;
      if (query.isEmpty) return true;
      final haystack = [
        contactNameFor(view.key.address),
        view.key.address,
        view.preview,
        ...view.messages.map((m) => m.body),
      ].join(' ').toLowerCase();
      return haystack.contains(query);
    }).toList(growable: false);

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText('统一收件箱', style: context.texts.headlineLarge?.copyWith(fontSize: 30)),
                        const SizedBox(height: 5),
                        TpText(
                          '${controller.totalUnread} 条未读 · ${all.length} 个会话 · 按设备、SIM 与号码独立归档',
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  SoftIconButton(
                    icon: _searchOpen ? Icons.close_rounded : Icons.search_rounded,
                    tooltip: _searchOpen ? '关闭搜索' : '搜索短信',
                    onPressed: () {
                      setState(() {
                        _searchOpen = !_searchOpen;
                        if (!_searchOpen) _search.clear();
                      });
                    },
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    button: true,
                    label: tr('新建短信'),
                    child: Material(
                      color: c.primary,
                      borderRadius: BorderRadius.circular(15),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('inbox-compose-button'),
                        onTap: () => context.push('/client/inbox/new'),
                        child: const SizedBox(
                          width: 46,
                          height: 46,
                          child: Icon(Icons.edit_rounded, size: 20, color: Colors.white),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
        AnimatedSize(
                duration: context.reduceMotion ? Duration.zero : const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                child: _searchOpen
                    ? Padding(
                        padding: const EdgeInsets.only(top: 14),
                        child: TextField(
                          controller: _search,
                          autofocus: true,
                          onChanged: (_) => setState(() {}),
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: tr('搜索联系人、号码或短信内容'),
                            prefixIcon: Icon(Icons.search_rounded, size: 20, color: c.inkMuted),
                            suffixIcon: _search.text.isEmpty
                                ? null
                                : IconButton(
                                    onPressed: () => setState(_search.clear),
                                    tooltip: tr('清除搜索'),
                                    icon: const Icon(Icons.cancel_rounded, size: 18),
                                  ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
        const SizedBox(height: 16),
        SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  children: [
                    ChoicePill<String>(
                      label: '全部设备',
                      selected: _hostFilter == null,
                      onTap: () => setState(() => _hostFilter = null),
                    ),
                    for (final device in controller.devices) ...[
                      const SizedBox(width: 8),
                      ChoicePill<String>(
                        label: '${device.alias}${device.online ? '' : ' · 离线'}',
                        selected: _hostFilter == device.hostId,
                        onTap: () => setState(() => _hostFilter = device.hostId),
                      ),
                    ],
                  ],
                ),
              ),
        const SizedBox(height: 16),
      ],
    );
    final footer = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 6),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 15, color: c.inkFaint),
              const SizedBox(width: 7),
              Expanded(
                child: TpText(
                  '同一联系人的短信发给多台备用机时会分别显示。点击会话后，回复默认沿用原设备与原 SIM。',
                  style: context.texts.bodySmall?.copyWith(color: c.inkFaint, height: 1.55),
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final horizontal = constraints.maxWidth > 760 ? (constraints.maxWidth - 760) / 2 : 18.0;
        return CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 10, horizontal, 0),
              sliver: SliverToBoxAdapter(child: header),
            ),
            if (visible.isEmpty)
              SliverPadding(
                padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 0),
                sliver: SliverToBoxAdapter(
                  child: TpCard(
                    padding: const EdgeInsets.all(6),
                    child: TpEmptyState(
                    icon: query.isNotEmpty ? Icons.search_off_rounded : Icons.mark_email_read_outlined,
                    title: query.isNotEmpty ? '没有匹配的短信' : '这里还没有会话',
                    message: query.isNotEmpty
                        ? '换一个号码、联系人或关键词试试。筛选只影响展示，不会丢弃任何线路的缓存。'
                        : (_hostFilter != null ? '这台设备暂时没有可显示的短信。' : '新短信到达后，会保留设备和卡标识出现在这里。'),
                    actionLabel: (_hostFilter != null || query.isNotEmpty) ? '清除筛选' : '新建短信',
                    onAction: () {
                      if (_hostFilter != null || query.isNotEmpty) {
                        setState(() {
                          _hostFilter = null;
                          _search.clear();
                        });
                      } else {
                        context.push('/client/inbox/new');
                      }
                    },
                      compact: true,
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: horizontal),
                sliver: SliverList.builder(
                  itemCount: visible.length,
                  addAutomaticKeepAlives: false,
                  itemBuilder: (context, index) {
                    final view = visible[index];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _ConversationTile(
                        key: ValueKey('conversation-${view.key.value}'),
                        view: view,
                        controller: controller,
                        onTap: () {
                          final uri = Uri(
                            path: '/client/inbox/thread',
                            queryParameters: {
                              'host': view.key.hostId,
                              'profile': view.key.profileId,
                              'address': view.key.address,
                            },
                          );
                          context.push(uri.toString());
                        },
                      ),
                    );
                  },
                ),
              ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(horizontal, 0, horizontal, 120),
              sliver: SliverToBoxAdapter(child: footer),
            ),
          ],
        );
      },
    );
  }
}

class _ConversationTile extends StatelessWidget {
  const _ConversationTile({
    super.key,
    required this.view,
    required this.controller,
    required this.onTap,
  });

  final ConversationView view;
  final TailPhoneController controller;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final latest = view.latest;
    final device = controller.deviceById(view.key.hostId);
    final sim = device?.simById(view.key.profileId);
    final draft = controller.threadDraft(view.key);
    final unread = view.unreadCount > 0;
    final otp = latest.incoming ? TailPhoneController.extractOtp(latest.body) : null;
    final draftText = draft?.body.trim().replaceAll('\n', ' ') ?? '';
    final preview = draftText.isNotEmpty
        ? '草稿：$draftText'
        : (latest.incoming ? view.preview : '我：${latest.body.replaceAll('\n', ' ')}');
    return TpCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(14, 14, 14, 13),
      radius: 22,
      boxShadow: [
        BoxShadow(
          color: unread ? c.primary.withValues(alpha: 0.09) : c.shadow,
          blurRadius: 20,
          offset: const Offset(0, 7),
        ),
      ],
      borderColor: unread ? c.primary.withValues(alpha: 0.24) : null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ContactAvatar(address: view.key.address, size: 48),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: TpText(
                        contactNameFor(view.key.address),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.titleMedium?.copyWith(
                          fontSize: 15.5,
                          fontWeight: unread ? FontWeight.w800 : FontWeight.w700,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    TpText(
                      relativeTime(latest.timestamp),
                      style: context.texts.bodySmall?.copyWith(
                        color: unread ? c.primary : c.inkMuted,
                        fontSize: 11.5,
                        fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.smartphone_rounded, size: 13, color: c.inkMuted),
                    const SizedBox(width: 4),
                    Expanded(
                      child: TpText(
                        '${device?.alias ?? view.key.hostId} · ${sim?.label ?? view.key.profileId} · ${sim?.tailLabel ?? '尾号未知'}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: context.texts.bodySmall?.copyWith(
                          color: c.inkMuted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (draftText.isNotEmpty) ...[
                      const TpBadge('草稿', tone: TpBadgeTone.accent, dense: true),
                      const SizedBox(width: 6),
                    ],
                    if (unread)
                      Container(
                        constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: c.primary,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: TpText(
                          '${view.unreadCount}',
                          style: TextStyle(
                            fontFamily: 'Manrope',
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            height: 1.1,
                            color: c.onPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 7),
                TpText(
                  preview,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.bodyMedium?.copyWith(
                    color: draftText.isNotEmpty ? c.accent : (unread ? c.ink : c.inkMuted),
                    fontSize: 13.5,
                    height: 1.5,
                    fontWeight: unread ? FontWeight.w600 : FontWeight.w400,
                    fontStyle: FontStyle.normal,
                  ),
                ),
                if (otp != null) ...[
                  const SizedBox(height: 8),
                  _OtpCapsule(code: otp),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OtpCapsule extends StatelessWidget {
  const _OtpCapsule({required this.code});

  final String code;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Semantics(
      button: true,
      label: tr('复制验证码 $code'),
      child: Material(
        color: c.accentSoft,
        shape: StadiumBorder(side: BorderSide(color: c.accentBright.withValues(alpha: 0.35))),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => copyWithFeedback(context, code, label: '验证码已复制'),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.password_rounded, size: 14, color: c.accent),
                const SizedBox(width: 5),
                TpText(
                  '验证码',
                  style: context.texts.labelSmall?.copyWith(color: c.accent, fontSize: 11),
                ),
                const SizedBox(width: 5),
                TpText(
                  code.split('').join(' '),
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: c.accent,
                  ),
                ),
                const SizedBox(width: 6),
                Icon(Icons.copy_rounded, size: 13, color: c.accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
