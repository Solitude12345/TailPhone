import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'app_build_info.dart';

/// 语义化版本号：`MAJOR.MINOR.PATCH[-prerelease]`（build metadata 忽略）。
///
/// 比较规则遵循 SemVer：先比三段数字，再比预发布标识（数字段按数值比，
/// 没有预发布标识的正式版大于任何同号预发布版）。
class AppVersion implements Comparable<AppVersion> {
  const AppVersion(this.major, this.minor, this.patch, [this.prerelease = '']);

  final int major;
  final int minor;
  final int patch;

  /// 预发布标识（不含前面的 `-`）。空串表示正式版。
  final String prerelease;

  bool get isPrerelease => prerelease.isNotEmpty;

  static final RegExp _pattern = RegExp(
    r'(?:^|[^0-9A-Za-z])v?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z][0-9A-Za-z.-]*))?',
  );

  /// 从 tag / 文件名里提取版本号，例如 `v0.2.0`、`TailPhone-v0.10.0-beta.1`。
  static AppVersion? tryParse(String raw) {
    final match = _pattern.firstMatch(raw.trim());
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    final patch = int.tryParse(match.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    return AppVersion(major, minor, patch, match.group(4) ?? '');
  }

  @override
  int compareTo(AppVersion other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    if (patch != other.patch) return patch.compareTo(other.patch);
    if (prerelease.isEmpty && other.prerelease.isEmpty) return 0;
    // 同号时由 SemVer 规定：正式版 > 预发布版。
    if (prerelease.isEmpty) return 1;
    if (other.prerelease.isEmpty) return -1;
    final mine = prerelease.split('.');
    final theirs = other.prerelease.split('.');
    final length = mine.length < theirs.length ? mine.length : theirs.length;
    for (var i = 0; i < length; i++) {
      final a = int.tryParse(mine[i]);
      final b = int.tryParse(theirs[i]);
      int order;
      if (a != null && b != null) {
        order = a.compareTo(b);
      } else if (a != null) {
        order = -1; // 数字标识符的优先级低于字母数字标识符
      } else if (b != null) {
        order = 1;
      } else {
        order = mine[i].compareTo(theirs[i]);
      }
      if (order != 0) return order;
    }
    return mine.length.compareTo(theirs.length);
  }

  @override
  String toString() => prerelease.isEmpty ? '$major.$minor.$patch' : '$major.$minor.$patch-$prerelease';

  @override
  bool operator ==(Object other) =>
      other is AppVersion && compareTo(other) == 0;

  @override
  int get hashCode => Object.hash(major, minor, patch, prerelease);
}

/// GitHub Release 的一个附件（release asset）。
class AppReleaseAsset {
  const AppReleaseAsset({
    required this.name,
    required this.downloadUrl,
    this.size = 0,
    this.digest = '',
  });

  final String name;
  final String downloadUrl;
  final int size;

  /// GitHub API 的 `digest` 字段（形如 `sha256:<hex>`）；未提供时为空串。
  final String digest;

  factory AppReleaseAsset.fromJson(Map<String, dynamic> json) => AppReleaseAsset(
    name: (json['name'] ?? '').toString(),
    downloadUrl: (json['browser_download_url'] ?? '').toString(),
    size: json['size'] is num ? (json['size'] as num).toInt() : 0,
    digest: (json['digest'] ?? '').toString(),
  );
}

/// GitHub Release。
class AppRelease {
  const AppRelease({
    required this.tagName,
    required this.name,
    required this.body,
    required this.htmlUrl,
    required this.publishedAt,
    required this.prerelease,
    required this.draft,
    required this.assets,
  });

  final String tagName;
  final String name;
  final String body;
  final String htmlUrl;
  final DateTime? publishedAt;
  final bool prerelease;
  final bool draft;
  final List<AppReleaseAsset> assets;

  /// 从 tag（优先）或标题里解析出的版本号。
  AppVersion? get version => AppVersion.tryParse(tagName) ?? AppVersion.tryParse(name);

  factory AppRelease.fromJson(Map<String, dynamic> json) {
    final rawAssets = json['assets'];
    return AppRelease(
      tagName: (json['tag_name'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      body: (json['body'] ?? '').toString(),
      htmlUrl: (json['html_url'] ?? '').toString(),
      publishedAt: DateTime.tryParse((json['published_at'] ?? '').toString()),
      prerelease: json['prerelease'] == true,
      draft: json['draft'] == true,
      assets: rawAssets is List
          ? rawAssets
              .whereType<Map>()
              .map((item) => AppReleaseAsset.fromJson(item.cast<String, dynamic>()))
              .toList(growable: false)
          : const <AppReleaseAsset>[],
    );
  }
}

/// 一次更新判定的结果。
class UpdateDecision {
  const UpdateDecision({this.release, this.asset, this.incompatible = false});

  /// 选中的新版本；null 表示当前已是最新（或没有可用版本）。
  final AppRelease? release;

  /// 匹配到的安装包；`release != null && asset == null` 时表示有新版但无适配本机的包。
  final AppReleaseAsset? asset;

  /// 有更新的版本，但没有匹配当前构建类型 / CPU 架构的 APK 附件。
  final bool incompatible;

  bool get hasUpdate => release != null;
}

/// 从文件名里识别 CPU 架构标签；没有标识时返回 null（视为通用包）。
String? abiTagOf(String fileName) {
  final lower = fileName.toLowerCase();
  if (lower.contains('arm64') || lower.contains('aarch64')) return 'arm64-v8a';
  if (lower.contains('armeabi-v7a') || lower.contains('armeabi') || lower.contains('armv7') || lower.contains('arm32')) {
    return 'armeabi-v7a';
  }
  if (lower.contains('x86_64') || lower.contains('x64')) return 'x86_64';
  if (lower.contains('x86')) return 'x86';
  return null;
}

/// 从文件名里识别构建类型：`demo`（预览）或 `real`（正式）；没有标识时返回 null。
String? buildTypeTagOf(String fileName) {
  final lower = fileName.toLowerCase();
  if (RegExp(r'(?:^|[^a-z])(?:demo|preview)(?:[^a-z]|$)').hasMatch(lower)) return 'demo';
  if (RegExp(r'(?:^|[^a-z])(?:real|release|prod|stable)(?:[^a-z]|$)').hasMatch(lower)) return 'real';
  return null;
}

/// 在附件里挑出与当前设备匹配的 APK。
///
/// 规则（"自动匹配类型版本"）：
/// - 只接受 `.apk` 且下载地址非空；
/// - 文件名里的 ABI 标签必须是本机支持的架构之一；没有 ABI 标签视为通用包；
/// - 文件名里的构建类型标签必须与当前构建一致（`demo` 只给预览构建，
///   `real` 只给正式构建；没有类型标签视为通用包）；
/// - 同时有多个候选时，带 ABI 标签的优先，其次带类型标签的，最后保持原顺序。
AppReleaseAsset? pickApkAsset(
  List<AppReleaseAsset> assets, {
  required List<String> supportedAbis,
  required bool previewBuild,
}) {
  AppReleaseAsset? best;
  var bestScore = -1;
  for (final asset in assets) {
    final lower = asset.name.toLowerCase();
    if (!lower.endsWith('.apk') || asset.downloadUrl.isEmpty) continue;
    final abi = abiTagOf(asset.name);
    if (abi != null && !supportedAbis.contains(abi)) continue;
    final type = buildTypeTagOf(asset.name);
    if (type == 'demo' && !previewBuild) continue;
    if (type == 'real' && previewBuild) continue;
    final score = (abi == null ? 0 : 2) + (type == null ? 0 : 1);
    if (score > bestScore) {
      best = asset;
      bestScore = score;
    }
  }
  return best;
}

/// 根据 GitHub Releases 列表决定是否有可用更新。
///
/// - 正式构建（`previewBuild == false`）只看非预发布版本；预览构建也接受预发布版本。
/// - 只接受版本号严格高于当前版本的 release。
/// - 从高到低找第一个带匹配附件的版本；如果更高版本都没有适配附件，
///   返回 [UpdateDecision.incompatible]（`asset` 为空），UI 应如实提示而不是说「已是最新」。
UpdateDecision decideUpdate({
  required List<AppRelease> releases,
  required AppVersion current,
  required List<String> supportedAbis,
  required bool previewBuild,
}) {
  final candidates = releases.where((release) {
    if (release.draft) return false;
    if (release.prerelease && !previewBuild) return false;
    final version = release.version;
    if (version == null) return false;
    return version.compareTo(current) > 0;
  }).toList()
    ..sort((a, b) => b.version!.compareTo(a.version!));

  for (final release in candidates) {
    final asset = pickApkAsset(
      release.assets,
      supportedAbis: supportedAbis,
      previewBuild: previewBuild,
    );
    if (asset != null) return UpdateDecision(release: release, asset: asset);
  }
  if (candidates.isNotEmpty) {
    return UpdateDecision(release: candidates.first, incompatible: true);
  }
  return const UpdateDecision();
}

/// 查询/下载更新时抛出的、可直接展示给用户的错误。
class AppUpdateException implements Exception {
  const AppUpdateException(this.message, [this.args = const <Object?>[]]);

  /// 中文文案模板（与 `kEnExact` 词条键一致），UI 用 `tr(message, args)` 渲染。
  final String message;
  final List<Object?> args;

  @override
  String toString() => message;
}

/// 访问 GitHub Releases 并下载安装包。
///
/// 只用 `dart:io` 的 HttpClient（Android/iOS/桌面可用；Web 预览不支持，
/// 调用方需先用 `kIsWeb` 挡住）。
class AppUpdateService {
  AppUpdateService({HttpClient? client}) : _injected = client;

  final HttpClient? _injected;

  HttpClient _openClient() {
    return _injected ?? (HttpClient()..connectionTimeout = const Duration(seconds: 15));
  }

  /// 拉取仓库的 releases 列表（最新在前）。
  Future<List<AppRelease>> fetchReleases() async {
    final client = _openClient();
    try {
      final request = await client.getUrl(Uri.parse(kAppReleasesApiUrl));
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(HttpHeaders.userAgentHeader, 'TailPhone');
      request.headers.set('X-GitHub-Api-Version', '2022-11-28');
      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await response.transform(utf8.decoder).join();
      if (response.statusCode == 403) {
        throw const AppUpdateException('GitHub API 请求受限（未登录时每小时最多 60 次），请稍后再试。');
      }
      if (response.statusCode != 200) {
        throw AppUpdateException('查询 GitHub 失败（HTTP {0}）。', <Object?>[response.statusCode]);
      }
      final dynamic decoded;
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        throw const AppUpdateException('GitHub 返回了无法解析的数据。');
      }
      if (decoded is! List) {
        throw const AppUpdateException('GitHub 返回了无法解析的数据。');
      }
      final releases = decoded
          .whereType<Map>()
          .map((item) => AppRelease.fromJson(item.cast<String, dynamic>()))
          .toList(growable: false);
      if (releases.isEmpty) {
        throw const AppUpdateException('仓库还没有发布任何版本。');
      }
      return releases;
    } on AppUpdateException {
      rethrow;
    } on TimeoutException {
      throw const AppUpdateException('连接 GitHub 超时，请稍后重试。');
    } on SocketException {
      throw const AppUpdateException('无法连接 GitHub，请检查网络后重试。');
    } on HandshakeException {
      throw const AppUpdateException('无法连接 GitHub，请检查网络后重试。');
    } on HttpException {
      throw const AppUpdateException('无法连接 GitHub，请检查网络后重试。');
    } catch (_) {
      throw const AppUpdateException('查询更新失败。');
    } finally {
      if (_injected == null) client.close(force: true);
    }
  }

  /// 下载 [asset] 到 [directory]。返回已下载完成的文件。
  ///
  /// - 若目标文件已存在且大小与预期一致，直接复用（不重复消耗流量）。
  /// - 先写 `.part` 临时文件，大小与可选的 sha256 摘要校验都通过后才原子重命名。
  Future<File> downloadAsset({
    required AppReleaseAsset asset,
    required Directory directory,
    required void Function(int received, int total) onProgress,
  }) async {
    await directory.create(recursive: true);
    final safeName = asset.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final target = File('${directory.path}${Platform.pathSeparator}$safeName');
    if (asset.size > 0 && target.existsSync() && target.lengthSync() == asset.size) {
      onProgress(asset.size, asset.size);
      return target;
    }

    final part = File('${target.path}.part');
    final client = _openClient();
    IOSink? sink;
    try {
      final request = await client.getUrl(Uri.parse(asset.downloadUrl));
      request.headers.set(HttpHeaders.userAgentHeader, 'TailPhone');
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw AppUpdateException('下载安装包失败（HTTP {0}）。', <Object?>[response.statusCode]);
      }
      final total = (response.contentLength > 0 ? response.contentLength : asset.size);
      sink = part.openWrite();
      Digest? digest;
      final digestSink = ChunkedConversionSink<Digest>.withCallback((chunks) {
        if (chunks.isNotEmpty) digest = chunks.last;
      });
      final hasher = sha256.startChunkedConversion(digestSink);
      var received = 0;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          hasher.add(chunk);
          received += chunk.length;
          onProgress(received, total);
        }
      } on TimeoutException {
        throw const AppUpdateException('下载中断，请重试。');
      } on SocketException {
        throw const AppUpdateException('下载中断，请重试。');
      } on HttpException {
        throw const AppUpdateException('下载中断，请重试。');
      } catch (_) {
        throw const AppUpdateException('下载中断，请重试。');
      }
      await sink.flush();
      await sink.close();
      sink = null;
      hasher.close();

      if (asset.size > 0 && received != asset.size) {
        throw const AppUpdateException('安装包大小校验失败，请重试。');
      }
      final expected = _expectedSha256(asset.digest);
      if (expected != null && digest.toString() != expected) {
        throw const AppUpdateException('安装包校验失败，请重试。');
      }
      if (target.existsSync()) await target.delete();
      await part.rename(target.path);
      return target;
    } on AppUpdateException {
      rethrow;
    } on FileSystemException {
      throw const AppUpdateException('写入下载文件失败，请检查存储空间。');
    } catch (_) {
      throw const AppUpdateException('下载中断，请重试。');
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (await part.exists()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      if (_injected == null) client.close(force: true);
    }
  }

  static String? _expectedSha256(String digest) {
    final text = digest.trim().toLowerCase();
    if (text.startsWith('sha256:')) {
      final hex = text.substring('sha256:'.length);
      if (RegExp(r'^[0-9a-f]{64}$').hasMatch(hex)) return hex;
    }
    return null;
  }
}
