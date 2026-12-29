import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../services/pkg_installer.dart';
import '../../services/update_service.dart';

const String _talkroomRepoUrl = 'https://github.com/3310zx/talkroom';
const String talkroomLatestReleaseUrl = '$_talkroomRepoUrl/releases/latest';

/// macOS 桌面端统一检查更新入口（供设置页「关于」与系统菜单栏 `⌘U` 共用）。
///
/// 发现新版本且 Release 含 `.pkg` 资产时，提供应用内下载并自动拉起系统「安装器」
/// 覆盖安装；无 `.pkg` 资产或拉起失败时兜底打开 GitHub Releases 页。
Future<void> runMacosUpdateCheck(BuildContext context) async {
  void toast(String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> openReleasePage() async {
    try {
      await launchUrl(
        Uri.parse(talkroomLatestReleaseUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
  }

  try {
    final update = await UpdateService().fetchLatestRelease();
    final current = await UpdateService.currentVersion();
    if (!context.mounted) return;
    if (UpdateService.compareVersions(update.version, current) > 0) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('发现新版本 ${update.version}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (update.name.isNotEmpty && update.name != update.version)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      update.name,
                      style: TextStyle(
                        color: Theme.of(dialogContext)
                            .colorScheme
                            .onSurfaceVariant,
                      ),
                    ),
                  ),
                Text(update.body.isEmpty ? '暂无更新说明' : update.body),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('稍后'),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                openReleasePage();
              },
              child: const Text('前往 Releases 页'),
            ),
            if (update.hasPkg)
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  showMacosPkgDownloadDialog(context, update);
                },
                icon: const Icon(Icons.system_update_alt),
                label: const Text('下载并安装'),
              ),
          ],
        ),
      );
    } else {
      toast('当前已是最新版本 $current');
    }
  } on UpdateCheckException catch (e) {
    if (!context.mounted) return;
    if (e.type == UpdateCheckErrorType.rateLimited ||
        e.type == UpdateCheckErrorType.forbidden) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('检查更新暂时失败'),
          content: Text('${e.message}\n\n你也可以前往 GitHub Releases 页查看最新版本。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('稍后'),
            ),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                openReleasePage();
              },
              icon: const Icon(Icons.open_in_browser),
              label: const Text('前往 Releases 页'),
            ),
          ],
        ),
      );
    } else {
      toast(e.message.isEmpty ? '检查更新暂时失败，请稍后重试' : e.message);
    }
  } catch (_) {
    toast('检查更新暂时失败，请稍后重试');
  }
}

/// 打开 macOS `.pkg` 应用内下载并自动拉起安装器对话框。
Future<void> showMacosPkgDownloadDialog(
  BuildContext context,
  UpdateInfo update,
) async {
  final url = update.pkgUrl;
  if (url == null || url.isEmpty || !context.mounted) return;
  final version =
      update.version.startsWith('v') ? update.version : 'v${update.version}';
  HapticFeedback.mediumImpact();
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => MacosPkgDownloadDialog(
      url: url,
      fileName: 'talkroom_$version.pkg',
      releaseUrl: talkroomLatestReleaseUrl,
    ),
  );
}

class MacosPkgDownloadDialog extends StatefulWidget {
  const MacosPkgDownloadDialog({
    super.key,
    required this.url,
    required this.fileName,
    required this.releaseUrl,
  });

  final String url;
  final String fileName;
  final String releaseUrl;

  @override
  State<MacosPkgDownloadDialog> createState() => _MacosPkgDownloadDialogState();
}

class _MacosPkgDownloadDialogState extends State<MacosPkgDownloadDialog> {
  CancelToken? _cancelToken;
  bool _downloading = true;
  bool _launching = false;
  int _received = 0;
  int? _total;
  String? _error;
  String? _pkgPath;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    setState(() {
      _downloading = true;
      _launching = false;
      _error = null;
      _received = 0;
      _total = null;
      _pkgPath = null;
    });
    _cancelToken = CancelToken();
    try {
      final path = await PkgDownloader().downloadPkg(
        url: widget.url,
        fileName: widget.fileName,
        onProgress: (received, total) {
          if (!mounted) return;
          setState(() {
            _received = received;
            _total = total;
          });
        },
        cancelToken: _cancelToken,
      );
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _pkgPath = path;
      });
      await _install();
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：${e.message ?? '网络异常'}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _downloading = false;
        _error = '下载失败：$e';
      });
    }
  }

  Future<void> _install() async {
    final path = _pkgPath;
    if (path == null) return;
    setState(() => _launching = true);
    final ok = await PkgInstaller.install(path);
    if (!mounted) return;
    if (ok) {
      HapticFeedback.mediumImpact();
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).pop();
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            duration: Duration(seconds: 6),
            content: Text(
              '已打开系统安装器。若系统提示「无法验证」，请点「完成」后到 系统设置 → 隐私与安全性 点击「仍要打开」',
            ),
          ),
        );
      return;
    }
    setState(() {
      _launching = false;
      _error = '未能打开系统安装器（若 macOS 提示「无法验证」，属未公证正常拦截）：\n'
          '1. 请在系统弹窗点「完成」（勿移到废纸篓）；\n'
          '2. 前往 系统设置 → 隐私与安全性 点击「仍要打开」。\n\n'
          '安装包位置：\n$path';
    });
  }

  Future<void> _openSecuritySettings() async {
    try {
      await launchUrl(
        Uri.parse('x-apple.systempreferences:com.apple.preference.security?General'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
  }

  Future<void> _openRelease() async {
    try {
      await launchUrl(
        Uri.parse(widget.releaseUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
  }

  String _fmtMb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = _total == null || _total == 0
        ? 0.0
        : (_received / _total!).clamp(0.0, 1.0).toDouble();

    return AlertDialog(
      title: const Text('下载并安装更新'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_downloading) ...[
              LinearProgressIndicator(value: progress),
              const SizedBox(height: 12),
              Text(
                _total != null
                    ? '${_fmtMb(_received)} / ${_fmtMb(_total!)}'
                        '（${(progress * 100).toStringAsFixed(0)}%）'
                    : _fmtMb(_received),
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              Text(
                '下载完成后将自动打开系统安装器，覆盖安装 Talkroom',
                style: theme.textTheme.bodySmall,
                textAlign: TextAlign.center,
              ),
            ] else if (_launching) ...[
              const SizedBox(height: 8),
              const Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2.5),
                ),
              ),
              const SizedBox(height: 12),
              Text(
                '正在打开系统安装器…',
                style: theme.textTheme.bodyMedium,
                textAlign: TextAlign.center,
              ),
            ] else ...[
              Icon(
                Icons.error_outline,
                color: theme.colorScheme.error,
                size: 36,
              ),
              const SizedBox(height: 12),
              Text(
                _error ?? '安装包处理失败',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ],
        ),
      ),
      actions: _downloading
          ? [
              TextButton(
                onPressed: () => _cancelToken?.cancel(),
                child: const Text('取消'),
              ),
            ]
          : _launching
              ? null
              : [
                  TextButton(
                    onPressed: _openSecuritySettings,
                    child: const Text('打开隐私与安全性'),
                  ),
                  FilledButton.icon(
                    onPressed: _pkgPath == null ? null : _install,
                    icon: const Icon(Icons.system_update_alt),
                    label: const Text('重试安装'),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      _openRelease();
                    },
                    child: const Text('前往 Releases 页'),
                  ),
                ],
    );
  }
}
