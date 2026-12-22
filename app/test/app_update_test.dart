import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tailphone/l10n/en_strings.dart';
import 'package:tailphone/settings/about_page.dart';
import 'package:tailphone/settings/app_build_info.dart';
import 'package:tailphone/settings/app_update_service.dart';
import 'package:tailphone/settings/help_content.dart';

AppReleaseAsset _asset(String name, {int size = 100}) => AppReleaseAsset(
  name: name,
  downloadUrl: 'https://example.invalid/$name',
  size: size,
);

AppRelease _release(
  String tag, {
  bool prerelease = false,
  bool draft = false,
  List<AppReleaseAsset> assets = const <AppReleaseAsset>[],
}) => AppRelease(
  tagName: tag,
  name: 'TailPhone $tag',
  body: 'notes',
  htmlUrl: 'https://github.com/$kAppGithubRepo/releases/tag/$tag',
  publishedAt: DateTime.utc(2026, 1, 1),
  prerelease: prerelease,
  draft: draft,
  assets: assets,
);

void main() {
  group('AppVersion', () {
    test('parses tag and filename forms', () {
      expect(AppVersion.tryParse('v0.2.0')!.toString(), '0.2.0');
      expect(AppVersion.tryParse('TailPhone-v1.10.3')!.toString(), '1.10.3');
      expect(AppVersion.tryParse('release-0.2.0-beta.1')!.toString(), '0.2.0-beta.1');
      expect(AppVersion.tryParse('0.1.0'), isNotNull);
      expect(AppVersion.tryParse('no version here'), isNull);
      expect(AppVersion.tryParse('v1.2'), isNull);
    });

    test('compares numerically, not lexicographically', () {
      expect(AppVersion.tryParse('0.10.0')!.compareTo(AppVersion.tryParse('0.2.0')!), greaterThan(0));
      expect(AppVersion.tryParse('1.0.0')!.compareTo(AppVersion.tryParse('0.99.99')!), greaterThan(0));
    });

    test('pre-release follows SemVer precedence', () {
      final release = AppVersion.tryParse('0.2.0')!;
      final beta = AppVersion.tryParse('0.2.0-beta.1')!;
      expect(release.compareTo(beta), greaterThan(0));
      expect(beta.compareTo(release), lessThan(0));
      expect(beta.compareTo(AppVersion.tryParse('0.2.0-beta.2')!), lessThan(0));
      expect(AppVersion.tryParse('0.2.0-beta.2')!.compareTo(AppVersion.tryParse('0.2.0-beta.10')!), lessThan(0));
      expect(AppVersion.tryParse('1.0.0-alpha')!.compareTo(AppVersion.tryParse('1.0.0-alpha.1')!), lessThan(0));
    });
  });

  group('asset matching', () {
    test('identifies ABI and build-type tags in file names', () {
      expect(abiTagOf('TailPhone-0.2.0-arm64-v8a-real.apk'), 'arm64-v8a');
      expect(abiTagOf('app-arm64-v8a-release.apk'), 'arm64-v8a');
      expect(abiTagOf('app-armeabi-v7a-debug.apk'), 'armeabi-v7a');
      expect(abiTagOf('app-x86_64-real.apk'), 'x86_64');
      expect(abiTagOf('app-release.apk'), isNull);
      expect(buildTypeTagOf('TailPhone-0.2.0-arm64-v8a-demo.apk'), 'demo');
      expect(buildTypeTagOf('TailPhone-0.2.0-arm64-v8a-real.apk'), 'real');
      expect(buildTypeTagOf('app-release.apk'), 'real');
      expect(buildTypeTagOf('TailPhone-0.2.0-arm64-v8a.apk'), isNull);
    });

    test('picks production asset for production build and demo asset for preview build', () {
      final assets = <AppReleaseAsset>[
        _asset('TailPhone-0.2.0-arm64-v8a-demo.apk'),
        _asset('TailPhone-0.2.0-arm64-v8a-real.apk'),
        _asset('TailPhone-0.2.0-x86_64-real.apk'),
        _asset('TailPhone-0.2.0-arm64-v8a-real.apk.sha256'),
      ];
      expect(
        pickApkAsset(assets, supportedAbis: const <String>['arm64-v8a'], previewBuild: false)!.name,
        'TailPhone-0.2.0-arm64-v8a-real.apk',
      );
      expect(
        pickApkAsset(assets, supportedAbis: const <String>['arm64-v8a'], previewBuild: true)!.name,
        'TailPhone-0.2.0-arm64-v8a-demo.apk',
      );
      expect(
        pickApkAsset(assets, supportedAbis: const <String>['x86_64'], previewBuild: false)!.name,
        'TailPhone-0.2.0-x86_64-real.apk',
      );
      expect(pickApkAsset(assets, supportedAbis: const <String>['x86'], previewBuild: false), isNull);
    });

    test('falls back to untagged assets and rejects wrong-type-only assets', () {
      final generic = <AppReleaseAsset>[_asset('TailPhone-0.2.0.apk')];
      expect(
        pickApkAsset(generic, supportedAbis: const <String>['arm64-v8a'], previewBuild: false)!.name,
        'TailPhone-0.2.0.apk',
      );
      expect(
        pickApkAsset(generic, supportedAbis: const <String>['arm64-v8a'], previewBuild: true)!.name,
        'TailPhone-0.2.0.apk',
      );

      final demoOnly = <AppReleaseAsset>[_asset('TailPhone-0.2.0-arm64-v8a-demo.apk')];
      expect(pickApkAsset(demoOnly, supportedAbis: const <String>['arm64-v8a'], previewBuild: false), isNull);
      expect(pickApkAsset(demoOnly, supportedAbis: const <String>['arm64-v8a'], previewBuild: true), isNotNull);

      // 带 ABI 标签的精确匹配优先于不带标签的通用包。
      final mixed = <AppReleaseAsset>[
        _asset('TailPhone-0.2.0.apk'),
        _asset('TailPhone-0.2.0-arm64-v8a-real.apk'),
      ];
      expect(
        pickApkAsset(mixed, supportedAbis: const <String>['arm64-v8a'], previewBuild: false)!.name,
        'TailPhone-0.2.0-arm64-v8a-real.apk',
      );
    });
  });

  group('decideUpdate', () {
    test('production build ignores pre-releases; preview build accepts them', () {
      final releases = <AppRelease>[
        _release('v0.3.0', prerelease: true, assets: <AppReleaseAsset>[
          _asset('TailPhone-0.3.0-arm64-v8a-demo.apk'),
          _asset('TailPhone-0.3.0-arm64-v8a-real.apk'),
        ]),
        _release('v0.2.0', assets: <AppReleaseAsset>[
          _asset('TailPhone-0.2.0-arm64-v8a-real.apk'),
          _asset('TailPhone-0.2.0-arm64-v8a-demo.apk'),
        ]),
      ];
      const current = AppVersion(0, 1, 0);

      final prod = decideUpdate(
        releases: releases,
        current: current,
        supportedAbis: const <String>['arm64-v8a'],
        previewBuild: false,
      );
      expect(prod.release!.tagName, 'v0.2.0');
      expect(prod.asset!.name, 'TailPhone-0.2.0-arm64-v8a-real.apk');

      final preview = decideUpdate(
        releases: releases,
        current: current,
        supportedAbis: const <String>['arm64-v8a'],
        previewBuild: true,
      );
      expect(preview.release!.tagName, 'v0.3.0');
      expect(preview.asset!.name, 'TailPhone-0.3.0-arm64-v8a-demo.apk');
    });

    test('reports up to date and skips drafts/older/equal versions', () {
      final releases = <AppRelease>[
        _release('v0.2.0', draft: true, assets: <AppReleaseAsset>[_asset('TailPhone-0.2.0-arm64-v8a-real.apk')]),
        _release('v0.1.0', assets: <AppReleaseAsset>[_asset('TailPhone-0.1.0-arm64-v8a-real.apk')]),
      ];
      final decision = decideUpdate(
        releases: releases,
        current: const AppVersion(0, 1, 0),
        supportedAbis: const <String>['arm64-v8a'],
        previewBuild: false,
      );
      expect(decision.hasUpdate, isFalse);
      expect(decision.asset, isNull);
    });

    test('flags incompatible when newer release has no matching asset', () {
      final releases = <AppRelease>[
        _release('v0.2.0', assets: <AppReleaseAsset>[_asset('TailPhone-0.2.0-x86_64-real.apk')]),
      ];
      final decision = decideUpdate(
        releases: releases,
        current: const AppVersion(0, 1, 0),
        supportedAbis: const <String>['arm64-v8a'],
        previewBuild: false,
      );
      expect(decision.hasUpdate, isTrue);
      expect(decision.incompatible, isTrue);
      expect(decision.asset, isNull);
    });

    test('keeps scanning lower releases when the newest has no compatible asset', () {
      final releases = <AppRelease>[
        _release('v0.2.0', assets: <AppReleaseAsset>[_asset('TailPhone-0.2.0-x86_64-real.apk')]),
        _release('v0.1.5', assets: <AppReleaseAsset>[_asset('TailPhone-0.1.5-arm64-v8a-real.apk')]),
      ];
      final decision = decideUpdate(
        releases: releases,
        current: const AppVersion(0, 1, 0),
        supportedAbis: const <String>['arm64-v8a'],
        previewBuild: false,
      );
      expect(decision.release!.tagName, 'v0.1.5');
      expect(decision.asset!.name, 'TailPhone-0.1.5-arm64-v8a-real.apk');
    });
  });

  group('AppBuildInfo', () {
    test('fromMap keeps native fields and falls back safely', () {
      final info = AppBuildInfo.fromMap(const <String, Object?>{
        'ok': true,
        'versionName': '1.2.3',
        'versionCode': 42,
        'packageName': 'app.tailphone.direct',
        'isDebuggable': true,
        'abis': <Object?>['arm64-v8a', 'armeabi-v7a'],
        'sdkInt': 36,
        'deviceModel': 'Pixel',
        'manufacturer': 'Google',
        'updateCacheDir': '/data/user/0/app.tailphone.direct/cache/updates',
      });
      expect(info.versionName, '1.2.3');
      expect(info.versionCode, 42);
      expect(info.abis, <String>['arm64-v8a', 'armeabi-v7a']);
      expect(info.canInstallUpdates, isTrue);

      final fallback = AppBuildInfo.fromMap(const <String, Object?>{});
      expect(fallback.versionName, kAppVersionName);
      expect(fallback.versionCode, kAppVersionCode);
      expect(fallback.abis, contains('arm64-v8a'));
      expect(fallback.canInstallUpdates, isFalse);
    });
  });

  test('compile-time version constants match pubspec.yaml', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final match = RegExp(r'^version:\s*([^\s+]+)\+(\d+)\s*$', multiLine: true).firstMatch(pubspec);
    expect(match, isNotNull, reason: 'pubspec.yaml 缺少 version: x.y.z+n 行');
    expect(match!.group(1), kAppVersionName);
    expect(int.parse(match.group(2)!), kAppVersionCode);
  });

  test('help/about content has English entries and translates cleanly', () {
    final strings = <String>[
      kHelpIntro,
      for (final section in kHelpSections) ...<String>[section.title, ...section.paragraphs],
      ...kAboutFeatureLines,
      ...kAboutSecurityLines,
      ...kAboutLicenseLines,
    ];
    final missing = <String>[];
    for (final text in strings) {
      final english = kEnExact[text];
      if (english == null || RegExp(r'[\u4e00-\u9fff]').hasMatch(english)) missing.add(text);
    }
    expect(missing, isEmpty, reason: '缺少英文词条或译文仍含中文：$missing');
  });
}
