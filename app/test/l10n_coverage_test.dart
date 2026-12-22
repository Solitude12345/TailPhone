import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailphone/l10n/en_strings.dart';
import 'package:tailphone/l10n/l10n.dart';

/// l10n 覆盖测试（契约 §8）：`app/lib` 里作为界面文案出现的中文字面量，
/// 必须能在英文界面被完整翻译，否则会残留中文。
///
/// 判定规则（按顺序）：
/// 1. 整句词条 `kEnExact` 里有这个键 —— 直接通过；
/// 2. 否则用 [AppL10n.tr] 在英文模式下真实翻译一次，结果不含任何 CJK 也通过。
///    这一条覆盖了「相邻字面量拼出的多句长文案」：运行时由 `_translateByPrefixes`
///    逐句命中整句词条，英文界面同样是干净的，没必要再重复登记一条整句词条。
/// 3. 两者都不满足 —— 说明英文界面真的会露出中文，测试失败并列出具体文案。
///
/// 只检查**静态可判定**的文案：
/// - `TpText('...')` 与 `tr('...')` 的第一个参数；
/// - 相邻字符串字面量会按 Dart 的规则拼接后再判定；
/// - 含插值（`$`）或变量的参数直接跳过：运行时值由片段表或内层 `tr()` 处理，
///   静态扫描无法判定。
void main() {
  setUpAll(() {
    // 强制英文，让 [AppL10n.tr] 走真实翻译路径。
    AppL10n.setPreference(AppLanguage.en);
    AppL10n.setDeviceLocale(const Locale('en'));
  });

  test('TpText / tr 的中文字面量都能翻译成不含中文的英文', () {
    final libDir = Directory('${_packageRoot().path}/lib');
    expect(libDir.existsSync(), isTrue, reason: '找不到 lib 目录：${libDir.path}');

    final missing = <String, List<String>>{};
    for (final entity in libDir.listSync(recursive: true)) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final source = entity.readAsStringSync();
      for (final match in RegExp(r'\b(?:TpText|tr)\(').allMatches(source)) {
        final argument = _firstArgument(source, match.end - 1);
        if (argument == null) continue;
        final text = _adjacentLiterals(argument);
        if (text == null || text.isEmpty) continue;
        if (!_hasCjk(text)) continue;
        if (kEnExact.containsKey(text)) continue;
        if (!_hasCjk(AppL10n.tr(text))) continue;
        missing.putIfAbsent(text, () => []).add(_relativePath(entity.path));
      }
    }

    expect(
      missing,
      isEmpty,
      reason: '以下中文字面量既没有 kEnExact 整句词条，也无法被现有词条翻译干净'
          '（英文界面会残留中文）：\n'
          '${missing.entries.map((e) => '  「${e.key}」 ← ${e.value.join(', ')}').join('\n')}',
    );
  });
}

Directory _packageRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 4; i++) {
    if (File('${dir.path}/pubspec.yaml').existsSync()) return dir;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return Directory.current;
}

String _relativePath(String path) {
  final marker = '${Platform.pathSeparator}lib${Platform.pathSeparator}';
  final index = path.lastIndexOf(marker);
  return index < 0 ? path : 'lib${path.substring(index + marker.length - 1)}';
}

bool _hasCjk(String text) {
  for (final rune in text.runes) {
    if (rune >= 0x4E00 && rune <= 0x9FFF) return true;
  }
  return false;
}

/// 从调用左括号开始，取第一个顶层参数（逗号深度为 0 处截断）。
String? _firstArgument(String source, int openParen) {
  var depth = 0;
  var inSingle = false;
  var inDouble = false;
  final buffer = StringBuffer();
  for (var i = openParen; i < source.length; i++) {
    final ch = source[i];
    if (inSingle) {
      buffer.write(ch);
      if (ch == r'\') {
        if (i + 1 < source.length) buffer.write(source[++i]);
      } else if (ch == "'") {
        inSingle = false;
      }
      continue;
    }
    if (inDouble) {
      buffer.write(ch);
      if (ch == r'\') {
        if (i + 1 < source.length) buffer.write(source[++i]);
      } else if (ch == '"') {
        inDouble = false;
      }
      continue;
    }
    if (ch == "'") {
      inSingle = true;
      buffer.write(ch);
      continue;
    }
    if (ch == '"') {
      inDouble = true;
      buffer.write(ch);
      continue;
    }
    if (ch == '(' || ch == '[' || ch == '{') {
      depth++;
      if (depth == 1) continue; // 调用自身的左括号不进参数文本
      buffer.write(ch);
      continue;
    }
    if (ch == ')' || ch == ']' || ch == '}') {
      depth--;
      if (depth == 0) return buffer.toString();
      buffer.write(ch);
      continue;
    }
    if (ch == ',' && depth == 1) return buffer.toString();
    buffer.write(ch);
  }
  return null;
}

/// Dart 字符串转义还原：`\n` 必须还原成真正的换行，否则与 `kEnExact` 的键对不上。
String _unescape(String escaped) {
  switch (escaped) {
    case 'n':
      return '\n';
    case 'r':
      return '\r';
    case 't':
      return '\t';
    default:
      return escaped;
  }
}

/// 把参数文本还原成一个字符串：只接受「相邻的单引号字面量」，其余一律放弃。
///
/// 含 `$` 的插值直接判为不可静态判定，返回 null（交给片段表处理）。
String? _adjacentLiterals(String argument) {
  final buffer = StringBuffer();
  var index = 0;
  var sawLiteral = false;
  while (index < argument.length) {
    final ch = argument[index];
    if (ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t') {
      index++;
      continue;
    }
    if (ch != "'") return null;
    index++;
    final content = StringBuffer();
    var closed = false;
    while (index < argument.length) {
      final current = argument[index];
      if (current == r'\') {
        if (index + 1 >= argument.length) return null;
        content.write(_unescape(argument[index + 1]));
        index += 2;
        continue;
      }
      if (current == r'$') return null;
      if (current == "'") {
        closed = true;
        index++;
        break;
      }
      content.write(current);
      index++;
    }
    if (!closed) return null;
    buffer.write(content);
    sawLiteral = true;
  }
  return sawLiteral ? buffer.toString() : null;
}
