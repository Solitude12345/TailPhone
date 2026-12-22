import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter/painting.dart' show BoxFit, FittedSizes, applyBoxFit;

/// 一次触摸映射的结果。
///
/// [x]/[y] 是发给被控端的归一化坐标（始终 clamp 到 0..1）；[inside] 表示原始触点
/// 是否落在画面内容矩形内——黑边（letterbox）内的按下会被标记为 outside，
/// 界面据此决定是否真的下发。
class RemoteTouchPoint {
  const RemoteTouchPoint({
    required this.x,
    required this.y,
    required this.inside,
  });

  final double x;
  final double y;
  final bool inside;
}

/// 计算 `BoxFit.contain` 下内容矩形在 [viewport] 中的位置（letterbox 黑边）。
///
/// 画面按 [contentAspect]（宽/高）等比缩放并居中；非法宽高比回退 3:4，
/// 避免除零导致 NaN 布局。
Rect remoteContentRect({
  required Size viewport,
  required double contentAspect,
  BoxFit fit = BoxFit.contain,
}) {
  final aspect = (contentAspect.isFinite && contentAspect > 0) ? contentAspect : 3 / 4;
  final source = Size(aspect, 1);
  final FittedSizes fitted = applyBoxFit(fit, source, viewport);
  final dest = fitted.destination;
  final dx = (viewport.width - dest.width) / 2;
  final dy = (viewport.height - dest.height) / 2;
  return Rect.fromLTWH(dx, dy, dest.width, dest.height);
}

/// 把画面内的本地坐标映射成 0..1 归一化坐标。
///
/// 触点落在黑边上时仍会返回 clamp 后的坐标，但 [RemoteTouchPoint.inside] 为 false；
/// 调用方可以据此跳过发送（MVP 行为）或选择发送 clamp 结果。
RemoteTouchPoint mapRemoteTouch({
  required Offset local,
  required Rect contentRect,
  bool clampToContent = true,
}) {
  final width = contentRect.width;
  final height = contentRect.height;
  if (width <= 0 || height <= 0) {
    return const RemoteTouchPoint(x: 0, y: 0, inside: false);
  }
  final rawX = (local.dx - contentRect.left) / width;
  final rawY = (local.dy - contentRect.top) / height;
  final inside = rawX >= 0 && rawX <= 1 && rawY >= 0 && rawY <= 1;
  if (!clampToContent) {
    return RemoteTouchPoint(x: rawX, y: rawY, inside: inside);
  }
  return RemoteTouchPoint(
    x: rawX.clamp(0.0, 1.0),
    y: rawY.clamp(0.0, 1.0),
    inside: inside,
  );
}
