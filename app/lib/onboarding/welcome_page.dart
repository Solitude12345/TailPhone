import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../shared/brand.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';

class WelcomePage extends ConsumerStatefulWidget {
  const WelcomePage({super.key});

  @override
  ConsumerState<WelcomePage> createState() => _WelcomePageState();
}

class _WelcomePageState extends ConsumerState<WelcomePage> {
  DeviceRole? _busyRole;

  Future<void> _choose(DeviceRole role) async {
    if (_busyRole != null) return;
    setState(() => _busyRole = role);
    final controller = ref.read(appControllerProvider);
    final result = await controller.chooseRole(role);
    if (!mounted) return;
    setState(() => _busyRole = null);
    if (!result.ok) {
      showTpSnack(context, result.message ?? '无法选择角色。', error: true);
    } else if (mounted) {
      context.go('/tailnet');
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(appControllerProvider);
    const ink = Color(0xFFF1FAF7);
    const muted = Color(0xFFA9C7C0);
    const mint = Color(0xFF64E8CF);
    const amber = Color(0xFFFFBD68);
    const duration = Duration(milliseconds: 520);

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: const Color(0xFF051613),
        body: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              stops: [0, 0.55, 1],
              colors: [Color(0xFF0B302B), Color(0xFF071C19), Color(0xFF04110F)],
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                top: -170,
                right: -120,
                child: _GlowOrb(size: 360, color: mint.withValues(alpha: 0.14)),
              ),
              Positioned(
                top: 290,
                left: -180,
                child: _GlowOrb(size: 340, color: amber.withValues(alpha: 0.10)),
              ),
              SafeArea(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(22, 14, 22, 28),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const BrandLockup(onDark: true),
                              const Spacer(),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                decoration: BoxDecoration(
                                  color: Colors.white.withValues(alpha: 0.07),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: Colors.white.withValues(alpha: 0.09)),
                                ),
                                child: const TpText(
                                  'v0.1',
                                  style: TextStyle(
                                    fontFamily: 'JetBrainsMono',
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 0.4,
                                    color: Color(0xFFB2D4CC),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (controller.recoveryNotice != null) ...[
                            const SizedBox(height: 18),
                            _RecoveryNotice(message: controller.recoveryNotice!),
                          ],
                          if (controller.switchProgress.step == RoleSwitchStep.failed &&
                              controller.recoveryNotice == null) ...[
                            const SizedBox(height: 18),
                            _RecoveryNotice(
                              message: controller.switchProgress.message ?? '上次切换未完成，已保持未托管状态。',
                            ),
                          ],
                          const SizedBox(height: 22),
                          TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: 1),
                            duration: context.reduceMotion ? Duration.zero : duration,
                            curve: Curves.easeOutCubic,
                            builder: (context, value, child) {
                              return Opacity(
                                opacity: value,
                                child: Transform.translate(
                                  offset: Offset(0, 16 * (1 - value)),
                                  child: child,
                                ),
                              );
                            },
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                TpText(
                                  '你的手机，\n始终在线。',
                                  style: TextStyle(
                                    fontFamily: 'Manrope',
                                    fontFamilyFallback: const ['NotoSansSC'],
                                    fontSize: 42,
                                    height: 1.17,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: -1.6,
                                    color: ink,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                TpText(
                                  '把备用机留在家里，在主控上接听电话、收发短信。'
                                   '一个应用，两种角色——无需额外服务器。',
                                  style: const TextStyle(
                                    fontSize: 15,
                                    height: 1.65,
                                    fontWeight: FontWeight.w400,
                                    color: muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: 1),
                            duration: context.reduceMotion
                                ? Duration.zero
                                : const Duration(milliseconds: 720),
                            curve: Curves.easeOutCubic,
                            builder: (context, value, child) {
                              return Opacity(
                                opacity: value,
                                child: Transform.scale(scale: 0.96 + value * 0.04, child: child),
                              );
                            },
                            child: const NetworkMesh(height: 190),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              const TpText(
                                '选择这台手机的角色',
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: ink,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Container(
                                  height: 1,
                                  color: Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              const SizedBox(width: 8),
                              const TpText(
                                '之后可切换',
                                style: TextStyle(fontSize: 11.5, color: Color(0xFF86ADA4)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _RoleCard(
                            key: const ValueKey('welcome-client'),
                            title: '管理其他手机',
                            roleLabel: '主控',
                            description: '接听备用机来电，统一收发短信。所有号码，都在手边。',
                            icon: Icons.devices_rounded,
                            accent: mint,
                            onTap: _busyRole == null ? () => _choose(DeviceRole.client) : null,
                            busy: _busyRole == DeviceRole.client,
                            disabled: _busyRole != null && _busyRole != DeviceRole.client,
                            highlights: const ['一控多', '统一收件箱', '原卡回复'],
                          ),
                          const SizedBox(height: 12),
                          _RoleCard(
                            key: const ValueKey('welcome-host'),
                            title: '托管本机',
                            roleLabel: '被控',
                            description: '把这台手机的电话和短信共享给已授权的主力机，随时可以暂停。',
                            icon: Icons.account_tree_rounded,
                            accent: amber,
                            onTap: _busyRole == null ? () => _choose(DeviceRole.host) : null,
                            busy: _busyRole == DeviceRole.host,
                            disabled: _busyRole != null && _busyRole != DeviceRole.host,
                            highlights: const ['同一 Tailnet', '限时配对', '按项授权'],
                          ),
                          const SizedBox(height: 20),
                          const _TrustFooter(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GlowOrb extends StatelessWidget {
  const _GlowOrb({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color, color.withValues(alpha: 0)],
        ),
      ),
    );
  }
}

class _RecoveryNotice extends StatelessWidget {
  const _RecoveryNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: const Color(0xFFFFBD68).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFFFBD68).withValues(alpha: 0.25)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.restart_alt_rounded, color: Color(0xFFFFBD68), size: 19),
          const SizedBox(width: 10),
          Expanded(
            child: TpText(
              message,
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.55,
                color: Color(0xFFFFE2C0),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RoleCard extends StatelessWidget {
  const _RoleCard({
    super.key,
    required this.title,
    required this.roleLabel,
    required this.description,
    required this.icon,
    required this.accent,
    required this.onTap,
    required this.busy,
    required this.disabled,
    required this.highlights,
  });

  final String title;
  final String roleLabel;
  final String description;
  final IconData icon;
  final Color accent;
  final VoidCallback? onTap;
  final bool busy;
  final bool disabled;
  final List<String> highlights;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      enabled: onTap != null,
      label: '$roleLabel，$title。$description',
      child: AnimatedOpacity(
        duration: const Duration(milliseconds: 180),
        opacity: disabled ? 0.45 : 1,
        child: Material(
          color: Colors.white.withValues(alpha: 0.055),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.11)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.all(17),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(15),
                          border: Border.all(color: accent.withValues(alpha: 0.18)),
                        ),
                        child: Icon(icon, color: accent, size: 24),
                      ),
                      const SizedBox(width: 13),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.17),
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                  child: TpText(
                                    roleLabel,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      height: 1.1,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.5,
                                      color: accent,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            TpText(
                              title,
                              style: const TextStyle(
                                fontSize: 19,
                                height: 1.25,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.3,
                                color: Color(0xFFF1FAF7),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.06),
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: busy
                            ? SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2, color: accent),
                              )
                            : Icon(Icons.arrow_forward_rounded, size: 18, color: accent),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TpText(
                    description,
                    style: const TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      fontWeight: FontWeight.w400,
                      color: Color(0xFFA9C7C0),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: highlights
                        .map(
                          (label) => Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.045),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.check_rounded, size: 12, color: accent.withValues(alpha: 0.9)),
                                const SizedBox(width: 4),
                                TpText(
                                  label,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    height: 1.2,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFC1DAD4),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TrustFooter extends StatelessWidget {
  const _TrustFooter();

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.shield_outlined, size: 15, color: Color(0xFF7FB0A6)),
            const SizedBox(width: 6),
            Flexible(
              child: TpText(
                '媒体端点不经过第三方业务服务器 · Tailnet 传输加密',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.4,
                  color: const Color(0xFF8DB5AC).withValues(alpha: 0.95),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        const TpText(
          '一个 APK  ·  同一签名  ·  同一版本',
          style: TextStyle(
            fontFamily: 'JetBrainsMono',
            fontSize: 10,
            letterSpacing: 0.3,
            color: Color(0xFF638981),
          ),
        ),
      ],
    );
  }
}
