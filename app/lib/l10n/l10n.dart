import 'package:flutter/widgets.dart';

import 'en_phrases.dart';
import 'en_strings.dart';

/// TailPhone 只发布简体中文与英文两种界面语言。
enum AppLanguage {
  system('system', '跟随系统', 'System'),
  zh('zh', '简体中文', '简体中文'),
  en('en', 'English', 'English');

  const AppLanguage(this.code, this.labelZh, this.labelEn);

  final String code;
  final String labelZh;
  final String labelEn;

  static AppLanguage fromStored(String? value) {
    return AppLanguage.values.firstWhere(
      (language) => language.code == value,
      orElse: () => AppLanguage.system,
    );
  }

  /// 具体语言标签；system 时回退到当前生效语言。
  String labelFor(AppLanguage uiLanguage) =>
      uiLanguage == AppLanguage.en ? labelEn : labelZh;
}

/// 进程级本地化状态。
///
/// - [preference] 为用户选择（system/zh/en），由控制器持久化。
/// - [deviceLocale] 由 `WidgetsBindingObserver.didChangeLocales` 与启动时的平台语言提供。
/// - 只有 zh 与 en 两种输出；任何其他系统语言（含繁体、日语等）统一回退英文。
class AppL10n {
  AppL10n._();

  static final ValueNotifier<AppLanguage> preference = ValueNotifier<AppLanguage>(AppLanguage.system);
  static final ValueNotifier<Locale> deviceLocale = ValueNotifier<Locale>(const Locale('en'));

  /// 语言相关状态每变化一次就自增，供 [AppL10nScope] 触发依赖重建。
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static AppLanguage get effective {
    final selected = preference.value;
    if (selected != AppLanguage.system) return selected;
    return deviceLocale.value.languageCode.toLowerCase() == 'zh' ? AppLanguage.zh : AppLanguage.en;
  }

  static void setPreference(AppLanguage language) {
    if (preference.value == language) return;
    preference.value = language;
    revision.value++;
  }

  static void setDeviceLocale(Locale locale) {
    if (deviceLocale.value == locale) return;
    deviceLocale.value = locale;
    revision.value++;
  }

  /// 供 MaterialApp 使用：system 返回 null，让 Flutter 依据平台语言解析。
  static Locale? get materialLocale =>
      preference.value == AppLanguage.system ? null : Locale(preference.value.code);

  static Locale resolveLocale(Locale? locale, Iterable<Locale> supported) {
    if (locale != null && locale.languageCode.toLowerCase() == 'zh') return const Locale('zh');
    return const Locale('en');
  }

  /// `MaterialApp.localeListResolutionCallback` 需要列表签名。
  static Locale resolveLocaleList(List<Locale>? locales, Iterable<Locale> supported) {
    for (final locale in locales ?? const <Locale>[]) {
      if (locale.languageCode.toLowerCase() == 'zh') return const Locale('zh');
      if (locale.languageCode.toLowerCase() == 'en') return const Locale('en');
    }
    return const Locale('en');
  }

  /// 翻译一条界面文案。
  ///
  /// [source] 是简体中文原文（同时也是词条键）。插值字符串在运行时已带上动态值，
  /// 因此先查整句，未命中时再按中文片段替换，保留动态值原样。
  static String tr(String source, [List<Object?>? args]) {
    if (source.isEmpty) return source;
    final formatted = args == null || args.isEmpty ? source : _format(source, args);
    if (effective == AppLanguage.zh) return formatted;
    final exact = kEnExact[source];
    if (exact != null) {
      return args == null || args.isEmpty ? exact : _format(exact, args);
    }
    // 相邻字面量或运行时拼接会形成多句文本：按最长前缀逐段命中整句词条。
    final segmented = _translateByPrefixes(formatted);
    if (segmented != null) return segmented;
    final sentences = _translateSentences(formatted);
    if (sentences != null) return sentences;
    return _translateSegments(formatted);
  }

  static String? _translateByPrefixes(String text) {
    var cursor = 0;
    final out = StringBuffer();
    var matched = false;
    while (cursor < text.length) {
      var consumed = 0;
      String? hit;
      final maxLength = text.length - cursor < 240 ? text.length - cursor : 240;
      for (var length = maxLength; length > 0; length--) {
        final candidate = text.substring(cursor, cursor + length);
        final value = kEnExact[candidate];
        if (value != null) {
          consumed = length;
          hit = value;
          break;
        }
      }
      if (hit == null) return null;
      if (out.isNotEmpty) {
        final previous = out.toString();
        if (RegExp(r'[.!?:]$').hasMatch(previous) && RegExp(r'^[A-Za-z0-9"]').hasMatch(hit)) {
          out.write(' ');
        }
      }
      out.write(hit);
      cursor += consumed;
      matched = true;
    }
    return matched ? out.toString() : null;
  }

  /// 多句拼接（Dart 相邻字符串或运行时拼接）逐句查整句词条。
  /// 只要有一句没有整句词条就返回 null，交给片段翻译处理。
  static String? _translateSentences(String text) {
    if (!text.contains('。')) return null;
    final parts = <String>[];
    final buffer = StringBuffer();
    for (final rune in text.runes) {
      buffer.writeCharCode(rune);
      if (rune == 0x3002) {
        parts.add(buffer.toString());
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) parts.add(buffer.toString());
    if (parts.length < 2) return null;
    final translated = <String>[];
    for (final part in parts) {
      final hit = kEnExact[part];
      if (hit == null) return null;
      translated.add(hit);
    }
    return _smartJoin(translated);
  }

  /// 中文原文不需要空格，拼接英文句子时补一个空格。
  static String _smartJoin(List<String> parts) {
    final buffer = StringBuffer();
    for (final part in parts) {
      if (buffer.isNotEmpty) {
        final previous = buffer.toString();
        if (RegExp(r'[.!?:]$').hasMatch(previous) &&
            part.isNotEmpty &&
            RegExp(r'^[A-Za-z0-9"]').hasMatch(part)) {
          buffer.write(' ');
        }
      }
      buffer.write(part);
    }
    return buffer.toString();
  }

  static String _format(String template, List<Object?> args) {
    var result = template;
    for (var index = 0; index < args.length; index++) {
      result = result.replaceAll('{$index}', '${args[index]}');
    }
    return result;
  }

  static String _translateSegments(String text) {
    if (!_hasCjk(text)) return text;
    var result = text;
    for (final entry in _orderedPhrases) {
      if (result.contains(entry.$1)) {
        result = result.replaceAll(entry.$1, entry.$2);
      }
    }
    for (final entry in _punctuation.entries) {
      if (result.contains(entry.key)) {
        result = result.replaceAll(entry.key, entry.value);
      }
    }
    return result;
  }

  /// 中文标点在英文界面里统一换成 ASCII，避免中英混排。
  static const Map<String, String> _punctuation = <String, String>{
    '。': '.',
    '，': ', ',
    '：': ': ',
    '？': '?',
    '！': '!',
    '、': ', ',
    '“': '"',
    '”': '"',
    '（': ' (',
    '）': ')',
  };

  /// 长片段优先，避免 ` 台` 抢先吃掉 ` 台已授权…`。
  static final List<(String, String)> _orderedPhrases = List<(String, String)>.of(kEnPhrases)
    ..sort((a, b) => b.$1.length.compareTo(a.$1.length));

  static bool _hasCjk(String text) {
    for (final rune in text.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF) return true;
    }
    return false;
  }
}

/// 界面里直接使用：`tr('保存')`。
String tr(String source, [List<Object?>? args]) => AppL10n.tr(source, args);

extension TailPhoneL10nX on BuildContext {
  String tr(String source, [List<Object?>? args]) => AppL10n.tr(source, args);
}

/// 把语言状态暴露给组件树。
///
/// `const TpText(...)` 在父级重建时会被复用而跳过 build，因此必须通过
/// InheritedNotifier 建立依赖，语言切换才能让所有文案真正重绘。
class AppL10nScope extends InheritedNotifier<ValueNotifier<int>> {
  const AppL10nScope({super.key, required super.child}) : super(notifier: null);

  const AppL10nScope.notifying({super.key, required ValueNotifier<int> notifier, required super.child})
      : super(notifier: notifier);

  static int of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<AppL10nScope>();
    return scope?.notifier?.value ?? 0;
  }
}
