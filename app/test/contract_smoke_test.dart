import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 契约冒烟测试（契约 §8）：不需要真机，只解析源码。
///
/// 1. Dart 侧调用的原生方法名集合必须与 `TailPhoneChannel.kt` 的通道分支名集合
///    **完全一致**：多一个（Dart 调了不存在的方法）或少一个（Kotlin 有死分支 /
///    漏接线）都要在这里暴露。
/// 2. `PermissionScope` 的 wire 名必须是 Go `allPermissions` 白名单的子集：
///    Go 的 `PairingRegistry.Approve` 会对未知权限返回 `unknown permission`，
///    一旦某侧新增权限而另一侧漏了，配对会在批准阶段整体失败。
void main() {
  final packageRoot = _packageRoot();
  final channelFile = File(
    '${packageRoot.path}/android/app/src/main/kotlin/app/tailphone/direct/TailPhoneChannel.kt',
  );

  test('Dart 调用的原生方法名集合 == TailPhoneChannel.kt 分支名集合', () {
    expect(channelFile.existsSync(), isTrue, reason: '找不到 Kotlin 通道源码：${channelFile.path}');
    final kotlinMethods = _kotlinMethodNames(channelFile.readAsStringSync());
    final dartMethods = _dartNativeMethodNames(Directory('${packageRoot.path}/lib'));

    expect(dartMethods, isNotEmpty, reason: '没有解析到任何 Dart 原生调用，解析规则可能失效了');
    expect(kotlinMethods, isNotEmpty, reason: '没有解析到任何 Kotlin 通道分支，解析规则可能失效了');
    expect(
      dartMethods.difference(kotlinMethods),
      isEmpty,
      reason: 'Dart 调用了 Kotlin 通道里不存在的方法：${dartMethods.difference(kotlinMethods)}',
    );
    expect(
      kotlinMethods.difference(dartMethods),
      isEmpty,
      reason: 'Kotlin 通道里有 Dart 从不调用的方法：${kotlinMethods.difference(dartMethods)}',
    );
  });

  test('PermissionScope 的 wire 名都在 Go 的 allPermissions 白名单里', () {
    final protocolFile = _findRepoFile(packageRoot, 'mobile/tailbridge/protocol.go');
    if (protocolFile == null) {
      // 在只复制了 app/ 的分析副本里跑不到 Go 源码；仓库内运行时必须命中。
      markTestSkipped('未找到 mobile/tailbridge/protocol.go，跳过（分析副本中运行）');
      return;
    }
    final goSource = protocolFile.readAsStringSync();
    final goPermissions = _goAllPermissions(goSource);
    expect(goPermissions, isNotEmpty, reason: '没有解析到 Go 的 allPermissions 白名单');

    final controller = File('${packageRoot.path}/lib/domain/tailphone_controller.dart').readAsStringSync();
    final wireToScope = _scopeWireMapping(controller);
    final models = File('${packageRoot.path}/lib/domain/models.dart').readAsStringSync();
    final scopeCount = RegExp(r'enum PermissionScope \{([^}]*)\}', dotAll: true)
        .firstMatch(models.replaceAll(RegExp(r'//[^\n]*'), ''))!
        .group(1)!
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .length;
    expect(
      wireToScope.length,
      scopeCount,
      reason: 'PermissionScope 有 $scopeCount 项，但 _wirePermission 只映射了 ${wireToScope.length} 项',
    );
    final unknown = wireToScope.values.where((wire) => !goPermissions.contains(wire)).toSet();
    expect(unknown, isEmpty, reason: 'Dart 映射出的权限名不在 Go 白名单里：$unknown');

    // 反向映射也必须覆盖同样的名字，否则从被控端读回的权限会被 orElse 吞掉。
    final fromWireBody = _functionBody(controller, '_permissionFromWire');
    expect(fromWireBody, isNotNull, reason: '找不到 _permissionFromWire');
    for (final wire in wireToScope.values) {
      expect(
        fromWireBody!.contains("'$wire'"),
        isTrue,
        reason: '_permissionFromWire 缺少 $wire，被控端下发的该权限会被解析成 null',
      );
    }
  });
}

/// `flutter test` 的工作目录是包根；从仓库根调用时向上找 `pubspec.yaml`。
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

/// 从包根向上找仓库内的相对路径（`app/` 的兄弟目录：`mobile/`）。
File? _findRepoFile(Directory packageRoot, String relativePath) {
  var dir = packageRoot;
  for (var i = 0; i < 4; i++) {
    final candidate = File('${dir.path}/$relativePath');
    if (candidate.existsSync()) return candidate;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

/// 提取 Dart 侧真正打到 `app.tailphone.direct/native` 通道的方法名。
///
/// 只认这四种调用点：控制器的 `_nativeCall('X')` / `_native.invoke('X')` /
/// `nativeInvoke('X')`，以及媒体会话里的 `bridge.invoke('X')`。
/// `remote_video_surface.dart` 的 `_invoke(...)` 走的是另一个 MethodChannel
/// （H.264 平台视图），绝不能算进来。
Set<String> _dartNativeMethodNames(Directory libDir) {
  final pattern = RegExp(
    r"(?:_nativeCall|_native\.invoke|bridge\.invoke|nativeInvoke)\(\s*'([A-Za-z0-9_]+)'",
  );
  final names = <String>{};
  for (final entity in libDir.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    for (final match in pattern.allMatches(entity.readAsStringSync())) {
      names.add(match.group(1)!);
    }
  }
  return names;
}

/// 一个 `when (...) { ... }` 区域；[subject] 是 when 的判定表达式。
class _WhenRegion {
  _WhenRegion(this.subject, this.openBrace, this.closeBrace);

  final String subject;
  final int openBrace;
  final int closeBrace;

  bool contains(int index) => index > openBrace && index < closeBrace;

  int get span => closeBrace - openBrace;
}

/// 解析 Kotlin 通道的方法名集合。
///
/// 规则：只接受**最内层** `when` 判定表达式是 `method` / `call.method` 的
/// `"name" ->` 分支，以及 `call.method == "name"` 比较。这样 `activatePrivileged`
/// 内部 `when (val requested = ...)` 的 `"root"`/`"adb"`/`"shizuku"` 会被自然排除，
/// 而不是靠硬编码黑名单。
///
/// 已知限制：花括号配对没有跳过字符串与注释。本文件的字符串模板里花括号都是
/// 成对的，所以深度统计仍然正确；若将来出现不成对的花括号，本测试会先失败，
/// 提醒维护者改用手写解析。
Set<String> _kotlinMethodNames(String source) {
  final regions = _whenRegions(source);

  final names = <String>{};
  for (final match in RegExp(r'"([A-Za-z0-9_]+)"\s*->').allMatches(source)) {
    final region = _innermostRegion(regions, match.start);
    if (region == null) continue;
    final subject = region.subject.replaceAll(RegExp(r'\s+'), '');
    if (subject != 'method' && subject != 'call.method') continue;
    names.add(match.group(1)!);
  }
  for (final match in RegExp(r'call\.method\s*==\s*"([A-Za-z0-9_]+)"').allMatches(source)) {
    names.add(match.group(1)!);
  }
  return names;
}

/// 收集所有 `when (...) { ... }` 区域。
///
/// 判定表达式本身可能含括号（例如
/// `when (val requested = Args.string(args, "channel")...)`），所以不能用一个
/// 正则吃掉，必须做括号配对，否则 `activatePrivileged` 里的通道 when 会被漏掉，
/// 它的 `"root"`/`"adb"`/`"shizuku"` 就会被误当成通道方法。
List<_WhenRegion> _whenRegions(String source) {
  final regions = <_WhenRegion>[];
  for (final match in RegExp(r'\bwhen\b').allMatches(source)) {
    var index = match.end;
    while (index < source.length && _isSpace(source[index])) {
      index++;
    }
    var subject = '';
    if (index < source.length && source[index] == '(') {
      final closeParen = _matchingDelimiter(source, index, '(', ')');
      if (closeParen < 0) continue;
      subject = source.substring(index + 1, closeParen);
      index = closeParen + 1;
    }
    while (index < source.length && _isSpace(source[index])) {
      index++;
    }
    if (index >= source.length || source[index] != '{') continue;
    final closeBrace = _matchingBrace(source, index);
    if (closeBrace > index) regions.add(_WhenRegion(subject.trim(), index, closeBrace));
  }
  return regions;
}

bool _isSpace(String ch) => ch == ' ' || ch == '\n' || ch == '\r' || ch == '\t';

int _matchingDelimiter(String source, int openIndex, String open, String close) {
  var depth = 0;
  for (var i = openIndex; i < source.length; i++) {
    final ch = source[i];
    if (ch == open) {
      depth++;
    } else if (ch == close) {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

_WhenRegion? _innermostRegion(List<_WhenRegion> regions, int index) {
  _WhenRegion? found;
  for (final region in regions) {
    if (!region.contains(index)) continue;
    if (found == null || region.span < found.span) found = region;
  }
  return found;
}

int _matchingBrace(String source, int openIndex) {
  var depth = 0;
  for (var i = openIndex; i < source.length; i++) {
    final ch = source[i];
    if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// Go `allPermissions` 的字符串取值集合。
///
/// 先收集 `PermX Permission = "value"` 常量，再展开 `allPermissions` 里的标识符。
Set<String> _goAllPermissions(String source) {
  final values = <String, String>{};
  for (final match in RegExp(r'(Perm[A-Za-z0-9_]+)\s+Permission\s*=\s*"([^"]+)"').allMatches(source)) {
    values[match.group(1)!] = match.group(2)!;
  }
  final body = RegExp(r'var allPermissions = \[\]Permission\{(.*?)\}', dotAll: true).firstMatch(source);
  if (body == null) return const <String>{};
  final names = <String>{};
  for (final match in RegExp(r'Perm[A-Za-z0-9_]+').allMatches(body.group(1)!)) {
    final value = values[match.group(0)!];
    if (value != null) names.add(value);
  }
  return names;
}

/// `_wirePermission` 里的 `PermissionScope.x => 'wire'` 映射。
Map<String, String> _scopeWireMapping(String controllerSource) {
  final body = _functionBody(controllerSource, '_wirePermission');
  if (body == null) return const <String, String>{};
  final mapping = <String, String>{};
  for (final match in RegExp(r"PermissionScope\.([A-Za-z0-9_]+)\s*=>\s*'([^']+)'").allMatches(body)) {
    mapping[match.group(1)!] = match.group(2)!;
  }
  return mapping;
}

/// 取一个 Dart 方法/函数的函数体（花括号配对；仅供本测试的粗略解析使用）。
String? _functionBody(String source, String name) {
  final signature = RegExp('\\b$name\\s*\\(').firstMatch(source);
  if (signature == null) return null;
  final open = source.indexOf('{', signature.end);
  if (open < 0) return null;
  final close = _matchingBrace(source, open);
  if (close < 0) return null;
  return source.substring(open, close);
}
