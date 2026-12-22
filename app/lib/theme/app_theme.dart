import 'package:material_ui/material_ui.dart';

@immutable
class TailPhoneColors extends ThemeExtension<TailPhoneColors> {
  const TailPhoneColors({
    required this.background,
    required this.surface,
    required this.surfaceRaised,
    required this.surfaceSunken,
    required this.ink,
    required this.inkMuted,
    required this.inkFaint,
    required this.border,
    required this.primary,
    required this.onPrimary,
    required this.primarySoft,
    required this.primaryBright,
    required this.accent,
    required this.accentSoft,
    required this.accentBright,
    required this.onAccent,
    required this.success,
    required this.successSoft,
    required this.danger,
    required this.dangerSoft,
    required this.warning,
    required this.warningSoft,
    required this.info,
    required this.infoSoft,
    required this.callStart,
    required this.callEnd,
    required this.shadow,
    required this.overlay,
  });

  final Color background;
  final Color surface;
  final Color surfaceRaised;
  final Color surfaceSunken;
  final Color ink;
  final Color inkMuted;
  final Color inkFaint;
  final Color border;
  final Color primary;
  final Color onPrimary;
  final Color primarySoft;
  final Color primaryBright;
  final Color accent;
  final Color accentSoft;
  final Color accentBright;
  final Color onAccent;
  final Color success;
  final Color successSoft;
  final Color danger;
  final Color dangerSoft;
  final Color warning;
  final Color warningSoft;
  final Color info;
  final Color infoSoft;
  final Color callStart;
  final Color callEnd;
  final Color shadow;
  final Color overlay;

  static const light = TailPhoneColors(
    background: Color(0xFFF3F5F1),
    surface: Color(0xFFFFFFFF),
    surfaceRaised: Color(0xFFFAFBF8),
    surfaceSunken: Color(0xFFE9EEEA),
    ink: Color(0xFF112220),
    inkMuted: Color(0xFF546761),
    inkFaint: Color(0xFF7D8E89),
    border: Color(0xFFD8E2DC),
    primary: Color(0xFF087A69),
    onPrimary: Color(0xFFFFFFFF),
    primarySoft: Color(0xFFD9F1EA),
    primaryBright: Color(0xFF18B79D),
    accent: Color(0xFFAD530C),
    accentSoft: Color(0xFFFBEBD5),
    accentBright: Color(0xFFF2A33A),
    onAccent: Color(0xFFFFFFFF),
    success: Color(0xFF0D8058),
    successSoft: Color(0xFFDCF3E8),
    danger: Color(0xFFBD3838),
    dangerSoft: Color(0xFFFCE5E4),
    warning: Color(0xFFA96200),
    warningSoft: Color(0xFFFFF1D6),
    info: Color(0xFF2563A6),
    infoSoft: Color(0xFFE1EEFA),
    callStart: Color(0xFF0C3532),
    callEnd: Color(0xFF061A18),
    shadow: Color(0x14102C26),
    overlay: Color(0xFF071412),
  );

  static const dark = TailPhoneColors(
    background: Color(0xFF081311),
    surface: Color(0xFF0F1D1B),
    surfaceRaised: Color(0xFF142522),
    surfaceSunken: Color(0xFF0B1715),
    ink: Color(0xFFE9F3EF),
    inkMuted: Color(0xFFA2B7B1),
    inkFaint: Color(0xFF7B908B),
    border: Color(0xFF233936),
    primary: Color(0xFF49D7BC),
    onPrimary: Color(0xFF032B25),
    primarySoft: Color(0xFF123D36),
    primaryBright: Color(0xFF65E8D0),
    accent: Color(0xFFFFBD68),
    accentSoft: Color(0xFF3A2B17),
    accentBright: Color(0xFFFFCD88),
    onAccent: Color(0xFF382100),
    success: Color(0xFF56D9A4),
    successSoft: Color(0xFF12392B),
    danger: Color(0xFFFF8989),
    dangerSoft: Color(0xFF422122),
    warning: Color(0xFFFFC568),
    warningSoft: Color(0xFF403017),
    info: Color(0xFF82BCF4),
    infoSoft: Color(0xFF162F47),
    callStart: Color(0xFF0E3835),
    callEnd: Color(0xFF04110F),
    shadow: Color(0x66000000),
    overlay: Color(0xFF030A09),
  );

  @override
  TailPhoneColors copyWith({
    Color? background,
    Color? surface,
    Color? surfaceRaised,
    Color? surfaceSunken,
    Color? ink,
    Color? inkMuted,
    Color? inkFaint,
    Color? border,
    Color? primary,
    Color? onPrimary,
    Color? primarySoft,
    Color? primaryBright,
    Color? accent,
    Color? accentSoft,
    Color? accentBright,
    Color? onAccent,
    Color? success,
    Color? successSoft,
    Color? danger,
    Color? dangerSoft,
    Color? warning,
    Color? warningSoft,
    Color? info,
    Color? infoSoft,
    Color? callStart,
    Color? callEnd,
    Color? shadow,
    Color? overlay,
  }) {
    return TailPhoneColors(
      background: background ?? this.background,
      surface: surface ?? this.surface,
      surfaceRaised: surfaceRaised ?? this.surfaceRaised,
      surfaceSunken: surfaceSunken ?? this.surfaceSunken,
      ink: ink ?? this.ink,
      inkMuted: inkMuted ?? this.inkMuted,
      inkFaint: inkFaint ?? this.inkFaint,
      border: border ?? this.border,
      primary: primary ?? this.primary,
      onPrimary: onPrimary ?? this.onPrimary,
      primarySoft: primarySoft ?? this.primarySoft,
      primaryBright: primaryBright ?? this.primaryBright,
      accent: accent ?? this.accent,
      accentSoft: accentSoft ?? this.accentSoft,
      accentBright: accentBright ?? this.accentBright,
      onAccent: onAccent ?? this.onAccent,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      info: info ?? this.info,
      infoSoft: infoSoft ?? this.infoSoft,
      callStart: callStart ?? this.callStart,
      callEnd: callEnd ?? this.callEnd,
      shadow: shadow ?? this.shadow,
      overlay: overlay ?? this.overlay,
    );
  }

  @override
  TailPhoneColors lerp(TailPhoneColors? other, double t) {
    if (other == null) return this;
    return TailPhoneColors(
      background: Color.lerp(background, other.background, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceRaised: Color.lerp(surfaceRaised, other.surfaceRaised, t)!,
      surfaceSunken: Color.lerp(surfaceSunken, other.surfaceSunken, t)!,
      ink: Color.lerp(ink, other.ink, t)!,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t)!,
      inkFaint: Color.lerp(inkFaint, other.inkFaint, t)!,
      border: Color.lerp(border, other.border, t)!,
      primary: Color.lerp(primary, other.primary, t)!,
      onPrimary: Color.lerp(onPrimary, other.onPrimary, t)!,
      primarySoft: Color.lerp(primarySoft, other.primarySoft, t)!,
      primaryBright: Color.lerp(primaryBright, other.primaryBright, t)!,
      accent: Color.lerp(accent, other.accent, t)!,
      accentSoft: Color.lerp(accentSoft, other.accentSoft, t)!,
      accentBright: Color.lerp(accentBright, other.accentBright, t)!,
      onAccent: Color.lerp(onAccent, other.onAccent, t)!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      danger: Color.lerp(danger, other.danger, t)!,
      dangerSoft: Color.lerp(dangerSoft, other.dangerSoft, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningSoft: Color.lerp(warningSoft, other.warningSoft, t)!,
      info: Color.lerp(info, other.info, t)!,
      infoSoft: Color.lerp(infoSoft, other.infoSoft, t)!,
      callStart: Color.lerp(callStart, other.callStart, t)!,
      callEnd: Color.lerp(callEnd, other.callEnd, t)!,
      shadow: Color.lerp(shadow, other.shadow, t)!,
      overlay: Color.lerp(overlay, other.overlay, t)!,
    );
  }
}

extension TailPhoneThemeContext on BuildContext {
  TailPhoneColors get tp => Theme.of(this).extension<TailPhoneColors>()!;
  TextTheme get texts => Theme.of(this).textTheme;
  bool get reduceMotion => MediaQuery.maybeDisableAnimationsOf(this) ?? false;
}

class TailPhoneTheme {
  static const spacing = <String, double>{
    'xxs': 4,
    'xs': 8,
    'sm': 12,
    'md': 16,
    'lg': 20,
    'xl': 24,
    'xxl': 32,
    'xxxl': 40,
  };

  static ThemeData light() => _build(Brightness.light, TailPhoneColors.light);

  static ThemeData dark() => _build(Brightness.dark, TailPhoneColors.dark);

  static ThemeData _build(Brightness brightness, TailPhoneColors c) {
    final colorScheme = ColorScheme.fromSeed(
      seedColor: c.primary,
      brightness: brightness,
      primary: c.primary,
      onPrimary: c.onPrimary,
      secondary: c.accent,
      onSecondary: c.onAccent,
      error: c.danger,
      onError: c.surface,
      surface: c.surface,
      onSurface: c.ink,
      outline: c.border,
    ).copyWith(
      surfaceContainerHighest: c.surfaceRaised,
      surfaceContainerHigh: c.surfaceRaised,
      surfaceContainer: c.surface,
      surfaceContainerLow: c.surface,
      surfaceContainerLowest: c.background,
      onSurfaceVariant: c.inkMuted,
      outlineVariant: c.border,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colorScheme,
      scaffoldBackgroundColor: c.background,
      fontFamily: 'Manrope',
      fontFamilyFallback: const ['NotoSansSC'],
      splashFactory: InkSparkle.splashFactory,
      visualDensity: VisualDensity.standard,
      extensions: [c],
    );

    final text = base.textTheme
        .apply(
          fontFamily: 'Manrope',
          fontFamilyFallback: const ['NotoSansSC'],
          bodyColor: c.ink,
          displayColor: c.ink,
        )
        .copyWith(
          displayLarge: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 40,
            height: 1.12,
            fontWeight: FontWeight.w800,
            letterSpacing: -1.4,
            color: c.ink,
          ),
          displayMedium: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 32,
            height: 1.18,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.9,
            color: c.ink,
          ),
          headlineLarge: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 28,
            height: 1.22,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.6,
            color: c.ink,
          ),
          headlineMedium: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 24,
            height: 1.28,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.35,
            color: c.ink,
          ),
          titleLarge: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 20,
            height: 1.32,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.2,
            color: c.ink,
          ),
          titleMedium: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 16,
            height: 1.4,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
          titleSmall: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 14,
            height: 1.4,
            fontWeight: FontWeight.w700,
            color: c.ink,
          ),
          bodyLarge: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 16,
            height: 1.6,
            fontWeight: FontWeight.w400,
            color: c.ink,
          ),
          bodyMedium: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 14,
            height: 1.55,
            fontWeight: FontWeight.w400,
            color: c.ink,
          ),
          bodySmall: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 12.5,
            height: 1.45,
            fontWeight: FontWeight.w400,
            color: c.inkMuted,
          ),
          labelLarge: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 14,
            height: 1.2,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
            color: c.ink,
          ),
          labelMedium: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 12.5,
            height: 1.25,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.1,
            color: c.ink,
          ),
          labelSmall: TextStyle(
            fontFamily: 'Manrope',
            fontFamilyFallback: const ['NotoSansSC'],
            fontSize: 11.5,
            height: 1.3,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
            color: c.inkMuted,
          ),
        );

    return base.copyWith(
      textTheme: text,
      dividerColor: c.border,
      dividerTheme: DividerThemeData(color: c.border, thickness: 1, space: 1),
      splashColor: c.primary.withValues(alpha: 0.08),
      highlightColor: Colors.transparent,
      hoverColor: c.primary.withValues(alpha: 0.04),
      focusColor: c.primary.withValues(alpha: 0.12),
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: c.ink,
        centerTitle: false,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: c.primary,
          foregroundColor: c.onPrimary,
          disabledBackgroundColor: c.surfaceSunken,
          disabledForegroundColor: c.inkFaint,
          minimumSize: const Size(48, 52),
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: text.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
          elevation: 0,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: c.ink,
          minimumSize: const Size(48, 52),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          side: BorderSide(color: c.border, width: 1.2),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          textStyle: text.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: c.primary,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          textStyle: text.labelLarge,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: c.ink,
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surfaceSunken.withValues(alpha: brightness == Brightness.dark ? 0.7 : 1),
        hintStyle: text.bodyMedium?.copyWith(color: c.inkFaint),
        labelStyle: text.bodyMedium?.copyWith(color: c.inkMuted),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: c.border.withValues(alpha: 0.75)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: c.primary, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: c.danger),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: c.danger, width: 1.6),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: brightness == Brightness.dark ? c.ink : const Color(0xFF16302C),
        contentTextStyle: text.bodyMedium?.copyWith(
          color: brightness == Brightness.dark ? const Color(0xFF10211E) : Colors.white,
          fontWeight: FontWeight.w600,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
        elevation: 4,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: c.surface,
        modalBackgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        ),
        showDragHandle: true,
        dragHandleColor: c.border,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: c.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        titleTextStyle: text.titleLarge,
        contentTextStyle: text.bodyMedium?.copyWith(color: c.inkMuted),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: c.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: c.border),
        ),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: c.primary,
        linearTrackColor: c.primarySoft,
        circularTrackColor: c.primarySoft,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return c.onPrimary;
          return c.inkFaint;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) return c.primary;
          return c.surfaceSunken;
        }),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      scrollbarTheme: ScrollbarThemeData(
        thumbColor: WidgetStateProperty.all(c.inkFaint.withValues(alpha: 0.4)),
        radius: const Radius.circular(8),
        thickness: WidgetStateProperty.all(4),
      ),
    );
  }
}
