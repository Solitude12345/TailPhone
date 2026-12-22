import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class TailnetPage extends ConsumerStatefulWidget {
  const TailnetPage({super.key});

  @override
  ConsumerState<TailnetPage> createState() => _TailnetPageState();
}

class _TailnetPageState extends ConsumerState<TailnetPage> {
  bool _busy = false;

  Future<void> _run(Future<CommandResult> Function() action) async {
    if (_busy) return;
    // release 构建里 assert 被移除，print 仍会进 logcat（tag: flutter）。
    // ignore: avoid_print
    print('[TailPhone] _run start busy=$_busy');
    setState(() => _busy = true);
    CommandResult result;
    try {
      result = await action();
    } catch (error) {
      // 原生调用可能抛 PlatformException；不接住会让 _busy 永久为 true，
      // 表现为"点了按钮毫无反应"。这里必须兜底并回显原因。
      result = CommandResult.blocked('unexpected_error', '操作失败：$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    // ignore: avoid_print
    print('[TailPhone] _run done ok=${result.ok} code=${result.code} message=${result.message}');
    if (!mounted) return;
    if (!result.ok) {
      showTpSnack(context, result.message ?? '操作未完成。', error: true);
    } else if (mounted && ref.read(appControllerProvider).tailnetOnline) {
      final role = ref.read(appControllerProvider).role;
      context.go(role == DeviceRole.host ? '/host/overview' : '/client/devices');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final role = controller.role;
    final isHost = role == DeviceRole.host;
    final tailnet = controller.tailnet;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 14, 4),
                  child: Row(
                    children: [
                      const BrandLockup(compact: true, showBadge: false),
                      const SizedBox(width: 10),
                      // 英文文案更长：让徽标占用剩余空间并在必要时收缩，避免横向溢出。
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: TpBadge(
                            isHost ? '被控 · 托管本机' : '主控 · 管理其他手机',
                            tone: isHost ? TpBadgeTone.accent : TpBadgeTone.primary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      SoftIconButton(
                        icon: Icons.settings_outlined,
                        tooltip: '设置',
                        onPressed: () => context.push('/settings'),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText(
                          tailnetOnlineTitle(tailnet),
                          style: context.texts.headlineLarge?.copyWith(fontSize: 30),
                        ),
                        const SizedBox(height: 8),
                        TpText(
                          isHost
                              ? '为这台备用机加入 Tailnet，才能把已授权的号码共享给主力机。'
                              : '为主控加入 Tailnet，一次登录即可连接所有已配对的备用机。',
                          style: context.texts.bodyMedium?.copyWith(color: c.inkMuted, height: 1.65),
                        ),
                        const SizedBox(height: 22),
                        TailnetGateCard(
                          isHost: isHost,
                          tailnet: tailnet,
                          isDemo: controller.isDemo,
                          busy: _busy,
                          onJoin: () => _run(() => controller.joinTailnet()),
                          onCompleteLogin: () => _run(controller.completeTailnetLogin),
                          onLogout: () {},
                        ),
                        if (!isHost) ...[
                          const SizedBox(height: 14),
                          TpCard(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                TpText('已有系统 Tailnet？', style: context.texts.titleSmall),
                                const SizedBox(height: 4),
                                TpText(
                                  '如果这台手机已经通过 Clash 等应用接入了同一个 tailnet，可以不把 App 自己加入 Tailnet，直接使用系统网络配对与连接。',
                                  style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.45),
                                ),
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  key: const ValueKey('tailnet-use-system'),
                                  onPressed: () async {
                                    await controller.setSystemTailnetClient(true);
                                    if (context.mounted) context.go('/client/devices');
                                  },
                                  icon: const Icon(Icons.lan_outlined, size: 16),
                                  label: const TpText('使用系统 Tailnet（不加入）'),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '节点上线之后',
                          subtitle: isHost ? '每一步都由本机用户主动确认' : '设备之间各自保持独立连接',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                        ),
                        TpCard(
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          child: Column(
                            children: [
                              _StepTile(
                                index: '01',
                                icon: Icons.fingerprint_rounded,
                                title: '持久化节点身份',
                                detail: '节点状态存在应用私有目录，下次启动无需再次登录。',
                                showLine: true,
                              ),
                              _StepTile(
                                index: '02',
                                icon: Icons.qr_code_scanner_rounded,
                                title: isHost ? '限时二维码配对' : '扫码逐台添加备用机',
                                detail: isHost
                                    ? '二维码只含一次性凭据，有效期 2 分钟，不含 Tailnet 登录密钥。'
                                    : '为每台备用机绑定节点身份与设备公钥，未授权节点无法操作。',
                                showLine: true,
                              ),
                              _StepTile(
                                index: '03',
                                icon: Icons.graphic_eq_rounded,
                                title: '按需建立加密语音',
                                detail: '空闲时只有信令；通话时本机 TURN 适配器经 tsnet 传输 WebRTC 数据报。',
                                showLine: false,
                              ),
                            ],
                          ),
                        ),
                        if (controller.isDemo) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: c.infoSoft,
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(Icons.science_outlined, size: 18, color: c.info),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: TpText(
                                    '当前为交互预览模式：不连接真实 Tailscale 控制平面，也不会拨出真实电话。'
                                    '正式构建会调用 Android 原生节点与电话桥。',
                                    style: context.texts.bodySmall?.copyWith(color: c.info, height: 1.55, fontSize: 12.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 16),
                        Center(
                          child: TextButton.icon(
                            onPressed: _busy ? null : () => context.push('/settings'),
                            icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                            label: TpText('管理本机角色${role != null ? ' · 当前${role.title}' : ''}'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String tailnetOnlineTitle(TailnetStatus tailnet) {
    switch (tailnet.phase) {
      case TailnetPhase.unjoined:
        return '先加入 Tailnet';
      case TailnetPhase.awaitingAuthorization:
        return '在浏览器中授权';
      case TailnetPhase.awaitingApproval:
        return '等待节点批准';
      case TailnetPhase.online:
        return '节点已上线';
      case TailnetPhase.error:
        return '节点连接异常';
    }
  }
}

class _StepTile extends StatelessWidget {
  const _StepTile({
    required this.index,
    required this.icon,
    required this.title,
    required this.detail,
    required this.showLine,
  });

  final String index;
  final IconData icon;
  final String title;
  final String detail;
  final bool showLine;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              const SizedBox(height: 12),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: c.primarySoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 18, color: c.primary),
              ),
              if (showLine)
                Expanded(
                  child: Container(
                    width: 1.2,
                    margin: const EdgeInsets.symmetric(vertical: 4),
                    color: c.border,
                  ),
                ),
            ],
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      TpText(
                        index,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.8,
                          color: c.inkFaint,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Expanded(child: TpText(title, style: context.texts.titleSmall)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  TpText(detail, style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.55)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
