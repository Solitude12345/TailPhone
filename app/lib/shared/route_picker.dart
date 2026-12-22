import 'package:material_ui/material_ui.dart';

import '../domain/models.dart';
import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../theme/app_theme.dart';
import 'components.dart';

typedef RouteChoice = ({String hostId, String profileId});

/// 统一的“设备 + SIM”选择面板。离线/非活动卡明确禁用，不会回退到默认卡。
Future<RouteChoice?> showRoutePicker(
  BuildContext context,
  TailPhoneController controller, {
  required bool forCall,
  String? selectedHostId,
  String? selectedProfileId,
  String title = '选择线路',
  String? subtitle,
}) {
  return showModalBottomSheet<RouteChoice>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheetContext) {
      final c = sheetContext.tp;
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.82),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TpSheetHeader(
              title: title,
              subtitle: subtitle ?? (forCall ? '将使用所选备用机与活动 SIM 原卡拨出' : '发送前会冻结这里的设备与 SIM，不从默认卡回退'),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                children: [
                  for (final device in controller.devices)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Container(
                        decoration: BoxDecoration(
                          color: c.surfaceRaised,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: c.border),
                        ),
                        padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                DeviceAvatar(hostId: device.hostId, size: 38, online: device.reachable),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      TpText(device.alias, style: context.texts.titleSmall),
                                      TpText(
                                        '${device.model} · ${device.online ? '在线' : '离线 · 上次 ${relativeTime(device.lastSeen)}'}',
                                        style: context.texts.bodySmall?.copyWith(color: c.inkMuted, fontSize: 12),
                                      ),
                                    ],
                                  ),
                                ),
                                if (!device.enabled)
                                  const TpBadge('已停用', tone: TpBadgeTone.danger, dense: true)
                                else if (!device.online)
                                  const TpBadge('离线', tone: TpBadgeTone.neutral, dense: true),
                              ],
                            ),
                            const SizedBox(height: 8),
                            for (final sim in device.sims)
                              _SimChoiceRow(
                                device: device,
                                sim: sim,
                                controller: controller,
                                forCall: forCall,
                                selected: selectedHostId == device.hostId && selectedProfileId == sim.id,
                                onTap: () {
                                  Navigator.of(sheetContext).pop<RouteChoice>(
                                    (hostId: device.hostId, profileId: sim.id),
                                  );
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _SimChoiceRow extends StatelessWidget {
  const _SimChoiceRow({
    required this.device,
    required this.sim,
    required this.controller,
    required this.forCall,
    required this.selected,
    required this.onTap,
  });

  final TailPhoneDevice device;
  final SimProfile sim;
  final TailPhoneController controller;
  final bool forCall;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final ready = forCall
        ? controller.routeReadyForCall(device.hostId, sim.id)
        : controller.routeReadyForSms(device.hostId, sim.id);
    String? reason;
    if (!ready) {
      if (!device.enabled) {
        reason = '设备已停用';
      } else if (!device.online) {
        reason = '设备离线，草稿会保留';
      } else if (!sim.enabled) {
        reason = 'SIM 已停用';
      } else if (!sim.active) {
        reason = '非活动号码，需先切换';
      } else if (forCall && !device.permissions.contains(PermissionScope.dial)) {
        reason = '未授予拨号权限';
      } else if (!forCall && !device.permissions.contains(PermissionScope.smsSend)) {
        reason = '未授予发信权限';
      } else {
        reason = '当前不可用';
      }
    }
    return Semantics(
      button: ready,
      enabled: ready,
      selected: selected,
      label: tr('${device.alias} ${sim.label} ${sim.tailLabel}${ready ? '' : '，不可用：$reason'}'),
      child: Material(
        color: selected ? c.primarySoft.withValues(alpha: 0.7) : Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          onTap: ready ? onTap : null,
          borderRadius: BorderRadius.circular(14),
          child: Opacity(
            opacity: ready ? 1 : 0.5,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Row(
                children: [
                  SignalBars(level: sim.signalLevel, color: ready ? c.ink : c.inkFaint),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText(
                          '${sim.label} · ${sim.carrier} · ${sim.tailLabel}',
                          style: context.texts.titleSmall?.copyWith(fontSize: 13.5),
                        ),
                        const SizedBox(height: 2),
                        TpText(
                          ready
                              ? '${sim.numberLabel} · ${sim.networkType} · ${sim.dataRegistered ? '业务已注册' : '等待注册'}'
                              : reason!,
                          style: context.texts.bodySmall?.copyWith(
                            color: ready ? c.inkMuted : c.warning,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Icon(
                    selected ? Icons.check_circle_rounded : (ready ? Icons.radio_button_unchecked_rounded : Icons.block_rounded),
                    size: 20,
                    color: selected ? c.primary : c.inkFaint,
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
