/// 编译期版本常量，必须与 `pubspec.yaml` 的 `version:`（`name+build`）保持一致。
/// 有单元测试校验两者一致，改版本号时请一起改。
const String kAppVersionName = '0.2.0';
const int kAppVersionCode = 2;

/// 更新数据源：项目自己的 GitHub 仓库 Releases。
const String kAppGithubRepo = 'Solitude12345/TailPhone';
const String kAppGithubUrl = 'https://github.com/$kAppGithubRepo';
const String kAppReleasesUrl = 'https://github.com/$kAppGithubRepo/releases';
const String kAppReleasesApiUrl =
    'https://api.github.com/repos/$kAppGithubRepo/releases?per_page=30';

/// 应用构建信息：来自原生的 PackageManager（`getAppInfo`），取不到时退回编译期常量。
///
/// 更新匹配要用到其中的 `versionName`（当前版本）、`abis`（CPU 架构）与
/// `updateCacheDir`（下载落盘目录）；"构建类型" 由 Dart 侧的 `isDemo` 决定。
class AppBuildInfo {
  const AppBuildInfo({
    required this.versionName,
    required this.versionCode,
    required this.packageName,
    required this.isDebuggable,
    required this.abis,
    required this.sdkInt,
    required this.deviceModel,
    required this.manufacturer,
    required this.updateCacheDir,
  });

  final String versionName;
  final int versionCode;
  final String packageName;
  final bool isDebuggable;
  final List<String> abis;
  final int sdkInt;
  final String deviceModel;
  final String manufacturer;
  final String updateCacheDir;

  /// 原生桥不可用（演示/Web 预览）时的兜底：版本取编译期常量，更新目录为空表示
  /// 当前环境不支持应用内下载与安装。
  static const AppBuildInfo fallback = AppBuildInfo(
    versionName: kAppVersionName,
    versionCode: kAppVersionCode,
    packageName: 'app.tailphone.direct',
    isDebuggable: false,
    abis: <String>['arm64-v8a'],
    sdkInt: 0,
    deviceModel: '',
    manufacturer: '',
    updateCacheDir: '',
  );

  /// 当前环境是否支持应用内下载并安装更新（需要原生提供的缓存目录）。
  bool get canInstallUpdates => updateCacheDir.isNotEmpty;

  /// 解析 `getAppInfo` 的原生返回值。缺失或类型不符的字段用兜底值，不抛异常。
  factory AppBuildInfo.fromMap(Map<String, Object?> map) {
    final rawAbis = map['abis'];
    final abis = rawAbis is List
        ? rawAbis.map((value) => value.toString()).where((value) => value.isNotEmpty).toList(growable: false)
        : const <String>[];
    return AppBuildInfo(
      versionName: (map['versionName'] as String?)?.trim().isNotEmpty == true
          ? (map['versionName'] as String).trim()
          : kAppVersionName,
      versionCode: map['versionCode'] is num ? (map['versionCode'] as num).toInt() : kAppVersionCode,
      packageName: (map['packageName'] as String?)?.trim().isNotEmpty == true
          ? (map['packageName'] as String).trim()
          : fallback.packageName,
      isDebuggable: map['isDebuggable'] == true,
      abis: abis.isEmpty ? fallback.abis : abis,
      sdkInt: map['sdkInt'] is num ? (map['sdkInt'] as num).toInt() : 0,
      deviceModel: (map['deviceModel'] as String?)?.trim() ?? '',
      manufacturer: (map['manufacturer'] as String?)?.trim() ?? '',
      updateCacheDir: (map['updateCacheDir'] as String?)?.trim() ?? '',
    );
  }
}
