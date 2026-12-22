import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';

/// 统一文本出口：把简体中文原文交给 [AppL10n.tr]，按当前语言渲染。
///
/// 应用内所有用户可见文案都应经由本组件（或显式 `tr()`）输出，
/// 这样界面语言切换后无需逐页重建字符串表。
class TpText extends StatelessWidget {
  const TpText(
    this.data, {
    super.key,
    this.style,
    this.strutStyle,
    this.textAlign,
    this.textDirection,
    this.locale,
    this.softWrap,
    this.overflow,
    this.textScaler,
    this.maxLines,
    this.semanticsLabel,
    this.textWidthBasis,
    this.textHeightBehavior,
  });

  final String data;
  final TextStyle? style;
  final StrutStyle? strutStyle;
  final TextAlign? textAlign;
  final TextDirection? textDirection;
  final Locale? locale;
  final bool? softWrap;
  final TextOverflow? overflow;
  final TextScaler? textScaler;
  final int? maxLines;
  final String? semanticsLabel;
  final TextWidthBasis? textWidthBasis;
  final TextHeightBehavior? textHeightBehavior;

  @override
  Widget build(BuildContext context) {
    // 建立对语言状态的依赖：const TpText 也会在语言切换时重建。
    AppL10nScope.of(context);
    final localized = AppL10n.tr(data);
    final label = semanticsLabel == null ? null : AppL10n.tr(semanticsLabel!);
    return Text(
      localized,
      style: style,
      strutStyle: strutStyle,
      textAlign: textAlign,
      textDirection: textDirection,
      locale: locale,
      softWrap: softWrap,
      overflow: overflow,
      textScaler: textScaler,
      maxLines: maxLines,
      semanticsLabel: label,
      textWidthBasis: textWidthBasis,
      textHeightBehavior: textHeightBehavior,
    );
  }
}
