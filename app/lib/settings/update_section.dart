import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../domain/tailphone_controller.dart';
import '../l10n/l10n.dart';
import '../shared/components.dart';
import '../theme/app_theme.dart';
import 'app_build_info.dart';
import 'app_update_service.dart';

enum _UpdatePhase { initializing, unsupported, checking, upToDate, downloading, ready, incompatible, error }

/// 设置页的「版本更新」区块。
///
/// 流程：进入设置页自动查询 GitHub Releases → 按当前构建类型（正式 / 预览）与
/// CPU 架构匹配安装包 → 发现新版本后自动下载（带进度）→ 用户点「安装更新」，
/// 先展示安装引导，再调用系统安装程序（原生 `installUpdate`）。
///
/// 安全约束：
/// - 只从项目自己的 GitHub Releases API 读取版本信息，安装包地址取自该响应；
/// - 原生侧只接受位于应用私有 update 缓存目录下的 APK，再用 FileProvider
///   临时授权给系统安装器（不暴露任意文件路径）；
/// - 若发布附件带了 `digest`（sha256），下载后校验摘要；大小不符一律拒绝。
class UpdateSection extends StatefulWidget {
  const UpdateSection({super.key, required this.controller});

  final TailPhoneController controller;

  @override
  State<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends State<UpdateSection> {
  final AppUpdateService _service = AppUpdateService();

  AppBuildInfo? _build;
  var _phase = _UpdatePhase.initializing;
  AppUpdateException? _error;
  AppRelease? _release;
  AppReleaseAsset? _asset;
  String? _downloadedPath;
  var _received = 0;
  var _total = 0;

  // 进程级缓存：避免每次进设置页都打 GitHub API（未登录限 60 次/小时）。
  static List<AppRelease>? _cachedReleases;
  static DateTime? _cachedAt;
  static const _cacheWindow = Duration(minutes: 10);

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    Map<String, Object?>? raw;
    try {
      raw = await widget.controller.nativeInvoke('getAppInfo');
    } catch (_) {
      raw = null;
    }
    if (!mounted) return;
    final info = raw != null && raw['ok'] == true ? AppBuildInfo.fromMap(raw) : AppBuildInfo.fallback;
    if (kIsWeb || !info.canInstallUpdates) {
      setState(() {
        _build = info;
        _phase = _UpdatePhase.unsupported;
      });
      return;
    }
    setState(() => _build = info);
    await _check();
  }

  Future<List<AppRelease>> _loadReleases({required bool force}) async {
    final cachedAt = _cachedAt;
    if (!force && _cachedReleases != null && cachedAt != null && DateTime.now().difference(cachedAt) < _cacheWindow) {
      return _cachedReleases!;
    }
    final releases = await _service.fetchReleases();
    _cachedReleases = releases;
    _cachedAt = DateTime.now();
    return releases;
  }

  Future<void> _check({bool force = false}) async {
    if (_phase == _UpdatePhase.checking || _phase == _UpdatePhase.downloading) return;
    setState(() {
      _phase = _UpdatePhase.checking;
      _error = null;
    });
    try {
      final releases = await _loadReleases(force: force);
      if (!mounted) return;
      final current = AppVersion.tryParse(_build?.versionName ?? '') ?? const AppVersion(0, 0, 0);
      final decision = decideUpdate(
        releases: releases,
        current: current,
        supportedAbis: _build?.abis ?? const <String>['arm64-v8a'],
        previewBuild: widget.controller.isDemo,
      );
      if (decision.release == null) {
        setState(() {
          _phase = _UpdatePhase.upToDate;
          _release = null;
          _asset = null;
          _downloadedPath = null;
        });
        return;
      }
      if (decision.asset == null) {
        setState(() {
          _phase = _UpdatePhase.incompatible;
          _release = decision.release;
          _asset = null;
          _downloadedPath = null;
        });
        return;
      }
      setState(() {
        _release = decision.release;
        _asset = decision.asset;
        _downloadedPath = null;
      });
      await _download();
    } on AppUpdateException catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = const AppUpdateException('查询更新失败。');
      });
    }
  }

  Future<void> _download() async {
    final asset = _asset;
    if (asset == null) return;
    setState(() {
      _phase = _UpdatePhase.downloading;
      _received = 0;
      _total = asset.size;
      _error = null;
    });
    try {
      final file = await _service.downloadAsset(
        asset: asset,
        directory: Directory(_build!.updateCacheDir),
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            if (total > 0) _total = total;
          });
        },
      );
      if (!mounted) return;
      setState(() {
        _downloadedPath = file.path;
        _phase = _UpdatePhase.ready;
      });
    } on AppUpdateException catch (error) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = error;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _phase = _UpdatePhase.error;
        _error = const AppUpdateException('下载中断，请重试。');
      });
    }
  }

  Future<void> _install() async {
    final release = _release;
    final version = release?.version;
    if (_downloadedPath == null || version == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final c = dialogContext.tp;
        return AlertDialog(
          icon: Icon(Icons.system_update_rounded, color: c.primary, size: 30),
          title: TpText(tr('安装更新 v{0}', [version.toString()])),
          content: const TpText(
            '系统会弹出安装确认。\n'
            '1. 如果提示「未知来源应用」，请允许 TailPhone 安装应用；\n'
            '2. 在系统安装界面点击「安装」，等待完成；\n'
            '3. 安装完成后打开新版即可，原有配对与设置会保留。\n\n'
            '更新包需与当前安装使用同一签名；若安装被拒绝，请确认安装包来自本项目的 GitHub Releases。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const TpText('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const TpText('继续安装'),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) return;
    await _launchInstaller();
  }

  Future<void> _launchInstaller() async {
    final path = _downloadedPath;
    if (path == null) return;
    Map<String, Object?>? result;
    try {
      result = await widget.controller.nativeInvoke('installUpdate', {'path': path});
    } catch (_) {
      result = null;
    }
    if (!mounted) return;
    if (result != null && result['ok'] == true) {
      showTpSnack(context, tr('已打开系统安装界面，请按提示完成安装。'));
      return;
    }
    final code = result?['code'] as String?;
    if (code == 'install_permission_required') {
      final go = await showDialog<bool>(
        context: context,
        builder: (dialogContext) {
          final c = dialogContext.tp;
          return AlertDialog(
            icon: Icon(Icons.settings_applications_rounded, color: c.warning, size: 30),
            title: const TpText('需要允许安装未知应用'),
            content: const TpText(
              'Android 需要你允许 TailPhone 安装应用，才能完成本次更新。'
              '点击「去设置」打开对应开关，允许后返回此处再次点击「安装更新」。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const TpText('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(dialogContext).pop(true),
                child: const TpText('去设置'),
              ),
            ],
          );
        },
      );
      if (go == true && mounted) {
        await widget.controller.nativeInvoke('openInstallPermissionSettings');
      }
      return;
    }
    if (code == 'update_not_found') {
      setState(() {
        _phase = _UpdatePhase.error;
        _error = const AppUpdateException('安装包已被清理，请重新检查更新。');
        _downloadedPath = null;
      });
      return;
    }
    if (code == 'invalid_package' || code == 'same_or_older') {
      setState(() {
        _phase = _UpdatePhase.error;
        _error = AppUpdateException(
          code == 'invalid_package' ? '安装包无效或与本应用不匹配，请重新检查更新。' : '该安装包版本不高于当前版本，无需更新。',
        );
        _downloadedPath = null;
      });
      return;
    }
    showTpSnack(context, tr('无法启动系统安装程序，请稍后重试。'), error: true);
  }

  Future<void> _openReleasePage() async {
    final url = _release?.htmlUrl ?? '';
    if (url.isEmpty || !url.startsWith('https://')) return;
    Map<String, Object?>? result;
    try {
      result = await widget.controller.nativeInvoke('openExternalUrl', {'url': url});
    } catch (_) {
      result = null;
    }
    if (!mounted) return;
    if (result != null && result['ok'] == true) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const TpText('打开发布页'),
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

  @override
  Widget build(BuildContext context) {
    final c = context.tp;
    final build = _build;
    final release = _release;
    final versionText = build == null
        ? '—'
        : 'v${build.versionName} · build ${build.versionCode}';
    final buildType = widget.controller.isDemo ? tr('预览构建') : tr('正式构建');
    final abiText = build == null ? '—' : build.abis.join(' / ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle(
          title: '版本更新',
          subtitle: '从 GitHub Releases 获取最新版本，自动匹配构建类型与 CPU 架构后下载并引导安装',
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
        ),
        TpCard(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(color: c.primarySoft, borderRadius: BorderRadius.circular(14)),
                    child: Icon(Icons.system_update_alt_rounded, size: 21, color: c.primary),
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TpText(versionText, style: context.texts.titleSmall),
                        const SizedBox(height: 3),
                        TpText(
                          tr('{0} · {1}', [buildType, abiText]),
                          style: context.texts.bodySmall?.copyWith(color: c.inkMuted),
                        ),
                      ],
                    ),
                  ),
                  TpBadge(
                    tr('GitHub'),
                    tone: TpBadgeTone.neutral,
                    dense: true,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ..._phaseChildren(context, c, release),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_phase == _UpdatePhase.checking || _phase == _UpdatePhase.downloading)
                    FilledButton.icon(
                      onPressed: null,
                      icon: const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      label: TpText(_phase == _UpdatePhase.checking ? '检查中…' : '下载中…'),
                    )
                  else
                    OutlinedButton.icon(
                      onPressed: () => _check(force: true),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const TpText('检查更新'),
                    ),
                  if (_phase == _UpdatePhase.ready)
                    FilledButton.icon(
                      onPressed: _install,
                      icon: const Icon(Icons.system_update_rounded, size: 18),
                      label: TpText('安装更新'),
                    ),
                  if (release != null && release.htmlUrl.isNotEmpty)
                    TextButton.icon(
                      onPressed: _openReleasePage,
                      icon: const Icon(Icons.open_in_new_rounded, size: 16),
                      label: TpText('查看发布页'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TpText(
                '更新包来自本项目的 GitHub Releases。下载会先写入应用私有缓存并校验大小/摘要；'
                '安装由 Android 系统安装器完成，需你确认并允许「安装未知应用」。',
                style: context.texts.bodySmall?.copyWith(color: c.inkMuted, height: 1.45),
              ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _phaseChildren(BuildContext context, TailPhoneColors c, AppRelease? release) {
    final version = release?.version;
    switch (_phase) {
      case _UpdatePhase.initializing:
        return const [TpText('正在读取版本信息…')];
      case _UpdatePhase.unsupported:
        return const [
          TpText('当前为预览构建或 Web 预览，不支持应用内更新。请在 Android 正式构建中使用；正式版可从 GitHub Releases 获取。'),
        ];
      case _UpdatePhase.checking:
        return const [TpText('正在从 GitHub 检查最新版本…')];
      case _UpdatePhase.upToDate:
        return const [
          Row(
            children: [
              Icon(Icons.verified_rounded, size: 18, color: Color(0xFF2C9C7B)),
              SizedBox(width: 6),
              Expanded(child: TpText('已是最新版本。')),
            ],
          ),
        ];
      case _UpdatePhase.incompatible:
        return [
          TpText(
            tr('发现新版本 v{0}，但没有适配当前设备（{1} · {2}）的安装包。', [
              version?.toString() ?? '',
              widget.controller.isDemo ? tr('预览构建') : tr('正式构建'),
              _build?.abis.join(' / ') ?? '—',
            ]),
            style: context.texts.bodySmall?.copyWith(color: c.warning),
          ),
        ];
      case _UpdatePhase.downloading:
        final ratio = _total > 0 ? (_received / _total).clamp(0.0, 1.0) : null;
        return [
          TpText(tr('发现新版本 v{0}，正在下载…', [version?.toString() ?? ''])),
          const SizedBox(height: 8),
          LinearProgressIndicator(value: ratio),
          const SizedBox(height: 6),
          TpText(
            tr('{0} / {1}', [formatBytes(_received), _total > 0 ? formatBytes(_total) : '—']),
            style: context.texts.bodySmall?.copyWith(color: c.inkMuted),
          ),
        ];
      case _UpdatePhase.ready:
        return [
          TpText(
            tr('新版本 v{0} 已下载，可以安装。', [version?.toString() ?? '']),
            style: context.texts.bodySmall?.copyWith(color: c.success),
          ),
        ];
      case _UpdatePhase.error:
        final error = _error;
        return [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: c.dangerSoft, borderRadius: BorderRadius.circular(12)),
            child: TpText(
              error == null ? tr('更新失败。') : tr(error.message, error.args),
              style: context.texts.bodySmall?.copyWith(color: c.danger, height: 1.45),
            ),
          ),
        ];
    }
  }
}
