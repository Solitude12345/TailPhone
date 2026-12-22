import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../l10n/l10n.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'app_build_info.dart';

/// 「关于」页展示的能力摘要（中文字面量即 l10n 键；单元测试校验英文覆盖）。
const List<String> kAboutFeatureLines = <String>[
  '同一 APK 既能做主控，也能做被控：被控端共享短信、通话与屏幕，主控端远程收发与操作。',
  '传输：Tailnet 直连（内置 tsnet 节点或系统 Tailnet），也支持同局域网内的明文直连。',
  '短信：全量分页收件箱，按设备 / SIM / 号码归档；发送短信并接收送达回执。',
  '通话：拨号、接听、挂断、实时通话状态，以及来自被控端系统的通话记录。',
  '语音：WebRTC + PCMU，主控端固定为 relay-only ICE，经被控端自身 Tailnet TURN 中继，DTLS-SRTP 加密。',
  '远程控制：H.264 屏幕镜像（MediaCodec，优先硬件编码并支持软件回退）、点击 / 拖动 / 导航键与 ASCII 文本输入。',
  '隐私：生物识别应用锁（冷启动 / 后台超过 60 秒 / 灭屏）与无内容通知；锁屏接听不会解除应用锁。',
];

/// 「关于」页展示的隐私与安全要点。
const List<String> kAboutSecurityLines = <String>[
  '配对绑定被控端公钥与由其派生的节点身份；内置 Tailnet 传输下还会校验 tsnet 的 WhoIs 节点身份。',
  '每条命令都在被控端按当前权限集逐条校验；撤销配对或改权限立即生效。',
  '设备私钥由 Android Keystore 加密保存；Keystore 不可用时会显式降级并在诊断页提示。',
  '局域网直连没有 TLS，仅限可信局域网；公共 Wi-Fi 下请使用 Tailnet。',
  '应用内更新只从本项目的 GitHub Releases 读取版本信息并下载安装包，校验大小与（发布提供的）SHA-256 摘要。',
];

/// 「关于」页展示的第三方与许可摘要。
const List<String> kAboutLicenseLines = <String>[
  'TailPhone 应用源码为本项目原创，版权所有 © 2026 TailPhone，受仓库根 LICENSE 约束。',
  '字体：Manrope、JetBrains Mono、Noto Sans SC，均采用 SIL Open Font License 1.1。',
  'Flutter 依赖：flutter_riverpod、go_router、shared_preferences、qr_flutter、mobile_scanner、material_ui、flutter_webrtc、crypto。',
  'Go 依赖：tailscale.com、pion/turn、pion/webrtc、pion/ice、coder/websocket、golang.org/x/mobile 等。',
  '完整第三方组件与许可说明见仓库根目录的 THIRD_PARTY_NOTICES.md。',
];

class AboutPage extends ConsumerStatefulWidget {
  const AboutPage({super.key});

  @override
  ConsumerState<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends ConsumerState<AboutPage> {
  AppBuildInfo? _build;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    Map<String, Object?>? raw;
    try {
      raw = await ref.read(appControllerProvider).nativeInvoke('getAppInfo');
    } catch (_) {
      raw = null;
    }
    if (!mounted) return;
    setState(() {
      _build = raw != null && raw['ok'] == true ? AppBuildInfo.fromMap(raw) : AppBuildInfo.fallback;
    });
  }

  Future<void> _openUrl(String url) async {
    Map<String, Object?>? result;
    try {
      result = await ref.read(appControllerProvider).nativeInvoke('openExternalUrl', {'url': url});
    } catch (_) {
      result = null;
    }
    if (!mounted) return;
    if (result != null && result['ok'] == true) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const TpText('项目地址'),
        content: TpText(url, style: dialogContext.texts.bodySmall),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const TpText('关闭'),
          ),
        ],
      ),
    );
  }

  void _showLicenses() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const TpText('第三方与许可'),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final line in kAboutLicenseLines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TpText(tr(line), style: dialogContext.texts.bodySmall?.copyWith(height: 1.5)),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const TpText('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final controller = ref.watch(appControllerProvider);
    final build = _build ?? AppBuildInfo.fallback;
    final buildType = controller.isDemo ? tr('交互预览（本地模拟）') : tr('正式构建');
    final versionLine = 'v${build.versionName} · build ${build.versionCode}';
    final deviceLine = build.deviceModel.isEmpty
        ? '—'
        : [build.manufacturer, build.deviceModel].where((part) => part.isNotEmpty).join(' ');
    final abiLine = build.abis.isEmpty ? '—' : build.abis.join(' / ');
    final sdkLine = build.sdkInt > 0 ? 'Android API ${build.sdkInt}' : '—';

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TpPageHeader(
              title: '关于 TailPhone',
              eyebrow: 'ABOUT TAILPHONE',
              onBack: () => context.pop(),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 36),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpCard(
                          padding: const EdgeInsets.all(18),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const BrandMark(size: 52),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    const BrandLockup(compact: true, showBadge: false),
                                    const SizedBox(height: 8),
                                    const TpText(
                                      '一个 APK，同时做主控与被控。\n把备用机的号码，带到主力机手边。',
                                    ),
                                    const SizedBox(height: 10),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        TpBadge(versionLine, tone: TpBadgeTone.primary, dense: true),
                                        TpBadge(buildType, tone: TpBadgeTone.neutral, dense: true),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '版本与构建',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                          child: Column(
                            children: [
                              TpInfoRow(label: '版本', value: versionLine),
                              const Divider(),
                              TpInfoRow(label: '构建类型', value: buildType),
                              const Divider(),
                              TpInfoRow(label: '应用标识', value: build.packageName, mono: true),
                              const Divider(),
                              TpInfoRow(label: 'CPU 架构', value: abiLine, mono: true),
                              const Divider(),
                              TpInfoRow(label: '系统', value: sdkLine),
                              const Divider(),
                              TpInfoRow(label: '设备', value: deviceLine),
                              const Divider(),
                              TpInfoRow(label: 'Direct 协议', value: 'v3 · WebSocket over Tailnet', mono: true),
                              const Divider(),
                              TpInfoRow(label: '更新来源', value: 'GitHub · $kAppGithubRepo', mono: true),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '它能做什么',
                          subtitle: '一个 APK 覆盖主控与被控两种角色',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final line in kAboutFeatureLines)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Container(
                                          width: 5,
                                          height: 5,
                                          decoration: BoxDecoration(color: c.primary, shape: BoxShape.circle),
                                        ),
                                      ),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: TpText(
                                          line,
                                          style: context.texts.bodySmall?.copyWith(height: 1.55, fontSize: 12.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '隐私与安全',
                          subtitle: '关键安全属性的实现方式',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              for (final line in kAboutSecurityLines)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 8),
                                  child: Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Container(
                                          width: 5,
                                          height: 5,
                                          decoration: BoxDecoration(color: c.accent, shape: BoxShape.circle),
                                        ),
                                      ),
                                      const SizedBox(width: 9),
                                      Expanded(
                                        child: TpText(
                                          line,
                                          style: context.texts.bodySmall?.copyWith(height: 1.55, fontSize: 12.5),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '帮助与许可',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
                          child: Column(
                            children: [
                              TpActionTile(
                                icon: Icons.menu_book_rounded,
                                title: '使用帮助',
                                subtitle: '激活、配对、功能说明与常见问题',
                                onTap: () => context.push('/settings/help'),
                              ),
                              const Divider(indent: 16, endIndent: 16),
                              TpActionTile(
                                icon: Icons.public_rounded,
                                title: '打开项目主页',
                                subtitle: 'github.com/$kAppGithubRepo',
                                onTap: () => _openUrl(kAppGithubUrl),
                              ),
                              const Divider(indent: 16, endIndent: 16),
                              TpActionTile(
                                icon: Icons.description_outlined,
                                title: '第三方与许可',
                                subtitle: '字体、Flutter 与 Go 依赖许可摘要',
                                onTap: _showLicenses,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        Center(
                          child: TpText(
                            '版权所有 © 2026 TailPhone · 应用源码为本项目原创，第三方组件遵循各自许可。',
                            textAlign: TextAlign.center,
                            style: context.texts.bodySmall?.copyWith(color: c.inkFaint, fontSize: 11.5, height: 1.5),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
