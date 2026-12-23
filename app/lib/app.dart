import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app_providers.dart';
import 'domain/models.dart';
import 'domain/tailphone_controller.dart';
import 'l10n/l10n.dart';
import 'router.dart';
import 'theme/app_theme.dart';

class TailPhoneApp extends ConsumerStatefulWidget {
  const TailPhoneApp({super.key});

  @override
  ConsumerState<TailPhoneApp> createState() => _TailPhoneAppState();
}

class _TailPhoneAppState extends ConsumerState<TailPhoneApp> with WidgetsBindingObserver {
  TailPhoneController? _controller;
  late final void Function() _openCallScreenHandler = _openCallScreen;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _syncDeviceLocale(WidgetsBinding.instance.platformDispatcher.locale);
    AppL10n.deviceLocale.addListener(_onLocaleChanged);
    AppL10n.preference.addListener(_onLocaleChanged);
    // 控制器收到通知内接听的来电动作后，通过这个回调程序化进入通话页。
    _controller = ref.read(appControllerProvider);
    _controller!.onOpenCallScreen = _openCallScreenHandler;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AppL10n.deviceLocale.removeListener(_onLocaleChanged);
    AppL10n.preference.removeListener(_onLocaleChanged);
    if (_controller?.onOpenCallScreen == _openCallScreenHandler) {
      _controller?.onOpenCallScreen = null;
    }
    super.dispose();
  }

  void _onLocaleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    final locale = WidgetsBinding.instance.platformDispatcher.locale;
    _syncDeviceLocale(locale);
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // 恢复时刷新应用锁/通知状态，并 pull 可能在后台错过的来电动作。
      unawaited(ref.read(appControllerProvider).onAppResumed());
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // 后台停止周期刷新与延迟测量，只保留事件轮询接收短信/来电通知。
      ref.read(appControllerProvider).onAppPaused();
    }
  }

  void _openCallScreen() {
    if (!mounted) return;
    final router = ref.read(routerProvider);
    // setter 可能在 build/initState 期间触发，推迟到帧后再导航，避免 build 中通知路由。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) router.go('/client/call');
    });
  }

  void _syncDeviceLocale(Locale locale) => AppL10n.setDeviceLocale(locale);

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final router = ref.watch(routerProvider);
    final themeMode = switch (controller.themePreference) {
      ThemePreference.system => ThemeMode.system,
      ThemePreference.light => ThemeMode.light,
      ThemePreference.dark => ThemeMode.dark,
    };
    // 语言偏好由控制器在 initialize()/setLanguagePreference() 中同步到 AppL10n；
    // 这里只读取当前生效语言，避免每次重建覆盖外部（含测试）设置。
    return AppL10nScope.notifying(
      notifier: AppL10n.revision,
      child: MaterialApp.router(
      title: 'TailPhone',
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      theme: TailPhoneTheme.light(),
      darkTheme: TailPhoneTheme.dark(),
      themeMode: themeMode,
      locale: AppL10n.materialLocale,
      supportedLocales: const [Locale('zh'), Locale('en')],
      localeListResolutionCallback: AppL10n.resolveLocaleList,
      localeResolutionCallback: AppL10n.resolveLocale,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: (context, child) {
        final content = child ?? const SizedBox.shrink();
        if (!controller.endingCover) return content;
        // 通知内接听的通话结束后，原生遮罩是主边界；这里是 Dart 侧的防御纵深：
        // 在原生回锁/退后台完成前，绝不让已结束通话或跳转中的页面露出任何一帧。
        return Stack(
          fit: StackFit.expand,
          children: [
            content,
            const AbsorbPointer(child: ColoredBox(color: Color(0xFF061A18))),
          ],
        );
      },
      ),
    );
  }
}
