import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../domain/models.dart';
import '../domain/seed.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'tp_text.dart';

export 'tp_text.dart';

enum TpBadgeTone { neutral, primary, accent, success, warning, danger, info, onDark }

class TpBadge extends StatelessWidget {
  const TpBadge(
    this.label, {
    super.key,
    this.tone = TpBadgeTone.neutral,
    this.icon,
    this.dense = false,
  });

  final String label;
  final TpBadgeTone tone;
  final IconData? icon;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    late final Color bg;
    late final Color fg;
    switch (tone) {
      case TpBadgeTone.neutral:
        bg = c.surfaceSunken;
        fg = c.inkMuted;
      case TpBadgeTone.primary:
        bg = c.primarySoft;
        fg = c.primary;
      case TpBadgeTone.accent:
        bg = c.accentSoft;
        fg = c.accent;
      case TpBadgeTone.success:
        bg = c.successSoft;
        fg = c.success;
      case TpBadgeTone.warning:
        bg = c.warningSoft;
        fg = c.warning;
      case TpBadgeTone.danger:
        bg = c.dangerSoft;
        fg = c.danger;
      case TpBadgeTone.info:
        bg = c.infoSoft;
        fg = c.info;
      case TpBadgeTone.onDark:
        bg = Colors.white.withValues(alpha: 0.11);
        fg = const Color(0xFFE9F7F3);
    }
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 7 : 9,
        vertical: dense ? 3.5 : 5,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: dense ? 11.5 : 13, color: fg),
            const SizedBox(width: 4),
          ],
          // 英文标签更长：允许收缩并省略，避免在窄容器里横向溢出。
          Flexible(
            child: TpText(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: dense ? 10.5 : 11.5,
                height: 1.15,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.1,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class OnlineDot extends StatelessWidget {
  const OnlineDot({
    super.key,
    required this.online,
    this.size = 8,
    this.onDark = false,
  });

  final bool online;
  final double size;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final color = !online
        ? (onDark ? Colors.white38 : c.inkFaint)
        : (onDark ? const Color(0xFF64E8CF) : c.primaryBright);
    return Semantics(
      label: tr(online ? '在线' : '离线'),
      child: Container(
        width: size + 6,
        height: size + 6,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color.withValues(alpha: online ? 0.14 : 0.08),
        ),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        ),
      ),
    );
  }
}

class TpCard extends StatelessWidget {
  const TpCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.color,
    this.borderColor,
    this.radius = 24,
    this.onTap,
    this.boxShadow,
    this.gradient,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final Color? color;
  final Color? borderColor;
  final double radius;
  final VoidCallback? onTap;
  final List<BoxShadow>? boxShadow;
  final Gradient? gradient;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: borderColor ?? c.border.withValues(alpha: 0.9)),
    );
    final decorated = DecoratedBox(
      decoration: BoxDecoration(
        color: gradient == null ? (color ?? c.surface) : null,
        gradient: gradient,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor ?? c.border.withValues(alpha: 0.9)),
        boxShadow: boxShadow ??
            [
              BoxShadow(
                color: c.shadow,
                blurRadius: 22,
                offset: const Offset(0, 9),
              ),
            ],
      ),
      child: Material(
        color: Colors.transparent,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(radius),
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
    return decorated;
  }
}

class SoftIconButton extends StatelessWidget {
  const SoftIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
    this.tooltip,
    this.badge,
    this.filled = false,
    this.onDark = false,
    this.size = 46,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final Widget? badge;
  final bool filled;
  final bool onDark;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final bg = onDark
        ? Colors.white.withValues(alpha: 0.1)
        : (filled ? c.primary : c.surface);
    final fg = onDark
        ? Colors.white
        : (filled ? c.onPrimary : c.ink);
    final button = SizedBox(
      width: size,
      height: size,
      child: Material(
        color: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(15),
          side: BorderSide(
            color: onDark || filled ? Colors.transparent : c.border,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: Icon(icon, size: 21, color: fg),
        ),
      ),
    );
    final withBadge = badge == null
        ? button
        : Stack(
            clipBehavior: Clip.none,
            children: [
              button,
              Positioned(right: -3, top: -3, child: badge!),
            ],
          );
    return Semantics(
      button: true,
      enabled: onPressed != null,
      label: tr(tooltip ?? tooltipOf(icon)),
      child: Tooltip(
        message: tr(tooltip ?? ''),
        child: withBadge,
      ),
    );
  }

  static String tooltipOf(IconData icon) {
    if (icon == Icons.settings_outlined) return '设置';
    if (icon == Icons.arrow_back_rounded) return '返回';
    if (icon == Icons.add_rounded) return '新增';
    if (icon == Icons.search_rounded) return '搜索';
    if (icon == Icons.close_rounded) return '关闭';
    return '按钮';
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle({
    super.key,
    required this.title,
    this.subtitle,
    this.actionLabel,
    this.onAction,
    this.padding = const EdgeInsets.fromLTRB(4, 0, 4, 12),
  });

  final String title;
  final String? subtitle;
  final String? actionLabel;
  final VoidCallback? onAction;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: padding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpText(title, style: context.texts.titleMedium),
                if (subtitle != null) ...[
                  const SizedBox(height: 3),
                  TpText(subtitle!, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                ],
              ],
            ),
          ),
          if (actionLabel != null && onAction != null)
            TextButton(
              onPressed: onAction,
              child: TpText(actionLabel!),
            ),
        ],
      ),
    );
  }
}

class SignalBars extends StatelessWidget {
  const SignalBars({super.key, required this.level, this.color});

  final int level;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final active = color ?? c.ink;
    final clamped = level.clamp(0, 4);
    return Semantics(
      label: tr('信号 $clamped 格，共 4 格'),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(4, (index) {
          final filled = index < clamped;
          return Container(
            width: 3.2,
            height: 5 + index * 3.1,
            margin: const EdgeInsets.only(right: 2.3),
            decoration: BoxDecoration(
              color: filled ? active : c.inkFaint.withValues(alpha: 0.28),
              borderRadius: BorderRadius.circular(2),
            ),
          );
        }),
      ),
    );
  }
}

class BatteryGlyph extends StatelessWidget {
  const BatteryGlyph({
    super.key,
    required this.level,
    required this.charging,
    this.color,
    this.onDark = false,
  });

  final int level;
  final bool charging;
  final Color? color;
  final bool onDark;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final fillColor = color ??
        (level <= 20
            ? (onDark ? const Color(0xFFFFB27A) : c.danger)
            : (onDark ? const Color(0xFFE8F6F2) : c.ink));
    return Semantics(
      label: charging ? tr('电量 {0}%，正在充电', [level]) : tr('电量 {0}%', [level]),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 27,
            height: 14,
            child: CustomPaint(
              painter: _BatteryPainter(
                level: level.clamp(0, 100),
                color: fillColor,
                track: fillColor.withValues(alpha: 0.2),
              ),
            ),
          ),
          if (charging) ...[
            const SizedBox(width: 3),
            Icon(Icons.bolt_rounded, size: 14, color: fillColor),
          ],
        ],
      ),
    );
  }
}

class _BatteryPainter extends CustomPainter {
  const _BatteryPainter({required this.level, required this.color, required this.track});

  final int level;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final body = RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0.5, size.width - 3, size.height - 1),
      const Radius.circular(4.5),
    );
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..color = color.withValues(alpha: 0.7);
    canvas.drawRRect(body, Paint()..color = track);
    canvas.drawRRect(body, stroke);
    final tip = RRect.fromRectAndRadius(
      Rect.fromLTWH(size.width - 2.2, size.height * 0.31, 2.2, size.height * 0.38),
      const Radius.circular(1.2),
    );
    canvas.drawRRect(tip, Paint()..color = color.withValues(alpha: 0.7));
    final innerWidth = (size.width - 7.5) * (level / 100);
    if (innerWidth > 0.5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(2.2, size.height * 0.5 - (size.height - 5) / 2, innerWidth, size.height - 5),
          const Radius.circular(2.3),
        ),
        Paint()..color = color,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BatteryPainter oldDelegate) =>
      oldDelegate.level != level || oldDelegate.color != color;
}

const _avatarPalette = [
  (Color(0xFF0E8D7A), Color(0xFFDDF3EE)),
  (Color(0xFFB86117), Color(0xFFFBEAD7)),
  (Color(0xFF375FAD), Color(0xFFE1EAF8)),
  (Color(0xFF9A4D73), Color(0xFFF7E4EE)),
  (Color(0xFF5A7035), Color(0xFFEBF1DD)),
  (Color(0xFF7A579E), Color(0xFFEEE4F6)),
];

int _seedOf(String value) {
  var hash = 0;
  for (final code in value.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return hash;
}

class ContactAvatar extends StatelessWidget {
  const ContactAvatar({
    super.key,
    required this.address,
    this.size = 46,
    this.background,
    this.foreground,
  });

  final String address;
  final double size;
  final Color? background;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final pair = _avatarPalette[_seedOf(address) % _avatarPalette.length];
    final bg = background ?? pair.$2;
    final fg = foreground ?? pair.$1;
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(size * 0.34),
        ),
        child: TpText(
          avatarInitialFor(address),
          style: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: size * 0.38,
            fontWeight: FontWeight.w800,
            height: 1,
            color: fg,
          ),
        ),
      ),
    );
  }
}

class DeviceAvatar extends StatelessWidget {
  const DeviceAvatar({
    super.key,
    required this.hostId,
    this.size = 46,
    this.online = true,
    this.icon,
  });

  final String hostId;
  final double size;
  final bool online;
  final IconData? icon;

  static const _tones = {
    'home': (Color(0xFF0A8F7A), Color(0xFFDCF2EC), Icons.home_work_rounded),
    'work': (Color(0xFFAF5D16), Color(0xFFFBEAD7), Icons.work_rounded),
    'travel': (Color(0xFF375FAD), Color(0xFFE1EAF8), Icons.public_rounded),
    'study': (Color(0xFF657973), Color(0xFFE7ECE9), Icons.menu_book_rounded),
  };

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final tone = _tones[hostId] ?? (c.primary, c.primarySoft, Icons.smartphone_rounded);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? Color.lerp(tone.$2, c.surface, 0.72)! : tone.$2;
    final fg = dark ? Color.lerp(tone.$1, Colors.white, 0.35)! : tone.$1;
    final glyph = Icon(icon ?? tone.$3, size: size * 0.46, color: online ? fg : c.inkFaint);
    return ExcludeSemantics(
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: online ? bg : c.surfaceSunken,
              borderRadius: BorderRadius.circular(size * 0.33),
              border: Border.all(color: fg.withValues(alpha: online ? 0.12 : 0.04)),
            ),
            alignment: Alignment.center,
            child: glyph,
          ),
          if (size >= 38)
            Positioned(
              right: -3,
              bottom: -3,
              child: Container(
                padding: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: c.surface,
                  shape: BoxShape.circle,
                ),
                child: OnlineDot(online: online, size: 6),
              ),
            ),
        ],
      ),
    );
  }
}

class TpPageHeader extends StatelessWidget {
  const TpPageHeader({
    super.key,
    required this.title,
    this.eyebrow,
    this.onBack,
    this.actions = const [],
    this.subtitle,
  });

  final String title;
  final String? eyebrow;
  final String? subtitle;
  final VoidCallback? onBack;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (onBack != null) ...[
            SoftIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: '返回',
              onPressed: onBack,
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (eyebrow != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: TpText(
                      eyebrow!.toUpperCase(),
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 1.1,
                        color: c.primary,
                      ),
                    ),
                  ),
                TpText(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: context.texts.headlineMedium?.copyWith(fontSize: 23),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  TpText(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: context.texts.bodySmall?.copyWith(color: c.inkMuted),
                  ),
                ],
              ],
            ),
          ),
          ...actions,
        ],
      ),
    );
  }
}

class TpSheetHeader extends StatelessWidget {
  const TpSheetHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpText(title, style: context.texts.titleLarge),
                if (subtitle != null) ...[
                  const SizedBox(height: 4),
                  TpText(subtitle!, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                ],
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

class TpEmptyState extends StatelessWidget {
  const TpEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
    this.compact = false,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 32, vertical: compact ? 24 : 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: c.primarySoft,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 28, color: c.primary),
            ),
            const SizedBox(height: 16),
            TpText(title, textAlign: TextAlign.center, style: context.texts.titleMedium),
            const SizedBox(height: 6),
            TpText(
              message,
              textAlign: TextAlign.center,
              style: context.texts.bodyMedium?.copyWith(color: c.inkMuted),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 18),
              FilledButton(onPressed: onAction, child: TpText(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

class TpActionTile extends StatelessWidget {
  const TpActionTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.onTap,
    this.trailing,
    this.tone = TpBadgeTone.primary,
    this.danger = false,
    this.showChevron = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final VoidCallback? onTap;
  final Widget? trailing;
  final TpBadgeTone tone;
  final bool danger;
  final bool showChevron;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final fg = danger ? c.danger : c.primary;
    final bg = danger ? c.dangerSoft : _backgroundFor(tone, c);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: padding,
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, size: 19, color: fg),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TpText(
                      title,
                      style: context.texts.titleSmall?.copyWith(
                        color: danger ? c.danger : c.ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      TpText(subtitle!, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                    ],
                  ],
                ),
              ),
              ?trailing,
              if (trailing == null && onTap != null && showChevron) ...[
                const SizedBox(width: 6),
                Icon(Icons.chevron_right_rounded, size: 20, color: c.inkFaint),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Color _backgroundFor(TpBadgeTone tone, TailPhoneColors c) {
    switch (tone) {
      case TpBadgeTone.accent:
        return c.accentSoft;
      case TpBadgeTone.success:
        return c.successSoft;
      case TpBadgeTone.warning:
        return c.warningSoft;
      case TpBadgeTone.danger:
        return c.dangerSoft;
      case TpBadgeTone.info:
        return c.infoSoft;
      case TpBadgeTone.neutral:
        return c.surfaceSunken;
      case TpBadgeTone.onDark:
      case TpBadgeTone.primary:
        return c.primarySoft;
    }
  }
}

class TpInfoRow extends StatelessWidget {
  const TpInfoRow({
    super.key,
    required this.label,
    required this.value,
    this.icon,
    this.valueColor,
    this.mono = false,
    this.onTap,
    this.trailing,
  });

  final String label;
  final String value;
  final IconData? icon;
  final Color? valueColor;
  final bool mono;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final row = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: c.inkMuted),
            const SizedBox(width: 8),
          ],
          Expanded(
            flex: 4,
            child: TpText(label, style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 13)),
          ),
          const SizedBox(width: 12),
          Flexible(
            flex: 6,
            child: TpText(
              value,
              textAlign: TextAlign.right,
              style: mono
                  ? TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11.5,
                      height: 1.45,
                      fontWeight: FontWeight.w500,
                      color: valueColor ?? c.ink,
                    )
                  : context.texts.bodySmall?.copyWith(
                      color: valueColor ?? c.ink,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 6),
            trailing!,
          ],
        ],
      ),
    );
    if (onTap == null) return row;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: row,
    );
  }
}

class ChoicePill<T> extends StatelessWidget {
  const ChoicePill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
    this.semanticLabel,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Semantics(
      button: true,
      selected: selected,
      label: tr(semanticLabel ?? label),
      child: Material(
        color: selected ? c.ink : c.surface,
        shape: StadiumBorder(
          side: BorderSide(color: selected ? c.ink : c.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  Icon(icon, size: 15, color: selected ? c.background : c.inkMuted),
                  const SizedBox(width: 6),
                ],
                TpText(
                  label,
                  style: context.texts.labelMedium?.copyWith(
                    color: selected ? c.background : c.ink,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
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

class SwitchCard extends StatelessWidget {
  const SwitchCard({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.icon,
    this.enabled = true,
  });

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;
  final IconData? icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return Opacity(
      opacity: enabled ? 1 : 0.55,
      child: Row(
        children: [
          if (icon != null) ...[
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(12)),
              child: Icon(icon, size: 19, color: c.primary),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TpText(title, style: context.texts.titleSmall),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  TpText(subtitle!, style: context.texts.bodySmall?.copyWith(color: c.inkMuted)),
                ],
              ],
            ),
          ),
          Switch(value: value, onChanged: enabled ? onChanged : null),
        ],
      ),
    );
  }
}

class CountdownText extends StatefulWidget {
  const CountdownText({
    super.key,
    required this.until,
    required this.builder,
  });

  final DateTime until;
  final Widget Function(BuildContext context, Duration remaining) builder;

  @override
  State<CountdownText> createState() => _CountdownTextState();
}

class _CountdownTextState extends State<CountdownText> {
  Timer? _timer;
  late Duration _remaining;

  @override
  void initState() {
    super.initState();
    _remaining = _calc();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _calc();
      if (next != _remaining) setState(() => _remaining = next);
    });
  }

  Duration _calc() {
    final left = widget.until.difference(DateTime.now());
    return left.isNegative ? Duration.zero : left;
  }

  @override
  void didUpdateWidget(covariant CountdownText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.until != widget.until) {
      _remaining = _calc();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _remaining);
}

void showTpSnack(BuildContext context, String message, {bool error = false}) {
  final c = context.tp;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  final dark = Theme.of(context).brightness == Brightness.dark;
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      backgroundColor: dark ? c.ink : const Color(0xFF16302C),
      duration: const Duration(seconds: 3),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 104),
      content: Row(
        children: [
          Icon(
            error ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
            size: 18,
            color: error ? const Color(0xFFFFB4AB) : const Color(0xFF74E6D0),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: TpText(
              message,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                height: 1.4,
                color: dark ? const Color(0xFF10211E) : Colors.white,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Future<void> copyWithFeedback(BuildContext context, String value, {String? label}) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) showTpSnack(context, '${label ?? '已复制'}：$value');
}

String formatClock(DateTime time) {
  final local = time.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
}

/// 相对时间文案。返回前先走 [tr]，保证英文界面不会残留中文。
String relativeTime(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final diff = current.difference(time);
  if (diff.isNegative || diff.inMinutes < 1) return tr('刚刚');
  if (diff.inMinutes < 60) return tr('{0} 分钟前', [diff.inMinutes]);
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(time.year, time.month, time.day);
  if (day == today) return formatClock(time);
  if (day == today.subtract(const Duration(days: 1))) return tr('昨天');
  if (diff.inDays < 7) return tr('{0} 天前', [diff.inDays]);
  return tr('{0} 月 {1} 日', [time.month, time.day]);
}

/// 主控端「最后同步」文案：
/// 60 秒内精确到秒（1秒前 / 30秒前），1 小时内精确到分钟（5分钟前），
/// 更久沿用 [relativeTime] 的时钟 / 昨天 / 日期文案。
/// 与 [relativeTime] 的「刚刚」不同：同步状态必须能看出最后一次同步是否真的还在刷新。
String syncRelativeTime(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final diff = current.difference(time);
  if (diff.isNegative || diff.inSeconds < 1) return tr('{0}秒前', [1]);
  if (diff.inSeconds < 60) return tr('{0}秒前', [diff.inSeconds]);
  if (diff.inMinutes < 60) return tr('{0}分钟前', [diff.inMinutes]);
  return relativeTime(time, now: current);
}

/// 日期分组标题。返回前先走 [tr]，保证英文界面不会残留中文。
String formatDayLabel(DateTime time, {DateTime? now}) {
  final current = now ?? DateTime.now();
  final today = DateTime(current.year, current.month, current.day);
  final day = DateTime(time.year, time.month, time.day);
  if (day == today) return tr('今天');
  if (day == today.subtract(const Duration(days: 1))) return tr('昨天');
  return tr('{0} 年 {1} 月 {2} 日', [time.year, time.month, time.day]);
}

/// 存储容量的人类可读文案（KB/MB/GB，保留 1 位小数）。
///
/// 只用于展示：调用方必须先确认总量已知（> 0）。未知值绝不经过这里，
/// 否则会把「未知」渲染成「0 B」——那是在编造一个不存在的读数。
/// 用 1024 进制并沿用系统惯例的 KB/MB/GB 后缀（与 Android 设置页一致）。
String formatBytes(int bytes) {
  if (bytes < 0) return '—';
  if (bytes < 1024) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB', 'PB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(1)} ${units[unit]}';
}

void showActionSheet(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<Widget> children,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      return Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.84),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TpSheetHeader(title: title, subtitle: subtitle),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: children),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// 统一的 Tailnet 门禁页内容。
class TailnetGateCard extends StatelessWidget {
  const TailnetGateCard({
    super.key,
    required this.isHost,
    required this.tailnet,
    required this.onJoin,
    required this.onCompleteLogin,
    required this.onLogout,
    this.isDemo = false,
    this.busy = false,
  });

  final bool isHost;
  final TailnetStatus tailnet;
  final VoidCallback onJoin;
  final VoidCallback onCompleteLogin;
  final VoidCallback onLogout;
  final bool isDemo;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final waiting = tailnet.phase == TailnetPhase.awaitingAuthorization ||
        tailnet.phase == TailnetPhase.awaitingApproval;
    final badgeLabel = tailnet.phase.isOnline
        ? '节点在线'
        : (waiting ? '等待授权' : (tailnet.phase == TailnetPhase.error ? '连接异常' : '尚未登录'));
    return TpCard(
      padding: const EdgeInsets.all(22),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [c.callStart, c.callEnd],
      ),
      borderColor: Colors.white.withValues(alpha: 0.08),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: const Icon(Icons.hub_rounded, color: Color(0xFF6FE8D3), size: 23),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TpText(
                      '内置 Tailnet',
                      style: context.texts.titleMedium?.copyWith(color: Colors.white),
                    ),
                    const SizedBox(height: 2),
                    TpText(
                      tailnet.phase.label,
                      style: context.texts.bodySmall?.copyWith(color: const Color(0xFFA9CFC7)),
                    ),
                  ],
                ),
              ),
              TpBadge(
                badgeLabel,
                tone: TpBadgeTone.onDark,
                icon: tailnet.phase.isOnline
                    ? Icons.check_rounded
                    : (waiting ? Icons.hourglass_top_rounded : Icons.lock_outline_rounded),
              ),
            ],
          ),
          const SizedBox(height: 18),
          TpText(
            '不用安装独立 Tailscale，\n也不用自己部署中转服务器。',
            style: context.texts.headlineMedium?.copyWith(
              color: Colors.white,
              fontSize: 22,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 10),
          TpText(
            isHost
                ? '登录同一个 Tailnet 后，只有你先确认配对的主控才能读取短信或操作电话。'
                : '每台备用机保持独立信令连接。登录一次节点，之后新增设备无需重复登录。',
            style: context.texts.bodyMedium?.copyWith(color: const Color(0xFFB5D4CD), height: 1.6),
          ),
          if (tailnet.phase == TailnetPhase.awaitingAuthorization ||
              tailnet.phase == TailnetPhase.awaitingApproval) ...[
            const SizedBox(height: 16),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: const Color(0xFF6FE8D3),
                          backgroundColor: Colors.white.withValues(alpha: 0.12),
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: TpText(
                          tailnet.phase == TailnetPhase.awaitingAuthorization
                              ? '在浏览器完成 Tailscale 登录'
                              : '等待节点获得批准',
                          style: const TextStyle(color: Colors.white, fontSize: 13.5, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                  ),
                  if (tailnet.authUrl != null) ...[
                    const SizedBox(height: 10),
                    SelectableText(
                      tailnet.authUrl!,
                      style: const TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 10.5,
                        height: 1.5,
                        color: Color(0xFF8DE3D2),
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TpText(
                    tailnet.message ?? '',
                    style: const TextStyle(fontSize: 12.5, height: 1.5, color: Color(0xFFB5D4CD)),
                  ),
                ],
              ),
            ),
          ] else if (tailnet.phase == TailnetPhase.error) ...[
            const SizedBox(height: 14),
            TpText(
              tailnet.message ?? '无法连接控制平面。',
              style: context.texts.bodySmall?.copyWith(color: const Color(0xFFFFC1B8)),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: busy ? null : onJoin,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF64E8CF),
                    foregroundColor: const Color(0xFF062A24),
                  ),
                  icon: const Icon(Icons.open_in_browser_rounded, size: 18),
                  label: TpText(tailnet.phase.needsLogin ? '加入 Tailnet' : '重新登录'),
                ),
              ),
              if (tailnet.phase == TailnetPhase.awaitingAuthorization ||
                  tailnet.phase == TailnetPhase.awaitingApproval) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton(
                    onPressed: busy ? null : onCompleteLogin,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(color: Colors.white.withValues(alpha: 0.24)),
                    ),
                    child: TpText(isDemo ? '模拟授权完成' : '我已完成授权'),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              const Icon(Icons.shield_outlined, size: 15, color: Color(0xFF8FBDB4)),
              const SizedBox(width: 6),
              Expanded(
                child: TpText(
                  '节点私钥保存在应用私有目录，不会出现在二维码或日志中。',
                  style: context.texts.bodySmall?.copyWith(color: const Color(0xFF9AC6BC), fontSize: 11.5),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class TailnetStatusBar extends StatelessWidget {
  const TailnetStatusBar({
    super.key,
    required this.tailnet,
    this.onTap,
    this.label,
    this.onlineOverride,
  });

  final TailnetStatus tailnet;
  final VoidCallback? onTap;
  /// 主控复用系统 Tailscale 时覆盖“尚未加入/等待授权”的内置节点文案。
  final String? label;
  final bool? onlineOverride;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final online = onlineOverride ?? tailnet.phase.isOnline;
    final displayLabel = label ?? (online ? 'Tailnet 在线' : tailnet.phase.label);
    return Semantics(
      button: onTap != null,
      label: tr(displayLabel),
      child: Material(
        color: online ? c.primarySoft : c.warningSoft,
        shape: StadiumBorder(
          side: BorderSide(color: online ? c.primary.withValues(alpha: 0.15) : c.warning.withValues(alpha: 0.15)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 42),
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OnlineDot(online: online, size: 6),
                const SizedBox(width: 4),
                TpText(
                  displayLabel,
                  style: context.texts.labelMedium?.copyWith(
                    color: online ? c.primary : c.warning,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (onTap != null) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.expand_more_rounded, size: 16, color: online ? c.primary : c.warning),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
