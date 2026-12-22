import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tailphone/domain/models.dart';
import 'package:tailphone/l10n/l10n.dart';

/// 节点身份保护三态的回归测试。
///
/// 这些文案是通过 `TpText` 的**变量**渲染的（`identityProtectionLabel`），
/// 静态扫描（`l10n_coverage_test`）看不到它们，所以必须在这里单独断言：
/// - 三态必须互不相同：`unavailable` 是已确认的故障，不能和「尚未探测」共用「未知」；
/// - 每个标签在英文界面都要能翻译干净；
/// - `copyWith` 必须能携带（并能清空）新增的 `identityError`。
void main() {
  setUpAll(() {
    AppL10n.setPreference(AppLanguage.en);
    AppL10n.setDeviceLocale(const Locale('en'));
  });

  test('三态标签互不相同，且 unavailable 不是「未知」', () {
    const keystore = TailnetStatus(identityProtection: 'keystore');
    const software = TailnetStatus(identityProtection: 'software-file');
    const unavailable = TailnetStatus(identityProtection: 'unavailable');
    const unknown = TailnetStatus();

    expect(keystore.identityProtectionLabel, 'Keystore 保护');
    expect(software.identityProtectionLabel, '软件文件（Keystore 不可用）');
    expect(unavailable.identityProtectionLabel, '身份不可用');
    expect(unknown.identityProtectionLabel, '未知');
    expect(
      {
        keystore.identityProtectionLabel,
        software.identityProtectionLabel,
        unavailable.identityProtectionLabel,
        unknown.identityProtectionLabel,
      }.length,
      4,
      reason: '四种状态必须能区分开',
    );

    expect(keystore.identityProtectedByKeystore, isTrue);
    expect(unavailable.identityUnavailable, isTrue);
    expect(unknown.identityUnavailable, isFalse);
    expect(keystore.identityNeedsAttention, isFalse);
    expect(software.identityNeedsAttention, isTrue);
    expect(unavailable.identityNeedsAttention, isTrue);
    expect(
      const TailnetStatus(identityProtection: 'keystore', identityMigrationIncomplete: true)
          .identityNeedsAttention,
      isTrue,
      reason: '明文身份文件残留同样需要用户处理',
    );
  });

  test('标签在英文界面都能翻译干净', () {
    final cjk = RegExp(r'[\u4e00-\u9fff]');
    for (final protection in const ['keystore', 'software-file', 'unavailable', '']) {
      final label = AppL10n.tr(TailnetStatus(identityProtection: protection).identityProtectionLabel);
      expect(cjk.hasMatch(label), isFalse, reason: '$protection -> $label');
    }
    expect(
      AppL10n.tr(const TailnetStatus(identityProtection: 'unavailable').identityProtectionLabel),
      'Identity unavailable',
    );
  });

  test('copyWith 携带并能清空 identityError / identityMigrationIncomplete', () {
    const base = TailnetStatus(identityProtection: 'keystore');
    final withError = base.copyWith(identityError: 'boom', identityMigrationIncomplete: true);
    expect(withError.identityError, 'boom');
    expect(withError.identityMigrationIncomplete, isTrue);
    final cleared = withError.copyWith(identityError: '');
    expect(cleared.identityError, '');
    expect(cleared.identityMigrationIncomplete, isTrue);
    expect(cleared.identityProtection, 'keystore');
  });
}
