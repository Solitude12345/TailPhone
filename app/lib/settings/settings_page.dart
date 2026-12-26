import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../app_providers.dart';
import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'update_section.dart';

class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  void _back(BuildContext context, DeviceRole? role) {
    if (context.canPop()) {
      context.pop();
      return;
    }
    if (role == DeviceRole.host) {
      context.go('/host/overview');
    } else if (role == DeviceRole.client) {
      context.go('/client/devices');
    } else {
      context.go('/');
    }
  }

Future<void> _editAuthKey(BuildContext context, TailPhoneController controller) async {
  final input = TextEditingController(text: controller.authKey);
  final result = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const TpText('tailnet authKey'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const TpText('留空则加入 Tailnet 时走浏览器授权；填入 tskey-auth-… 则直接注册，适合无人值守。key 只保存在本机，不随 APK 分发。'),
          const SizedBox(height: 12),
          TextField(
            controller: input,
            autofocus: true,
            obscureText: true,
            decoration: const InputDecoration(hintText: 'tskey-auth-…'),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(null), child: const TpText('取消')),
        TextButton(onPressed: () => Navigator.of(dialogContext).pop(input.text), child: const TpText('保存')),
      ],
    ),
  );
  if (result == null) return;
  await controller.setAuthKey(result);
  if (!context.mounted) return;
  showTpSnack(context, result.trim().isEmpty ? '已清除 authKey，下次走浏览器授权。' : '已保存 authKey。');
}

/// 局域网直连开关。
///
/// 这条链路有真实的安全代价：绑定 `0.0.0.0`、纯 TCP + `ws://`、**没有 TLS**，
/// 一次性配对令牌就在明文上传输（2 分钟窗口内同网段可抢注）。README 里
/// 「所有流量都在 Tailnet 内端到端加密」对 LAN 模式并不成立，所以打开之前
/// 必须让用户明确知情；关闭不需要确认。
Future<void> _toggleLanOnly(
  BuildContext context,
  TailPhoneController controller,
  bool value,
) async {
  if (!value) {
    await controller.setLanOnly(false);
    return;
  }
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final c = dialogContext.tp;
      return AlertDialog(
        icon: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(color: c.warningSoft, shape: BoxShape.circle),
          child: Icon(Icons.warning_amber_rounded, color: c.warning),
        ),
        title: const TpText('开启局域网直连？'),
        content: const TpText(
          '局域网直连会跳过 Tailnet，控制面直接监听 TCP 8443，而且没有 TLS：'
          '配对码与信令都以明文在局域网内传输，同网段的其他人可能读到或抢注。'
          '仅在你信任当前网络（例如家里的 Wi-Fi）时开启；公共 Wi-Fi、公司或访客网络下请保持关闭。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const TpText('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c.warning),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const TpText('仍然开启'),
          ),
        ],
      );
    },
  );
  if (confirmed != true || !context.mounted) return;
  await controller.setLanOnly(true);
  if (!context.mounted) return;
  showTpSnack(context, '已开启局域网直连（明文，无 TLS）；仅限可信局域网。', error: true);
}

Future<void> _logoutTailnet(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(appControllerProvider);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const TpText('退出内置 Tailnet？'),
        content: const TpText(
          '退出后，所连接的备用机会立即离线，远程托管也会关闭。业务配对关系与授权列表会保留，'
          '节点身份与登录状态从本机清除；重新加入 Tailnet 后才能继续连接。',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(dialogContext).pop(false), child: const TpText('取消')),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const TpText('退出 Tailnet'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    await controller.logoutTailnet();
    if (!context.mounted) return;
    showTpSnack(context, '已退出 Tailnet。业务配对信息保留，加入后可重新连接。');
    context.go('/tailnet');
  }

  Future<void> _simulateIncomingCall(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(appControllerProvider);
    final device = controller.deviceById('work');
    final sim = device?.activeSims.firstOrNull;
    if (device == null || sim == null) {
      showTpSnack(context, '工作机当前不可用，无法模拟来电。', error: true);
      return;
    }
    final call = await controller.simulateIncomingCall(
      hostId: 'work',
      profileId: sim.id,
      address: '+8613912345678',
    );
    if (!context.mounted) return;
    showTpSnack(
      context,
      call == null
          ? '模拟来电失败：请确认工作机在线并已授权通话。'
          : (controller.activeCall == null
              ? '工作机来电已响铃。返回设备页可选择接听或拒接。'
              : '工作机来电已加入待接列表；当前通话音频不会被抢占。'),
      error: call == null,
    );
  }

  Future<void> _simulateIncomingSms(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(appControllerProvider);
    final result = await controller.simulateIncomingSms(
      hostId: 'travel',
      profileId: 'sim1',
      address: '+447700900222',
      body: 'Vodafone: Your new verification code is 608214. Never share it.',
    );
    if (!context.mounted) return;
    showTpSnack(
      context,
      result.ok ? '海外机收到新的验证码短信。前往统一收件箱查看，原机和原卡归属保持不变。' : (result.message ?? '模拟短信失败。'),
      error: !result.ok,
    );
  }

  Future<void> _toggleHomeConnection(BuildContext context, WidgetRef ref, TailPhoneDevice device) async {
    final controller = ref.read(appControllerProvider);
    final result = device.online
        ? await controller.simulateDeviceDisconnect(device.hostId)
        : await controller.reconnectDevice(device.hostId);
    if (!context.mounted) return;
    showTpSnack(
      context,
      result.message ?? (result.ok ? '已更新家用机连接状态。' : '操作未完成。'),
      error: !result.ok,
    );
  }

  Future<void> _toggleAppLock(BuildContext context, TailPhoneController controller, bool enable) async {
    if (controller.appLockBusy) return;
    final result = enable ? await controller.enableAppLock() : await controller.disableAppLock();
    if (!context.mounted) return;
    if (result.ok) {
      showTpSnack(context, enable ? '应用锁已开启。' : '应用锁已关闭。');
      return;
    }
    if (enable && result.biometricEnrollmentMissing) {
      showTpSnack(context, '尚未录入可用的强生物识别，请先在系统设置中录入指纹或人脸。', error: true);
      await controller.openBiometricSettings();
      return;
    }
    showTpSnack(context, result.message ?? '应用锁设置未完成。', error: true);
  }

  Future<void> _requestNotifications(BuildContext context, TailPhoneController controller) async {
    final result = await controller.requestPostNotifications();
    if (!context.mounted) return;
    if (result.granted) {
      showTpSnack(context, '通知权限已授予。');
      return;
    }
    if (result.notificationsBlocked) {
      showTpSnack(context, '通知横幅已被系统关闭，请在系统通知设置中开启。', error: true);
      await controller.openNotificationSettings();
      return;
    }
    if (result.permanentlyDenied) {
      showTpSnack(context, '通知权限已被拒绝，请在系统通知设置中开启。', error: true);
      await controller.openNotificationSettings();
      return;
    }
    showTpSnack(context, result.message ?? '未授予通知权限。', error: true);
  }

  /// 被控端「测试通知」：由被控端向所有已连接主控广播一条真实 Direct v3 测试事件。
  Future<void> _sendTestNotification(BuildContext context, WidgetRef ref, String kind) async {
    final controller = ref.read(appControllerProvider);
    final result = await controller.sendHostTestNotification(kind);
    if (!context.mounted) return;
    if (result != null && result['ok'] == true) {
      final ended = (result['ended'] as num?)?.toInt() ?? 0;
      final message = switch (kind) {
        'sms' => '已广播新短信测试通知；主控在线时会立即收到。',
        'call_ring' => '已广播来电响铃测试通知，约 10 秒后自动结束；主控在线时会立即收到。',
        'call_concurrent' => '已广播两通并发测试来电，第二通走静音高优先级渠道，约 10 秒后自动结束。',
        'call_missed' => '已广播未接来电测试通知，响铃约 3 秒后自动结束并保留未接来电提醒。',
        'call_end' => ended > 0 ? '已结束进行中的测试来电。' : '当前没有进行中的测试来电。',
        _ => '测试通知已发送。',
      };
      showTpSnack(context, message);
      return;
    }
    final code = result?['code'] as String?;
    final message = code == 'hosting_off'
        ? '请先开启远程托管，再发送测试通知。'
        : (result == null ? '测试通知发送失败，请确认原生桥可用。' : '测试通知发送失败。');
    showTpSnack(context, message, error: true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.watch(appControllerProvider);
    final c = context.tp;
    final role = controller.role;
    final otherRole = role == DeviceRole.client ? DeviceRole.host : DeviceRole.client;
    final tailnet = controller.tailnet;
    final blockers = controller.activeInteractionSummary;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            TpPageHeader(
              title: '设置',
              eyebrow: 'TAILPHONE SETTINGS',
              onBack: () => _back(context, role),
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
                        SectionTitle(
                          title: '本机角色',
                          subtitle: '同一 APK、同一包名；切换只由本机用户发起',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 46,
                                    height: 46,
                                    decoration: BoxDecoration(
                                      color: role == DeviceRole.host ? c.accentSoft : c.primarySoft,
                                      borderRadius: BorderRadius.circular(15),
                                    ),
                                    child: Icon(
                                      role == DeviceRole.host ? Icons.account_tree_rounded : Icons.devices_rounded,
                                      size: 23,
                                      color: role == DeviceRole.host ? c.accent : c.primary,
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText(
                                          role == null ? '尚未选择角色' : '${role.title} · ${role.subtitle}',
                                          style: context.texts.titleMedium,
                                        ),
                                        const SizedBox(height: 3),
                                        TpText(
                                          role == DeviceRole.client
                                              ? '主控不启动特权进程，也不会接受其他手机的控制请求。'
                                              : (role == DeviceRole.host
                                                  ? '只托管本机。关闭远程托管后，不会接受任何主控连接。'
                                                  : '首次启动默认关闭远程托管。'),
                                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (role != null) ...[
                                const SizedBox(height: 13),
                                if (blockers.blocked)
                                  Container(
                                    width: double.infinity,
                                    margin: const EdgeInsets.only(bottom: 10),
                                    padding: const EdgeInsets.all(10),
                                    decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(12)),
                                    child: Row(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Icon(Icons.hourglass_top_rounded, size: 15, color: c.warning),
                                        const SizedBox(width: 7),
                                        Expanded(
                                          child: TpText(
                                            '当前有活动中的通话、来电、切卡或未决短信。切换前需先处理，系统不会自动挂断或重发。',
                                            style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.5, fontSize: 12),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                SizedBox(
                                  width: double.infinity,
                                  child: OutlinedButton.icon(
                                    key: const ValueKey('settings-switch-role-button'),
                                    onPressed: () => context.push('/role-switch?target=${otherRole.wireName}'),
                                    icon: const Icon(Icons.swap_horiz_rounded, size: 18),
                                    label: TpText('切换为「${otherRole.title} · ${otherRole.subtitle}」'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '隐私与应用锁',
                          subtitle: '进入时用生物识别/锁屏凭据验证，系统横幅不含正文、号码或验证码',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 44,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      color: c.primarySoft,
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                    child: Icon(Icons.fingerprint_rounded, size: 23, color: c.primary),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText('应用锁', style: context.texts.titleSmall),
                                        const SizedBox(height: 3),
                                        TpText(
                                          !controller.appLockStatusKnown
                                              ? '当前环境无法读取锁状态，仅正式原生桥可用。'
                                              : (controller.appLockEnabled
                                                  ? '已开启 · 离开 60 秒后再次进入、冷启动或锁屏需验证'
                                                  : '未开启 · 进入应用时不会要求验证'),
                                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.45),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    key: const ValueKey('app-lock-switch'),
                                    value: controller.appLockEnabled,
                                    onChanged: controller.appLockBusy
                                        ? null
                                        : (value) => _toggleAppLock(context, controller, value),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              TpText(
                                '离开 60 秒后再次进入、冷启动或锁屏需验证；'
                                '锁屏状态下从通知接听不会解除应用锁，设备已解锁时才会进入通话界面。',
                                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5),
                              ),
                              // 原生只读诊断：最近一次通知接听是否因为设备仍锁屏而被拒绝解锁。
                              // 这是用户唯一能知道「为什么解锁后没自动进通话界面」的入口。
                              if (controller.appLockStatusKnown &&
                                  controller.answerUnlockBlockedByKeyguard) ...[
                                const SizedBox(height: 10),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(Icons.lock_clock_rounded, size: 15, color: c.warning),
                                    const SizedBox(width: 7),
                                    Expanded(
                                      child: TpText(
                                        '上次从通知接听时设备仍处于锁屏，应用锁没有解除；解锁后会重新确认一次。',
                                        style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.5, fontSize: 12),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                              if (controller.appLockStatusKnown && !controller.postNotificationsGranted) ...[
                                const SizedBox(height: 12),
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(color: c.warningSoft, borderRadius: BorderRadius.circular(12)),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Icon(Icons.notifications_off_outlined, size: 15, color: c.warning),
                                          const SizedBox(width: 7),
                                          Expanded(
                                            child: TpText(
                                              '未授予通知权限，新短信与来电不会显示系统横幅。',
                                              style: context.texts.bodySmall?.copyWith(color: c.warning, height: 1.5, fontSize: 12),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      FilledButton.tonalIcon(
                                        key: const ValueKey('app-lock-notifications-button'),
                                        onPressed: () => _requestNotifications(context, controller),
                                        icon: const Icon(Icons.notifications_active_outlined, size: 17),
                                        label: const TpText('开启通知'),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                              if (controller.appLockStatusKnown && !controller.notificationsEnabled) ...[
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TpText(
                                        '通知横幅已被系统关闭，请在系统通知设置中开启。',
                                        style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.45),
                                      ),
                                    ),
                                    TextButton(
                                      key: const ValueKey('app-lock-notification-settings'),
                                      onPressed: () => controller.openNotificationSettings(),
                                      child: const TpText('通知设置'),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '外观',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.palette_outlined, size: 18, color: c.primary),
                                  const SizedBox(width: 8),
                                  TpText('主题模式', style: context.texts.titleSmall),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final preference in ThemePreference.values)
                                    ChoicePill<ThemePreference>(
                                      label: preference.label,
                                      selected: controller.themePreference == preference,
                                      icon: preference == ThemePreference.system
                                          ? Icons.brightness_auto_rounded
                                          : (preference == ThemePreference.light
                                              ? Icons.light_mode_outlined
                                              : Icons.dark_mode_outlined),
                                      onTap: () => controller.setThemePreference(preference),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '语言',
                          subtitle: '默认跟随手机系统语言；仅提供简体中文与英文',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.translate_rounded, size: 18, color: c.primary),
                                  const SizedBox(width: 8),
                                  TpText('界面语言', style: context.texts.titleSmall),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  for (final language in AppLanguage.values)
                                    ChoicePill<AppLanguage>(
                                      label: language.labelFor(AppL10n.effective),
                                      selected: controller.languagePreference == language,
                                      icon: language == AppLanguage.system
                                          ? Icons.smartphone_rounded
                                          : (language == AppLanguage.zh
                                              ? Icons.translate_rounded
                                              : Icons.language_rounded),
                                      onTap: () => controller.setLanguagePreference(language),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              TpText(
                                AppL10n.preference.value == AppLanguage.system
                                    ? tr('当前系统语言：{0}', [AppL10n.effective.labelFor(AppL10n.effective)])
                                    : tr('已固定为{0}', [AppL10n.effective.labelFor(AppL10n.effective)]),
                                style: context.texts.bodySmall?.copyWith(color: c.inkMuted),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '后台存活',
                          subtitle: '国产 ROM 会限制后台与息屏网络，这里集中处理能自动完成的部分',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Icon(Icons.battery_saver_outlined, size: 18, color: c.primary),
                                  const SizedBox(width: 8),
                                  TpText('保持通话与托管不被系统清理', style: context.texts.titleSmall),
                                ],
                              ),
                              const SizedBox(height: 8),
                              TpText(
                                '通话或托管期间会持有 Wi-Fi 高性能锁与部分唤醒锁，并在网络切换时让节点重新枚举网卡；'
                                '电池优化白名单与厂商自启动开关需要你在系统设置里手动放行。',
                                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5),
                              ),
                              const SizedBox(height: 8),
                              TpText(
                                'ColorOS 等系统可能在退到后台约 5 秒后冻结整个应用并断掉它的网络，'
                                '即使有前台服务、唤醒锁和电池优化白名单，主控也会收不到通知。'
                                '请点“后台行为设置”，把“耗电行为控制”改为“完全允许后台行为”。'
                                '后台通知只保留 15 秒一次轻量心跳和本地事件轮询，'
                                '不持 Wi-Fi 高性能锁、不播放静音音频、不轮询状态或短信历史。',
                                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.5),
                              ),
                              const SizedBox(height: 12),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  FilledButton.tonalIcon(
                                    onPressed: () async {
                                      final result = await controller
                                          .nativeInvoke('openBackgroundSettings');
                                      if (!context.mounted) return;
                                      final opened = result?['opened']?.toString() ?? '';
                                      showTpSnack(
                                        context,
                                        opened == 'power_control'
                                            ? '请选择“完全允许后台行为”。'
                                            : '请在应用详情 → 耗电管理 → 耗电行为控制 选择“完全允许后台行为”。',
                                      );
                                    },
                                    icon: const Icon(Icons.battery_alert_outlined, size: 18),
                                    label: const TpText('后台行为设置'),
                                  ),
                                  FilledButton.tonalIcon(
                                    onPressed: () async {
                                      final result = await controller
                                          .nativeInvoke('requestIgnoreBatteryOptimizations');
                                      if (!context.mounted) return;
                                      showTpSnack(
                                        context,
                                        result?['granted'] == true ? '已加入电池优化白名单。' : '已打开系统设置，请选择“不受限制”。',
                                      );
                                    },
                                    icon: const Icon(Icons.battery_charging_full_rounded, size: 18),
                                    label: const TpText('电池优化白名单'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: () async {
                                      final result = await controller.nativeInvoke('openAutoStartSettings');
                                      if (!context.mounted) return;
                                      showTpSnack(
                                        context,
                                        result?['opened'] == 'app_details'
                                            ? '未找到厂商自启动页，已打开应用详情；请手动允许自启动与后台运行。'
                                            : '已打开厂商自启动设置，请允许 TailPhone 自启动。',
                                      );
                                    },
                                    icon: const Icon(Icons.settings_suggest_outlined, size: 18),
                                    label: const TpText('厂商自启动设置'),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                        if (role == DeviceRole.host) ...[
                          const SizedBox(height: 24),
                          SectionTitle(
                            title: '测试通知',
                            subtitle: '向已连接主控广播真实信令，验证主动通知能及时、正确地到达通知栏',
                            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                          ),
                          TpCard(
                            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
                            child: Column(
                              children: [
                                TpActionTile(
                                  key: const ValueKey('host-test-notify-sms'),
                                  icon: Icons.sms_outlined,
                                  title: '新短信通知',
                                  subtitle: '广播 sms_received；主控应显示「TailPhone 新短信」隐私横幅',
                                  onTap: () => _sendTestNotification(context, ref, 'sms'),
                                  tone: TpBadgeTone.info,
                                ),
                                const Divider(indent: 16, endIndent: 16),
                                TpActionTile(
                                  key: const ValueKey('host-test-notify-call-ring'),
                                  icon: Icons.phone_callback_rounded,
                                  title: '来电响铃通知',
                                  subtitle: '广播 call_state ringing；主控应响铃并显示测试来电，约 10 秒后自动结束',
                                  onTap: () => _sendTestNotification(context, ref, 'call_ring'),
                                  tone: TpBadgeTone.accent,
                                ),
                                const Divider(indent: 16, endIndent: 16),
                                TpActionTile(
                                  key: const ValueKey('host-test-notify-call-concurrent'),
                                  icon: Icons.ring_volume_rounded,
                                  title: '并发来电（静音）',
                                  subtitle: '连续两通测试来电；第二通应进入静音高优先级渠道',
                                  onTap: () => _sendTestNotification(context, ref, 'call_concurrent'),
                                  tone: TpBadgeTone.warning,
                                ),
                                const Divider(indent: 16, endIndent: 16),
                                TpActionTile(
                                  key: const ValueKey('host-test-notify-call-missed'),
                                  icon: Icons.phone_missed_rounded,
                                  title: '未接来电通知',
                                  subtitle: '响铃后自动结束且未接听；主控应保留「TailPhone 未接来电」历史提醒',
                                  onTap: () => _sendTestNotification(context, ref, 'call_missed'),
                                  tone: TpBadgeTone.danger,
                                ),
                                const Divider(indent: 16, endIndent: 16),
                                TpActionTile(
                                  key: const ValueKey('host-test-notify-call-end'),
                                  icon: Icons.call_end_rounded,
                                  title: '结束测试来电',
                                  subtitle: '结束所有仍由本页触发的测试来电（不影响真实通话）',
                                  onTap: () => _sendTestNotification(context, ref, 'call_end'),
                                  tone: TpBadgeTone.neutral,
                                ),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '内置 Tailnet',
                          subtitle: '与业务配对分开管理，退出节点不等于撤销设备授权',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Container(
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
                                    child: Icon(Icons.hub_rounded, size: 21, color: c.primary),
                                  ),
                                  const SizedBox(width: 11),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText(
                                          tailnet.nodeName.isEmpty ? '尚未创建节点' : tailnet.nodeName,
                                          style: context.texts.titleSmall?.copyWith(fontFamily: 'JetBrainsMono', fontSize: 13),
                                        ),
                                        const SizedBox(height: 3),
                                        TpText(
                                          tailnet.phase.isOnline
                                              ? '${tailnet.nodeIp ?? '分配中'} · 身份已持久化'
                                              : (tailnet.message ?? '加入同一个 Tailnet 后才能连接设备。'),
                                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.45),
                                        ),
                                      ],
                                    ),
                                  ),
                                  TpBadge(
                                    tailnet.phase.label,
                                    tone: tailnet.phase.isOnline ? TpBadgeTone.success : TpBadgeTone.neutral,
                                    dense: true,
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: () => _editAuthKey(context, controller),
                                      icon: const Icon(Icons.vpn_key_outlined, size: 17),
                                      label: TpText(controller.authKey.isEmpty ? '填写 authKey' : 'authKey 已保存'),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText('局域网直连', style: context.texts.titleSmall),
                                        const SizedBox(height: 2),
                                        TpText(
                                          '跳过 Tailnet，托管直接监听 TCP 8443；明文直连（无 TLS），'
                                          '仅限可信局域网，不会经过 Tailnet 加密。',
                                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.4),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: controller.lanOnly,
                                    onChanged: (value) => _toggleLanOnly(context, controller, value),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        TpText('系统 Tailnet 直连', style: context.texts.titleSmall),
                                        const SizedBox(height: 2),
                                        TpText(
                                          '主控端经系统级 tailnet（如 Clash 内嵌 Tailscale）直达本机，无需主控 App 自行入网；仍用一次性配对码 + 设备公钥鉴权。',
                                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.4),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Switch(
                                    value: controller.systemTailnet,
                                    onChanged: (value) => controller.setSystemTailnet(value),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      onPressed: () {
                                        _back(context, role);
                                        if (!tailnet.phase.isOnline && role != null) context.go('/tailnet');
                                      },
                                      icon: Icon(tailnet.phase.isOnline ? Icons.badge_outlined : Icons.login_rounded, size: 17),
                                      label: TpText(tailnet.phase.isOnline ? '节点已在线' : '前往登录'),
                                    ),
                                  ),
                                  if (tailnet.phase != TailnetPhase.unjoined) ...[
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: () => _logoutTailnet(context, ref),
                                        style: OutlinedButton.styleFrom(foregroundColor: c.danger),
                                        icon: const Icon(Icons.logout_rounded, size: 17),
                                        label: const TpText('退出 Tailnet'),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                        if (controller.isDemo) ...[
                          const SizedBox(height: 24),
                          SectionTitle(
                            title: '预览事件',
                            subtitle: '仅预览构建可用，用来验证多机并发与隔离行为',
                            padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                          ),
                          if (role == DeviceRole.client && tailnet.phase.isOnline)
                            _PreviewControls(
                              controller: controller,
                              onCall: () => _simulateIncomingCall(context, ref),
                              onSms: () => _simulateIncomingSms(context, ref),
                              onToggleHome: () => _toggleHomeConnection(context, ref, controller.deviceById('home')!),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: c.surfaceRaised,
                                borderRadius: BorderRadius.circular(18),
                                border: Border.all(color: c.border),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.science_outlined, size: 18, color: c.inkMuted),
                                  const SizedBox(width: 9),
                                  Expanded(
                                    child: TpText(
                                      role == DeviceRole.host
                                          ? '被控端的模拟入口已分布在概览、授权与号码页：模拟 ADB 激活、模拟主控扫码与演示切卡。'
                                          : '切换到主控并加入 Tailnet 后，可在这里模拟来电、短信与单机断线。',
                                      style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.6),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                        const SizedBox(height: 24),
                        UpdateSection(controller: controller),
                        const SizedBox(height: 24),
                        SectionTitle(
                          title: '帮助与关于',
                          subtitle: '快速上手、常见问题与版本信息',
                          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
                        ),
                        TpCard(
                          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
                          child: Column(
                            children: [
                              TpActionTile(
                                key: const ValueKey('settings-help'),
                                icon: Icons.menu_book_rounded,
                                title: '使用帮助',
                                subtitle: '激活、配对、功能说明与常见问题',
                                onTap: () => context.push('/settings/help'),
                                tone: TpBadgeTone.primary,
                              ),
                              const Divider(indent: 16, endIndent: 16),
                              TpActionTile(
                                key: const ValueKey('settings-about'),
                                icon: Icons.info_outline_rounded,
                                title: '关于 TailPhone',
                                subtitle: '版本信息、隐私安全与第三方许可',
                                onTap: () => context.push('/settings/about'),
                                tone: TpBadgeTone.info,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 18),
                        Center(
                          child: TpText(
                            '切换角色不会卸载应用，也不会重装；旧会话、通知与特权桥会被回收。',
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

class _PreviewControls extends StatelessWidget {
  const _PreviewControls({
    required this.controller,
    required this.onCall,
    required this.onSms,
    required this.onToggleHome,
  });

  final TailPhoneController controller;
  final VoidCallback onCall;
  final VoidCallback onSms;
  final VoidCallback onToggleHome;

  @override
  Widget build(BuildContext context) {
    final home = controller.deviceById('home');
    return TpCard(
      padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
      child: Column(
        children: [
          TpActionTile(
            key: const ValueKey('preview-incoming-call'),
            icon: Icons.phone_callback_rounded,
            title: '模拟工作机来电',
            subtitle: controller.activeCall == null ? '让工作机 SIM 2 响铃，可在设备页选择接听' : '加入待接列表，不打断当前通话与音频路由',
            onTap: onCall,
            tone: TpBadgeTone.accent,
          ),
          const Divider(indent: 16, endIndent: 16),
          TpActionTile(
            key: const ValueKey('preview-incoming-sms'),
            icon: Icons.sms_outlined,
            title: '模拟海外机验证码短信',
            subtitle: '写入统一收件箱并增加该线路未读数，不影响其他设备',
            onTap: onSms,
            tone: TpBadgeTone.info,
          ),
          const Divider(indent: 16, endIndent: 16),
          TpActionTile(
            key: const ValueKey('preview-home-connection'),
            icon: home?.online ?? false ? Icons.wifi_off_rounded : Icons.wifi_rounded,
            title: home?.online == false ? '重新连接家用机' : '模拟家用机掉线',
            subtitle: home?.online == false
                ? '恢复在线并先同步快照；旧来电不会重新响铃'
                : '只影响家用机；其未决短信记为结果未知，其他 Host 保持正常',
            onTap: onToggleHome,
            tone: TpBadgeTone.warning,
          ),
        ],
      ),
    );
  }
}
