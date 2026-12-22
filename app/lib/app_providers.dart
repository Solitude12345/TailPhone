import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'domain/tailphone_controller.dart';

/// 在 `main()` 中用已经 `initialize()` 的控制器覆盖。
final appControllerProvider = ChangeNotifierProvider<TailPhoneController>(
  (ref) => throw StateError('TailPhoneController must be overridden at app startup.'),
);
