import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailphone/l10n/l10n.dart';
import 'package:tailphone/shared/components.dart';

void main() {
  final now = DateTime(2026, 12, 26, 19, 40, 0);

  setUpAll(() {
    AppL10n.setPreference(AppLanguage.zh);
    AppL10n.setDeviceLocale(const Locale('zh'));
  });

  test('同步状态在 60 秒内精确到秒', () {
    expect(syncRelativeTime(now, now: now), '1秒前');
    expect(syncRelativeTime(now.subtract(const Duration(seconds: 1)), now: now), '1秒前');
    expect(syncRelativeTime(now.subtract(const Duration(seconds: 30)), now: now), '30秒前');
    expect(syncRelativeTime(now.subtract(const Duration(seconds: 59)), now: now), '59秒前');
    expect(syncRelativeTime(now.add(const Duration(seconds: 5)), now: now), '1秒前');
  });

  test('同步状态在 1 小时内精确到分钟，更久沿用相对日期', () {
    expect(syncRelativeTime(now.subtract(const Duration(seconds: 60)), now: now), '1分钟前');
    expect(syncRelativeTime(now.subtract(const Duration(minutes: 5)), now: now), '5分钟前');
    expect(syncRelativeTime(now.subtract(const Duration(minutes: 59)), now: now), '59分钟前');
    expect(
      syncRelativeTime(now.subtract(const Duration(hours: 1, minutes: 5)), now: now),
      formatClock(now.subtract(const Duration(hours: 1, minutes: 5))),
    );
  });

  test('英文界面下也有对应译文', () {
    AppL10n.setPreference(AppLanguage.en);
    AppL10n.setDeviceLocale(const Locale('en'));
    addTearDown(() {
      AppL10n.setPreference(AppLanguage.zh);
      AppL10n.setDeviceLocale(const Locale('zh'));
    });
    expect(syncRelativeTime(now.subtract(const Duration(seconds: 30)), now: now), '30s ago');
    expect(syncRelativeTime(now.subtract(const Duration(minutes: 5)), now: now), '5 min ago');
  });
}
