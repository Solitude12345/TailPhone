import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../shared/components.dart';

class PairScanPage extends ConsumerStatefulWidget {
  const PairScanPage({super.key});

  @override
  ConsumerState<PairScanPage> createState() => _PairScanPageState();
}

class _PairScanPageState extends ConsumerState<PairScanPage> {
  late final MobileScannerController _scanner;
  bool _handling = false;
  bool _torchOn = false;

  @override
  void initState() {
    super.initState();
    _scanner = MobileScannerController(
      detectionSpeed: DetectionSpeed.noDuplicates,
      formats: const [BarcodeFormat.qrCode],
    );
  }

  @override
  void dispose() {
    unawaited(_scanner.dispose());
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_handling) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw != null && raw.trim().isNotEmpty) {
        unawaited(_pair(raw));
        return;
      }
    }
  }

  Future<void> _pair(String payload) async {
    if (_handling) return;
    setState(() => _handling = true);
    CommandResult result;
    try {
      result = await ref.read(appControllerProvider).pairHost(payload.trim());
    } catch (_) {
      result = const CommandResult.blocked('pair_failed', '配对失败。');
    }
    if (!mounted) return;
    setState(() => _handling = false);
    showTpSnack(context, result.message ?? (result.ok ? '配对完成。' : '配对失败。'), error: !result.ok);
    if (result.ok) {
      try {
        await _scanner.stop();
      } catch (_) {
        // 相机可能尚未启动或已释放；配对结果不受影响。
      }
      if (mounted) {
        if (context.canPop()) {
          context.pop();
        } else {
          context.go('/client/devices');
        }
      }
    } else {
      // noDuplicates 会记住刚才识别到的码；失败后必须重启相机流，用户才能直接重试。
      await _restartScanner();
    }
  }

  Future<void> _restartScanner() async {
    try {
      await _scanner.stop();
    } catch (_) {
      // 相机可能已经停止。
    }
    if (!mounted) return;
    try {
      await _scanner.start();
    } catch (_) {
      // 保留页面，用户仍可返回后重新进入。
    }
  }

  Future<void> _pastePayload() async {
    final input = TextEditingController();
    final raw = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const TpText('粘贴配对码'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const TpText('相机不可用或二维码在另一块屏幕上时，可以把被控端导出的配对内容粘贴到这里。'),
              const SizedBox(height: 12),
              TextField(
                controller: input,
                autofocus: true,
                minLines: 3,
                maxLines: 6,
                style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 11.5),
                decoration: const InputDecoration(hintText: '{"v":3,"hostId":...}'),
              ),
              const SizedBox(height: 8),
              TpText(
                '配对凭据只会发送给原生配对接口，不会写入日志。',
                style: Theme.of(dialogContext).textTheme.bodySmall,
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: const TpText('取消')),
            FilledButton(onPressed: () => Navigator.of(dialogContext).pop(input.text), child: const TpText('开始配对')),
          ],
        );
      },
    );
    input.dispose();
    if (raw != null && raw.trim().isNotEmpty && mounted) {
      await _pair(raw);
    }
  }

  Future<void> _demoPair() async {
    final now = DateTime.now();
    final payload = jsonEncode({
      'v': 3,
      'hostId': 'studio',
      'nodeId': 'n_studio_demo_4410',
      'addr': '100.64.12.35:8443',
      'secret': 'tailphone-preview-${now.millisecondsSinceEpoch}',
      'exp': now.add(const Duration(minutes: 2)).millisecondsSinceEpoch,
    });
    await _pair(payload);
  }

  Future<void> _toggleTorch() async {
    try {
      await _scanner.toggleTorch();
      if (mounted) setState(() => _torchOn = !_torchOn);
    } catch (_) {
      if (mounted) showTpSnack(context, '当前相机不支持手电筒控制。', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF04110F),
        body: Stack(
          fit: StackFit.expand,
          children: [
            MobileScanner(
              controller: _scanner,
              onDetect: _onDetect,
              fit: BoxFit.cover,
              placeholderBuilder: (context) => const ColoredBox(
                color: Color(0xFF071C19),
                child: Center(child: CircularProgressIndicator(color: Color(0xFF64E8CF))),
              ),
              errorBuilder: (context, error) => const _CameraUnavailable(),
            ),
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: [0, 0.24, 0.62, 1],
                    colors: [Color(0xD9001310), Color(0x33001310), Color(0x22001310), Color(0xE6001310)],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                    child: Row(
                      children: [
                        SoftIconButton(
                          icon: Icons.arrow_back_rounded,
                          tooltip: '返回设备列表',
                          onDark: true,
                          onPressed: () => context.canPop() ? context.pop() : context.go('/client/devices'),
                        ),
                        const SizedBox(width: 12),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TpText(
                                '添加备用机',
                                style: TextStyle(
                                  fontFamily: 'Manrope',
                                  fontFamilyFallback: ['NotoSansSC'],
                                  fontSize: 21,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(height: 2),
                              TpText(
                                '扫描被控手机上的限时配对码',
                                style: TextStyle(fontSize: 11.5, color: Color(0xFFB1D2CA)),
                              ),
                            ],
                          ),
                        ),
                        const TpBadge('协议 v3', tone: TpBadgeTone.onDark, icon: Icons.verified_user_outlined, dense: true),
                      ],
                    ),
                  ),
                  Expanded(
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Container(
                                width: 236,
                                height: 236,
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(32),
                                  border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
                                ),
                                child: CustomPaint(
                                  painter: _ScanCornersPainter(
                                    color: _handling ? const Color(0xFFFFBD68) : const Color(0xFF64E8CF),
                                  ),
                                ),
                              ),
                              Positioned(
                                right: -12,
                                top: 12,
                                child: SoftIconButton(
                                  icon: _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
                                  tooltip: _torchOn ? '关闭手电筒' : '打开手电筒',
                                  onDark: true,
                                  size: 42,
                                  onPressed: _toggleTorch,
                                ),
                              ),
                              if (_handling)
                                const Positioned.fill(
                                  child: Center(
                                    child: SizedBox(
                                      width: 34,
                                      height: 34,
                                      child: CircularProgressIndicator(strokeWidth: 2.6, color: Color(0xFF64E8CF)),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          TpText(
                            _handling ? '正在校验证书与一次性凭据…' : '将二维码放入框内',
                            style: const TextStyle(
                              fontFamily: 'Manrope',
                              fontFamilyFallback: ['NotoSansSC'],
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 5),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 28),
                            child: TpText(
                              '配对码只包含访问地址与随机凭据，不含 Tailnet 私钥。',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, height: 1.5, color: Color(0xFFA7C9C1)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 520),
                        child: Container(
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0C2824).withValues(alpha: 0.94),
                            borderRadius: BorderRadius.circular(26),
                            border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
                            boxShadow: const [BoxShadow(color: Color(0x66000000), blurRadius: 30, offset: Offset(0, 12))],
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Row(
                                children: [
                                  Icon(Icons.lock_outline_rounded, size: 16, color: Color(0xFF64E8CF)),
                                  SizedBox(width: 7),
                                  Expanded(
                                    child: TpText(
                                      '2 分钟内有效 · 被控端仍需确认',
                                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700, color: Colors.white),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              TpText(
                                '扫描只提交配对请求。被控手机核对设备名称、公钥与授权范围后，授权才会生效。',
                                style: const TextStyle(fontSize: 12, height: 1.55, color: Color(0xFFA5C9C0)),
                              ),
                              const SizedBox(height: 13),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: _handling ? null : _pastePayload,
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: Colors.white,
                                        side: BorderSide(color: Colors.white.withValues(alpha: 0.2)),
                                        minimumSize: const Size(0, 46),
                                        padding: const EdgeInsets.symmetric(horizontal: 10),
                                      ),
                                      icon: const Icon(Icons.content_paste_rounded, size: 16),
                                      label: const TpText('粘贴配对码', style: TextStyle(fontSize: 13)),
                                    ),
                                  ),
                                  if (controller.isDemo) ...[
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: FilledButton.icon(
                                        key: const ValueKey('demo-scan-button'),
                                        onPressed: _handling ? null : _demoPair,
                                        style: FilledButton.styleFrom(
                                          backgroundColor: const Color(0xFF64E8CF),
                                          foregroundColor: const Color(0xFF062A24),
                                          minimumSize: const Size(0, 46),
                                          padding: const EdgeInsets.symmetric(horizontal: 10),
                                        ),
                                        icon: const Icon(Icons.qr_code_2_rounded, size: 17),
                                        label: const TpText('模拟扫描', style: TextStyle(fontSize: 13)),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (controller.isDemo) ...[
                                const SizedBox(height: 9),
                                const TpText(
                                  '预览模式：模拟扫描会添加一台“新备用机”（Pixel 9 / 中国移动）。',
                                  style: TextStyle(fontSize: 10.8, height: 1.45, color: Color(0xFF7FAEA4)),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CameraUnavailable extends StatelessWidget {
  const _CameraUnavailable();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFF071C19),
      child: Center(
        child: Padding(
          padding: EdgeInsets.only(bottom: 180),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.no_photography_outlined, size: 42, color: Color(0xFF7FAEA4)),
              SizedBox(height: 12),
              TpText(
                '相机暂不可用',
                style: TextStyle(
                  fontFamily: 'Manrope',
                  fontFamilyFallback: ['NotoSansSC'],
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
              SizedBox(height: 6),
              TpText(
                '请允许相机权限，或使用下方的“粘贴配对码”。',
                style: TextStyle(fontSize: 12, color: Color(0xFFA5C9C0)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ScanCornersPainter extends CustomPainter {
  const _ScanCornersPainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    const inset = 15.0;
    const len = 34.0;
    final r = 10.0;
    // 左上
    final p = Path()
      ..moveTo(inset, inset + len)
      ..lineTo(inset, inset + r)
      ..quadraticBezierTo(inset, inset, inset + r, inset)
      ..lineTo(inset + len, inset);
    canvas.drawPath(p, paint);
    // 右上
    canvas.drawPath(
      Path()
        ..moveTo(size.width - inset - len, inset)
        ..lineTo(size.width - inset - r, inset)
        ..quadraticBezierTo(size.width - inset, inset, size.width - inset, inset + r)
        ..lineTo(size.width - inset, inset + len),
      paint,
    );
    // 左下
    canvas.drawPath(
      Path()
        ..moveTo(inset, size.height - inset - len)
        ..lineTo(inset, size.height - inset - r)
        ..quadraticBezierTo(inset, size.height - inset, inset + r, size.height - inset)
        ..lineTo(inset + len, size.height - inset),
      paint,
    );
    // 右下
    canvas.drawPath(
      Path()
        ..moveTo(size.width - inset - len, size.height - inset)
        ..lineTo(size.width - inset - r, size.height - inset)
        ..quadraticBezierTo(size.width - inset, size.height - inset, size.width - inset, size.height - inset - r)
        ..lineTo(size.width - inset, size.height - inset - len),
      paint,
    );
    // 扫描中线
    final linePaint = Paint()
      ..shader = LinearGradient(
        colors: [color.withValues(alpha: 0), color.withValues(alpha: 0.75), color.withValues(alpha: 0)],
      ).createShader(Rect.fromLTWH(inset + 18, 0, size.width - (inset + 18) * 2, 2));
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(inset + 18, size.height / 2, size.width - (inset + 18) * 2, 1.6),
        const Radius.circular(1),
      ),
      linePaint,
    );
  }

  @override
  bool shouldRepaint(covariant _ScanCornersPainter oldDelegate) => oldDelegate.color != color;
}
