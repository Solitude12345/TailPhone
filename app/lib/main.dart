import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'app_providers.dart';
import 'domain/native_bridge.dart';
import 'domain/store.dart';
import 'domain/tailphone_controller.dart';
import 'l10n/l10n.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 默认跟随手机系统语言；只有简体中文与英文两种界面语言。
  AppL10n.setDeviceLocale(WidgetsBinding.instance.platformDispatcher.locale);
  final store = await SharedPreferencesStore.open();

  // 预览构建默认启用本地模拟数据；正式 release Android 构建默认连接原生桥。
  // 可用 --dart-define=TAILPHONE_DEMO=true|false 显式覆盖。
  const configuredDemo = String.fromEnvironment('TAILPHONE_DEMO', defaultValue: 'auto');
  final useDemo = configuredDemo == 'true' ||
      (configuredDemo != 'false' && (kIsWeb || !kReleaseMode));
  final nativeBridge = useDemo || kIsWeb ? DemoNativeBridge() : ChannelNativeBridge();
  final controller = TailPhoneController(
    store: store,
    nativeBridge: nativeBridge,
    demoMode: useDemo,
  );
  // 先挂 nativeCallAction 推送处理，再初始化；初始化里也会 consume 一次兜底。
  controller.bindNativePushHandler();
  await controller.initialize();
  // push 可能早于 handler 注册 / 初始化完成，初始化后再主动拉一次 one-shot pending。
  await controller.consumePendingCallAction();

  runApp(
    ProviderScope(
      overrides: [appControllerProvider.overrideWith((ref) => controller)],
      child: const TailPhoneApp(),
    ),
  );
}
