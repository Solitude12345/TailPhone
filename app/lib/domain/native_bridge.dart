import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Flutter 只通过这个窄接口调用原生；媒体 PCM 与节点私钥从不经过这里。
abstract class NativeBridge {
  bool get available;

  Future<Map<String, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]);
}

/// 可选能力：支持原生→Dart 来电通知动作推送（`nativeCallAction`）的桥。
///
/// 单独拆接口是为了不破坏只实现 [NativeBridge] 的预览桥与其它桥实现；
/// 控制器通过类型判断启用。推送可能早于注册，调用方仍需用 `consumeCallAction` 拉取兜底。
abstract class CallActionPushSupport {
  void setCallActionPushHandler(Future<void> Function(Map<String, Object?> args)? handler);
}

class ChannelNativeBridge implements NativeBridge, CallActionPushSupport {
  ChannelNativeBridge() : _channel = const MethodChannel('app.tailphone.direct/native') {
    _channel.setMethodCallHandler(_onMethodCall);
  }

  final MethodChannel _channel;
  bool _available = true;
  Future<void> Function(Map<String, Object?> args)? _callActionPushHandler;
  Map<String, Object?>? _earlyCallAction;

  Future<void> _onMethodCall(MethodCall call) async {
    if (call.method != 'nativeCallAction') return;
    final raw = call.arguments;
    if (raw is! Map) return;
    final args = raw.map((key, value) => MapEntry(key.toString(), value));
    final handler = _callActionPushHandler;
    if (handler == null) {
      // handler 注册前收到的推送先暂存；注册时补投一次，避免冷启动漏接听。
      _earlyCallAction = args;
      return;
    }
    await handler(args);
  }

  @override
  void setCallActionPushHandler(Future<void> Function(Map<String, Object?> args)? handler) {
    _callActionPushHandler = handler;
    final early = _earlyCallAction;
    _earlyCallAction = null;
    if (handler != null && early != null) {
      // 立即补投（不等下一帧）；单次动作处理失败不应影响通道后续推送。
      unawaited(handler(early).catchError((Object _) {}));
    }
  }

  @override
  bool get available => _available;

  @override
  Future<Map<String, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (!_available || kIsWeb) return null;
    try {
      final raw = await _channel.invokeMethod<Object?>(method, arguments);
      if (raw is Map) {
        return raw.map((key, value) => MapEntry(key.toString(), value));
      }
      return <String, Object?>{'value': raw};
    } on MissingPluginException {
      _available = false;
      return null;
    } on PlatformException catch (error) {
      return <String, Object?>{
        'ok': false,
        'code': error.code,
        'message': error.message,
      };
    }
  }
}

/// 预览/测试后端：不声称连接了真实电话桥；只让 UI 在没有设备的环境下可操作。
class DemoNativeBridge implements NativeBridge {
  @override
  bool get available => false;

  @override
  Future<Map<String, Object?>?> invoke(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    return null;
  }
}
