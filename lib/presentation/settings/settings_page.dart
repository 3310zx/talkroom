import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../application/providers/api_configs_provider.dart';
import '../../application/providers/cloud_sync_provider.dart';
import '../../application/providers/local_server_provider.dart';
import '../../application/providers/settings_provider.dart';
import '../../application/providers/sync_provider.dart';
import '../../core/constants.dart';
import '../../core/param_presets.dart';
import '../../core/platform.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../services/apk_downloader.dart';
import '../../services/context_compressor.dart';
import '../../services/update_service.dart';
import '../active_tasks/active_tasks_page.dart';
import '../memories/memories_page.dart';
import '../about/about_page.dart';
import '../api_config/api_config_list_page.dart';
import '../cache_hits/cache_hits_page.dart';
import '../performance/performance_stats_page.dart';
import '../prompt_templates/prompt_templates_page.dart';
import '../sync/cloud_sync_page.dart';
import '../sync/local_server_page.dart';
import '../sync/sync_setup_page.dart';
import 'backup_section.dart';
import 'macos_settings_page.dart';
import 'mcp_servers_page.dart';

/// 设置页（三栏右栏 / 移动端设置 Tab）。
///
/// 包含：API 配置管理、本地服务器（局域网）、参数设置占位。
class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key, this.bottomNavPresent = false});

  /// 外层是否已渲染底部 NavigationBar（竖屏手机单栏）。
  final bool bottomNavPresent;

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  /// 当前应用版本号（异步从 package_info_plus 读取，用于"检查更新"副标题展示）
  String _currentVersion = '…';

  @override
  void initState() {
    super.initState();
    _loadCurrentVersion();
  }

  Future<void> _loadCurrentVersion() async {
    try {
      final v = await UpdateService.currentVersion();
      if (mounted) setState(() => _currentVersion = v);
    } catch (_) {
      // 版本读取失败时保持占位符，不阻塞设置页
    }
  }

  @override
  Widget build(BuildContext context) {
    // macOS 桌面端使用「左侧分类导航 + 右侧详情面板」布局；
    // iPad / iPhone 保持原有移动端设置体验不变。
    if (AppPlatform.isMacOS) {
      return const MacosSettingsPage();
    }

    final apiConfigs = ref.watch(apiConfigsProvider);
    final serverStatus = ref.watch(localServerStatusProvider);
    final settings = ref.watch(settingsProvider);
    final syncStatus = ref.watch(syncStatusProvider);
    final cloudSyncStatus = ref.watch(cloudSyncStatusProvider);
    final themeMode = AppThemeMode.fromValue(
      settings[AppConstants.settingThemeMode],
    );
    final seedMode = AppSeedMode.fromValue(
      settings[AppConstants.settingThemeSeedMode],
    );

    final bottomInset =
        widget.bottomNavPresent ? 0.0 : MediaQuery.viewPaddingOf(context).bottom;
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: SafeArea(
        top: false,
        bottom: false,
        child: ListView(
          padding: EdgeInsets.only(bottom: 16 + bottomInset),
          children: [
          _sectionHeader('外观'),
          ListTile(
            leading: const Icon(Icons.brightness_6_outlined),
            title: const Text('主题模式'),
            subtitle: Text(themeMode.label),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editThemeMode,
          ),
          ListTile(
            leading: const Icon(Icons.palette_outlined),
            title: const Text('主题色'),
            subtitle: Text(_seedModeSubtitle(seedMode, settings)),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editThemeSeedMode,
          ),
          ListTile(
            leading: const Icon(Icons.restart_alt),
            title: const Text('启动行为'),
            subtitle: Text(
              settings[AppConstants.settingStartupBehavior] ==
                      AppConstants.startupBehaviorLast
                  ? '进入应用时回到退出时的对话'
                  : '进入应用时创建新对话',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _editStartupBehavior,
          ),

          const Divider(),
          _sectionHeader('API 配置'),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('服务商管理'),
            subtitle: Text(
              apiConfigs.isEmpty
                  ? '尚未添加服务商'
                  : '${apiConfigs.length} 个服务商 · ${apiConfigs.where((c) => c.enabled).length} 在线',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openListPage(),
          ),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: const Text('工具与 MCP 插件'),
            subtitle: Text(
              settings[AppConstants.settingWebFetchEnabled] == '1'
                  ? '已开启内置网页抓取 · 支持 HTTP/SSE MCP'
                  : '配置联网网页抓取与 HTTP/SSE MCP 服务',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const McpServersPage()),
            ),
          ),

          const Divider(),
          _sectionHeader('主动消息（P1）'),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('主动消息'),
            subtitle: const Text('定时任务：让 LLM 主动向会话发消息'),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const ActiveTasksPage(),
              ),
            ),
          ),

          const Divider(),
          _sectionHeader('局域网同步（P1）'),

          // 扫码配对为移动端专属入口（手机扫电脑端二维码），桌面/Web 端隐藏
          if (AppPlatform.isMobile)
            ListTile(
              leading: Icon(
                syncStatus.connected
                    ? Icons.cloud_done
                    : (syncStatus.enabled ? Icons.cloud_queue : Icons.cloud_off),
                color: syncStatus.connected
                    ? Theme.of(context).colorScheme.primary
                    : (syncStatus.enabled
                        ? Theme.of(context).colorScheme.tertiary
                        : null),
              ),
              title: const Text('消息同步 / 配对'),
              subtitle: Text(
                syncStatus.enabled
                    ? (syncStatus.connected
                        ? '已连接 ${syncStatus.host}:${syncStatus.port}'
                        : '已配对，等待连接')
                    : '未开启同步',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const SyncSetupPage()),
              ),
            ),
          ListTile(
            leading: serverStatus == null
                ? const Icon(Icons.lan_outlined)
                : Icon(
                    Icons.lan,
                    color: Theme.of(context).colorScheme.primary,
                  ),
            title: Text(serverStatus == null ? '本地服务器未启动' : '本地服务器运行中'),
            subtitle: Text(
              serverStatus == null
                  ? '电脑端作为权威源集中存储聊天记录'
                  : '端口 ${serverStatus.port} · 已配对 ${serverStatus.pairedDevices} 台'
                      '${serverStatus.pairCode == null || serverStatus.pairCode!.isEmpty ? '' : ' · 配对码 ${serverStatus.pairCode}'}',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const LocalServerPage()),
            ),
          ),
          ListTile(
            leading: Icon(
              cloudSyncStatus.enabled
                  ? Icons.cloud_done_outlined
                  : Icons.cloud_sync_outlined,
              color: cloudSyncStatus.enabled
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
            title: const Text('Cloudflare 自动云同步'),
            subtitle: Text(
              cloudSyncStatus.enabled
                  ? (cloudSyncStatus.syncing
                      ? '正在同步…'
                      : (cloudSyncStatus.lastError ??
                          (cloudSyncStatus.lastSyncAtMs == null
                              ? '已开启，等待首次同步'
                              : '已开启 · 最近同步 ${DateTime.fromMillisecondsSinceEpoch(cloudSyncStatus.lastSyncAtMs!).toLocal().toString().substring(11, 19)}')))
                  : '电脑关机或外出时通过 Cloudflare 免费额度跨网同步',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CloudSyncPage()),
            ),
          ),

          const Divider(),
          _sectionHeader('性能'),
          ListTile(
            leading: const Icon(Icons.speed_outlined),
            title: const Text('命中缓存'),
            subtitle: const Text('查看历史请求的缓存命中情况（token 命中率）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const CacheHitsPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.bar_chart),
            title: const Text('性能图表'),
            subtitle: const Text('最近请求耗时与 Token 用量统计（柱状图）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const PerformanceStatsPage()),
            ),
          ),

          const Divider(),
          _sectionHeader('参数设置'),

          ListTile(
            leading: const Icon(Icons.tune),
            title: const Text('默认参数'),
            subtitle: Text(
              'temperature=${settings[AppConstants.settingTemperature] ?? '0.7'} '
              'max_tokens=${settings[AppConstants.settingMaxTokens] ?? '2048'} '
              'top_p=${settings[AppConstants.settingTopP] ?? '1.0'} '
              'freq=${settings[AppConstants.settingFrequencyPenalty] ?? '0.0'} '
              'pres=${settings[AppConstants.settingPresencePenalty] ?? '0.0'}',
            ),
            onTap: _editDefaultParams,
          ),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('System Prompt 模板'),
            subtitle: const Text('创建 / 编辑 / 切换模板，导入导出（JSON / 文本）'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const PromptTemplatesPage(),
              ),
            ),
          ),
          // 功能三：记忆库管理入口。
          ListTile(
            leading: const Icon(Icons.bookmark_outline),
            title: const Text('记忆库'),
            subtitle: const Text('浏览 / 搜索 / 添加 / 删除 / 置顶全局与会话记忆'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const MemoriesPage()),
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.auto_awesome_outlined),
            title: const Text('跨会话全局记忆（GPT 风格）'),
            subtitle: const Text('开启后自动将全局记忆注入所有新对话（默认关闭）'),
            value: settings[AppConstants.settingGlobalMemoryEnabled] == '1',
            onChanged: (v) => ref
                .read(settingsProvider.notifier)
                .set(AppConstants.settingGlobalMemoryEnabled, v ? '1' : '0'),
          ),
          if (settings[AppConstants.settingGlobalMemoryEnabled] == '1')
            SwitchListTile(
              secondary: const Icon(Icons.psychology_outlined),
              title: const Text('允许 AI 自动保存/遗忘记忆'),
              subtitle: const Text('对话中自动识别长期偏好并写入记忆库，支持一键撤销'),
              value: settings[AppConstants.settingAutoMemoryToolEnabled] != '0',
              onChanged: (v) => ref.read(settingsProvider.notifier).set(
                  AppConstants.settingAutoMemoryToolEnabled, v ? '1' : '0'),
            ),
          SwitchListTile(
            secondary: const Icon(Icons.history_edu_outlined),
            title: const Text('允许 AI 检索历史聊天记录'),
            subtitle: const Text('按需通过本地全文检索回忆过往会话片段（默认关闭）'),
            value: settings[AppConstants.settingChatHistoryToolEnabled] == '1',
            onChanged: (v) => ref.read(settingsProvider.notifier).set(
                AppConstants.settingChatHistoryToolEnabled, v ? '1' : '0'),
          ),

          const BackupSection(),

          const Divider(),
          // v1.2.24 上下文压缩（参考 deepx-code 的分层 + 摘要合并）。
          _sectionHeader('上下文压缩'),
          ListTile(
            leading: const Icon(Icons.compress),
            title: const Text('上下文压缩'),
            subtitle: Text(_compressionSubtitle(settings)),
            onTap: _editContextCompression,
          ),

          const Divider(),
          _sectionHeader('关于'),
          // R21：关于页入口（版本号、更新日志、开源信息、GitHub Releases）。
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text('关于 ${AppConstants.appName}'),
            subtitle: Text('版本 $_currentVersion · 更新日志 · 开源信息'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const AboutPage()),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.system_update_alt_outlined),
            title: const Text('检查更新'),
            subtitle: Text('当前版本 $_currentVersion'),
            trailing: const Icon(Icons.chevron_right),
            onTap: _checkForUpdate,
          ),
        ],
      ),
      ),
    );
  }

  Widget _sectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: Theme.of(context).colorScheme.primary,
            ),
      ),
    );
  }

  /// 选择主题模式（跟随系统 / 浅色 / 深色），持久化到 settings 表。
  Future<void> _editThemeMode() async {
    final current = AppThemeMode.fromValue(
      ref.read(settingsProvider)[AppConstants.settingThemeMode],
    );
    final selected = await showDialog<AppThemeMode>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('主题模式'),
        children: [
          RadioGroup<AppThemeMode>(
            groupValue: current,
            onChanged: (value) {
              if (value != null) Navigator.of(context).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final mode in AppThemeMode.values)
                  RadioListTile<AppThemeMode>(
                    value: mode,
                    title: Text(mode.label),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected == null || selected == current) return;
    await ref
        .read(settingsProvider.notifier)
        .set(AppConstants.settingThemeMode, selected.value);
  }

  /// 「主题色」入口副标题。
  String _seedModeSubtitle(
    AppSeedMode mode,
    Map<String, String?> settings,
  ) {
    switch (mode) {
      case AppSeedMode.custom:
        final hex = settings[AppConstants.settingThemeCustomSeed];
        return '自定义 ${hex == null || hex.isEmpty ? '（未设置，默认微信绿）' : hex}';
      case AppSeedMode.monet:
        return '莫奈 · 跟随系统壁纸动态取色（Android 12+）';
      case AppSeedMode.preset:
        return '默认（微信绿）';
    }
  }

  /// 选择主题取色源（preset / custom / monet），持久化到 settings 表。
  ///
  /// bottom sheet 内支持：模式切换、预设色板点选、HEX 输入，实时预览主色效果。
  Future<void> _editThemeSeedMode() async {
    final settings = ref.read(settingsProvider);
    final initialMode =
        AppSeedMode.fromValue(settings[AppConstants.settingThemeSeedMode]);
    final initialHex = settings[AppConstants.settingThemeCustomSeed] ?? '';
    var mode = initialMode;
    var hex = initialHex;
    var hexValid = AppTheme.parseHexColor(hex) != null;
    final hexController = TextEditingController(text: hex);
    try {
      final confirmed = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerLow,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (sheetContext) => StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final previewSeed = mode == AppSeedMode.custom
                ? (AppTheme.parseHexColor(hex) ?? AppTheme.brandGreen)
                : AppTheme.brandGreen;
            final previewScheme =
                ColorScheme.fromSeed(seedColor: previewSeed);
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 20,
                  right: 20,
                  top: 12,
                  bottom: 16 + MediaQuery.of(sheetContext).viewInsets.bottom,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        decoration: BoxDecoration(
                          color:
                              Theme.of(sheetContext).colorScheme.outlineVariant,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      '主题色',
                      style: Theme.of(sheetContext).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '选择取色来源；自定义模式下可从预设色板取色或直接输入 HEX，效果实时预览。',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(sheetContext).colorScheme.outline,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _SeedPreviewCard(scheme: previewScheme, mode: mode),
                    const SizedBox(height: 12),
                    RadioGroup<AppSeedMode>(
                      groupValue: mode,
                      onChanged: (value) {
                        if (value == null) return;
                        setSheetState(() {
                          mode = value;
                          if (value == AppSeedMode.custom && !hexValid) {
                            hex = '#07C160';
                            hexController.text = hex;
                            hexValid = true;
                          }
                        });
                      },
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final m in AppSeedMode.values)
                            RadioListTile<AppSeedMode>(
                              value: m,
                              contentPadding: EdgeInsets.zero,
                              title: Text(m.label),
                              subtitle: m == AppSeedMode.monet
                                  ? const Text(
                                      '跟随系统壁纸动态取色，需 Android 12+',
                                    )
                                  : (m == AppSeedMode.custom
                                      ? const Text(
                                          '预设色板或 HEX 输入自定义主色',
                                        )
                                      : null),
                            ),
                        ],
                      ),
                    ),
                    if (mode == AppSeedMode.custom) ...[
                      const SizedBox(height: 4),
                      Text(
                        '预设色板',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Theme.of(sheetContext).colorScheme.outline,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        children: [
                          for (final c in AppTheme.presetPalette)
                            _paletteDot(
                              c,
                              selected: AppTheme.parseHexColor(hex) == c,
                              onTap: () => setSheetState(() {
                                hex = '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
                                hexController.text = hex;
                                hexValid = true;
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: hexController,
                        decoration: InputDecoration(
                          labelText: 'HEX 色值',
                          hintText: '#07C160',
                          errorText: hex.isEmpty || hexValid
                              ? null
                              : '无效 HEX 色值',
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          isDense: true,
                        ),
                        onChanged: (v) => setSheetState(() {
                          hex = v;
                          hexValid = AppTheme.parseHexColor(v) != null;
                        }),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () {
                        if (mode == AppSeedMode.custom && !hexValid) return;
                        Navigator.of(sheetContext).pop(true);
                      },
                      child: const Text('确定'),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
      if (confirmed != true) return;
      final notifier = ref.read(settingsProvider.notifier);
      await notifier.set(AppConstants.settingThemeSeedMode, mode.value);
      if (mode == AppSeedMode.custom) {
        final parsed = AppTheme.parseHexColor(hex);
        if (parsed != null) {
          final normalized =
              '#${(parsed.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
          await notifier.set(
            AppConstants.settingThemeCustomSeed,
            normalized,
          );
        }
      }
    } finally {
      hexController.dispose();
    }
  }

  /// 预设色板圆形色块（选中态带描边与勾选图标）。
  Widget _paletteDot(
    Color color, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(
            color: selected
                ? Theme.of(context).colorScheme.onSurface
                : Theme.of(context).colorScheme.outlineVariant,
            width: selected ? 3 : 1,
          ),
        ),
        child: selected
            ? Icon(
                Icons.check,
                size: 16,
                color: color.computeLuminance() > 0.5
                    ? Colors.black87
                    : Colors.white,
              )
            : null,
      ),
    );
  }

  /// 选择启动行为（回到退出时的对话 / 创建新对话），持久化到 settings 表。
  Future<void> _editStartupBehavior() async {
    final current =
        ref.read(settingsProvider)[AppConstants.settingStartupBehavior];
    final selected = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('启动行为'),
        children: [
          RadioGroup<String>(
            groupValue: current == AppConstants.startupBehaviorLast
                ? AppConstants.startupBehaviorLast
                : AppConstants.startupBehaviorNew,
            onChanged: (value) {
              if (value != null) Navigator.of(context).pop(value);
            },
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: const [
                RadioListTile<String>(
                  value: AppConstants.startupBehaviorLast,
                  title: Text('进入应用时回到退出时的对话'),
                ),
                RadioListTile<String>(
                  value: AppConstants.startupBehaviorNew,
                  title: Text('进入应用时创建新对话'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (selected == null || selected == current) return;
    await ref
        .read(settingsProvider.notifier)
        .set(AppConstants.settingStartupBehavior, selected);
  }

  Future<void> _openListPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const ApiConfigListPage()),
    );
  }

  /// 检查更新：请求 GitHub Releases API，与当前版本比对后弹窗提示。
  ///
  /// - 有新版本：显示新版本号、Release 名称与更新说明，提供 APK 下载按钮；
  /// - 无新版本：提示已是最新版本；
  /// - 请求失败/解析失败：提示检查失败原因。
  Future<void> _checkForUpdate() async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Dialog(
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 24, vertical: 20),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              SizedBox(width: 16),
              Text('正在检查更新…'),
            ],
          ),
        ),
      ),
    );

    try {
      final update = await UpdateService().fetchLatestRelease();
      final current = await UpdateService.currentVersion();
      if (!mounted) return;
      navigator.pop();
      if (UpdateService.compareVersions(update.version, current) > 0) {
        await _showUpdateDialog(update);
      } else {
        _showSnack('当前已是最新版本 $current');
      }
    } on UpdateCheckException catch (e) {
      if (!mounted) return;
      navigator.pop();
      if (e.type == UpdateCheckErrorType.rateLimited ||
          e.type == UpdateCheckErrorType.forbidden) {
        await _showUpdateFailedDialog(e.message);
      } else {
        _showSnack(e.message.isEmpty ? '检查更新暂时失败，请稍后重试' : e.message);
      }
    } catch (_) {
      if (!mounted) return;
      navigator.pop();
      _showSnack('检查更新暂时失败，请稍后重试');
    }
  }

  /// 403（限流/被拒）引导对话框：提示稍后重试，并提供直链下载兜底与手动重试。
  Future<void> _showUpdateFailedDialog(String reason) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('检查更新暂时失败'),
        content: Text(
          AppPlatform.isDesktop
              ? '$reason\n\n你也可以前往 GitHub Releases 页查看最新版本。'
              : '$reason\n\n你也可以直接下载最新版 APK 安装。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('稍后'),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(context).pop();
              _checkForUpdate();
            },
            child: const Text('重试'),
          ),
          if (AppPlatform.isDesktop)
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                _openReleasePage();
              },
              icon: const Icon(Icons.open_in_browser),
              label: const Text('前往 Releases 页'),
            )
          else
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                _downloadDirectLatest();
              },
              icon: const Icon(Icons.download),
              label: const Text('下载最新版'),
            ),
        ],
      ),
    );
  }

  /// 桌面端：打开 GitHub Releases 最新版本页（dmg 由用户经浏览器下载安装）。
  void _openReleasePage() {
    launchUrl(
      Uri.parse('https://github.com/3310zx/talkroom/releases/latest'),
      mode: LaunchMode.externalApplication,
    );
  }

  /// 403 兜底：GitHub Releases 最新 APK 直链（releases/latest/download），
  /// 复用 _DownloadDialog / ApkDownloader 应用内下载能力。
  void _downloadDirectLatest() {
    const directUrl =
        'https://github.com/3310zx/talkroom/releases/latest/download/app-release.apk';
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _DownloadDialog(
        url: directUrl,
        fileName: 'llm_chat_app_latest.apk',
      ),
    );
  }

  /// 有新版本时的更新对话框：版本号、Release 名称、更新说明、下载按钮。
  Future<void> _showUpdateDialog(UpdateInfo update) async {
    final canDownload = update.apkUrl != null && update.apkUrl!.isNotEmpty;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('发现新版本 ${update.version}'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (update.name.isNotEmpty && update.name != update.version)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    update.name,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                ),
              Text(
                update.body.isEmpty ? '暂无更新说明' : update.body,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('稍后'),
          ),
          if (canDownload)
            FilledButton.icon(
              onPressed: () {
                Navigator.of(context).pop();
                _showDownloadDialog(update);
              },
              icon: const Icon(Icons.download),
              label: const Text('下载 APK'),
            ),
        ],
      ),
    );
  }

  /// 应用内下载对话框：下载进度 / 完成态「安装」按钮 / 失败重试。
  Future<void> _showDownloadDialog(UpdateInfo update) async {
    final version = update.version.startsWith('v')
        ? update.version
        : 'v${update.version}';
    final url = update.apkUrl;
    if (url == null || url.isEmpty) return;
    final fileName = 'talkroom_$version.apk';
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _DownloadDialog(url: url, fileName: fileName),
    );
  }

  void _showSnack(String message) => showToast(context, message);

  /// 编辑全局默认参数（PRD 4.5.1：temperature/max_tokens/top_p/system_prompt；
  /// R14：增加 frequency_penalty / presence_penalty 与参数预设）。
  Future<void> _editDefaultParams() async {
    final settings = ref.read(settingsProvider);
    final temperatureCtrl = TextEditingController(
        text: settings[AppConstants.settingTemperature] ??
            '${AppConstants.defaultTemperature}');
    final maxTokensCtrl = TextEditingController(
        text: settings[AppConstants.settingMaxTokens] ??
            '${AppConstants.defaultMaxTokens}');
    final topPCtrl = TextEditingController(
        text: settings[AppConstants.settingTopP] ?? '${AppConstants.defaultTopP}');
    final frequencyCtrl = TextEditingController(
        text: settings[AppConstants.settingFrequencyPenalty] ??
            '${AppConstants.defaultFrequencyPenalty}');
    final presenceCtrl = TextEditingController(
        text: settings[AppConstants.settingPresencePenalty] ??
            '${AppConstants.defaultPresencePenalty}');
    final systemPromptCtrl = TextEditingController(
        text: settings[AppConstants.settingSystemPrompt] ?? '');
    // 功能二：全局提示词（global_prompt）——始终附加、不被会话/模板覆盖。
    final globalPromptCtrl = TextEditingController(
        text: settings[AppConstants.settingGlobalPrompt] ?? '');
    String selectedPreset = '';

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('默认参数'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // R14：参数预设一键切换（创意/严谨/代码）。
              StatefulBuilder(
                builder: (context, setDialogState) => Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('参数预设'),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final preset in kParamPresets)
                          ChoiceChip(
                            label: Text(preset.name),
                            selected: selectedPreset == preset.name,
                            onSelected: (_) {
                              setDialogState(() {
                                selectedPreset = preset.name;
                                temperatureCtrl.text =
                                    preset.temperature.toString();
                                maxTokensCtrl.text = preset.maxTokens.toString();
                                topPCtrl.text = preset.topP.toString();
                                frequencyCtrl.text =
                                    preset.frequencyPenalty.toString();
                                presenceCtrl.text =
                                    preset.presencePenalty.toString();
                              });
                            },
                          ),
                      ],
                    ),
                    if (selectedPreset.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 4, bottom: 8),
                        child: Text(
                          kParamPresets
                              .firstWhere((p) => p.name == selectedPreset)
                              .description,
                          style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              TextField(
                controller: temperatureCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'temperature（0.0 ~ 2.0，默认 0.7）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: maxTokensCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'max_tokens（1 ~ 上限，默认 2048）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: topPCtrl,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'top_p（0.0 ~ 1.0，默认 1.0）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: frequencyCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                    decimal: true, signed: true),
                decoration: const InputDecoration(
                  labelText: 'frequency_penalty（-2.0 ~ 2.0，默认 0.0）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: presenceCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                    decimal: true, signed: true),
                decoration: const InputDecoration(
                  labelText: 'presence_penalty（-2.0 ~ 2.0，默认 0.0）',
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: systemPromptCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'system_prompt（可选）',
                ),
              ),
              const SizedBox(height: 8),
              // 功能二：全局提示词 —— 始终附加在所有请求最前，不被会话覆盖。
              TextField(
                controller: globalPromptCtrl,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: '全局提示词（可选）',
                  helperText: '始终附加在所有请求前，不受会话/模板覆盖',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved != true) return;
    if (!mounted) return;

    final temp = double.tryParse(temperatureCtrl.text.trim());
    final maxTok = int.tryParse(maxTokensCtrl.text.trim());
    final topP = double.tryParse(topPCtrl.text.trim());
    final freq = double.tryParse(frequencyCtrl.text.trim());
    final presence = double.tryParse(presenceCtrl.text.trim());
    if (temp == null || temp < 0 || temp > 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('temperature 需为 0.0 ~ 2.0 的数字')),
      );
      return;
    }
    if (maxTok == null || maxTok < 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('max_tokens 需为不小于 1 的整数')),
      );
      return;
    }
    if (topP == null || topP < 0 || topP > 1) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('top_p 需为 0.0 ~ 1.0 的数字')),
      );
      return;
    }
    if (freq == null || freq < -2 || freq > 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('frequency_penalty 需为 -2.0 ~ 2.0 的数字')),
      );
      return;
    }
    if (presence == null || presence < -2 || presence > 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('presence_penalty 需为 -2.0 ~ 2.0 的数字')),
      );
      return;
    }
    final notifier = ref.read(settingsProvider.notifier);
    await notifier.set(
        AppConstants.settingTemperature, temperatureCtrl.text.trim());
    await notifier.set(
        AppConstants.settingMaxTokens, maxTokensCtrl.text.trim());
    await notifier.set(AppConstants.settingTopP, topPCtrl.text.trim());
    await notifier.set(AppConstants.settingFrequencyPenalty, frequencyCtrl.text.trim());
    await notifier.set(AppConstants.settingPresencePenalty, presenceCtrl.text.trim());
    await notifier.set(
        AppConstants.settingSystemPrompt, systemPromptCtrl.text.trim());
    // 功能二：全局提示词保存。
    await notifier.set(
        AppConstants.settingGlobalPrompt, globalPromptCtrl.text.trim());
  }

  /// v1.2.24「上下文压缩」副标题：展示当前生效的压缩配置。
  String _compressionSubtitle(Map<String, String?> settings) {
    final config = ContextCompressionConfig.fromSettings(settings);
    if (!config.enabled) return '已关闭 · 不自动压缩历史上下文';
    return '窗口 ${config.contextWindow} token · 达 ${config.triggerPercent}%'
        '（约 ${config.triggerTokens} token）自动压缩 · '
        '尾部保留 ${config.tailKeepTokens} · 摘要 ≤ ${config.summaryMaxChars} 字';
  }

  /// v1.2.24「上下文压缩」配置弹窗。
  ///
  /// 参考 deepx-code 的压缩策略：达到上下文窗口的触发阈值后，尾部保留
  /// 最近若干 token 的消息不压缩，更早消息由 LLM 压成摘要并与已有摘要合并。
  Future<void> _editContextCompression() async {
    final settings = ref.read(settingsProvider);
    final config = ContextCompressionConfig.fromSettings(settings);
    var enabled = config.enabled;
    final windowCtrl = TextEditingController(text: '${config.contextWindow}');
    final percentCtrl = TextEditingController(text: '${config.triggerPercent}');
    final tailCtrl = TextEditingController(text: '${config.tailKeepTokens}');
    final charsCtrl = TextEditingController(text: '${config.summaryMaxChars}');

    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('上下文压缩'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('自动压缩'),
                  subtitle: const Text('估算用量达到阈值后，自动把较早历史压成摘要'),
                  value: enabled,
                  onChanged: (value) => setDialogState(() => enabled = value),
                ),
                const SizedBox(height: 4),
                TextField(
                  controller: windowCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '上下文窗口（token，默认 64000）',
                    helperText: '与当前模型支持的上下文长度保持一致',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: percentCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '触发阈值（%，默认 70）',
                    helperText: '估算用量达到窗口的该比例时触发压缩',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: tailCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '尾部保留（token，默认 20000）',
                    helperText: '最近这部分消息原样保留，不参与摘要',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: charsCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '摘要最大字数（默认 800）',
                    helperText: '压缩后摘要的长度上限',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
    if (saved != true || !mounted) return;

    final window = int.tryParse(windowCtrl.text.trim());
    final percent = int.tryParse(percentCtrl.text.trim());
    final tail = int.tryParse(tailCtrl.text.trim());
    final chars = int.tryParse(charsCtrl.text.trim());
    if (window == null || window < 1000 || window > 4000000) {
      _showSnack('上下文窗口需为 1000 ~ 4000000 的整数');
      return;
    }
    if (percent == null || percent < 1 || percent > 100) {
      _showSnack('触发阈值需为 1 ~ 100 的整数');
      return;
    }
    if (tail == null || tail < 1 || tail >= window) {
      _showSnack('尾部保留需为不小于 1 且小于上下文窗口的整数');
      return;
    }
    if (chars == null || chars < 100 || chars > 5000) {
      _showSnack('摘要最大字数需为 100 ~ 5000 的整数');
      return;
    }
    // v1.2.25（P3-07）：交叉校验 —— 尾部保留预算若不小于「窗口 × 触发阈值」，
    // 压缩永远切不出更早消息，只会空转（触发后无待压缩内容）。
    final trigger = (window * percent / 100).round();
    if (tail >= trigger) {
      _showSnack('尾部保留（$tail token）需小于触发阈值'
          '（$trigger token = 窗口 $window × $percent%），'
          '否则压缩切不出待压缩内容，会一直空转');
      return;
    }

    final notifier = ref.read(settingsProvider.notifier);
    await notifier.set(
        AppConstants.settingContextCompressionEnabled, enabled ? '1' : '0');
    await notifier.set(AppConstants.settingContextWindowTokens, '$window');
    await notifier.set(AppConstants.settingContextTriggerPercent, '$percent');
    await notifier.set(AppConstants.settingContextTailKeepTokens, '$tail');
    await notifier.set(AppConstants.settingContextSummaryMaxChars, '$chars');
    if (!mounted) return;
    _showSnack('上下文压缩设置已保存');
  }
}

/// 应用内下载对话框（设置页「检查更新 → 下载 APK」）。
///
/// 状态机：downloading（进度 + 取消）→ done（安装 / 重新下载）/
/// failed（重试）。下载完成后展示「安装」按钮，经 FileProvider +
/// ACTION_VIEW 拉起系统安装器；Android 8+ 未开启「安装未知应用」权限时
/// 原生层会先跳转系统设置引导。
class _DownloadDialog extends StatefulWidget {
  const _DownloadDialog({required this.url, required this.fileName});

  final String url;
  final String fileName;

  @override
  State<_DownloadDialog> createState() => _DownloadDialogState();
}

class _DownloadDialogState extends State<_DownloadDialog> {
  CancelToken? _cancelToken;
  bool _downloading = true;
  int _received = 0;
  int? _total;
  String? _error;
  String? _apkPath;

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    final token = _cancelToken;
    if (token != null && !token.isCancelled) {
      token.cancel('dialog disposed');
    }
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _downloading = true;
      _error = null;
      _received = 0;
      _total = null;
      _apkPath = null;
    });
    _cancelToken = CancelToken();
    try {
      final path = await ApkDownloader().downloadApk(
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
        _apkPath = path;
      });
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      if (!mounted) return;
      final status = e.response?.statusCode;
      final friendly = switch (status) {
        404 => '安装包暂未就绪或链接已失效（404），请点击下方「前往 Releases」在浏览器下载，或稍后重试。',
        403 => 'GitHub 下载请求受限（403），请点击「前往 Releases」在浏览器下载。',
        502 || 503 || 504 => 'GitHub 服务器或代理暂时不可用（$status），请稍后重试或前往 Releases 页下载。',
        _ when e.type == DioExceptionType.connectionTimeout ||
                e.type == DioExceptionType.receiveTimeout ||
                e.type == DioExceptionType.sendTimeout =>
          '下载超时，请检查网络或切换网络后重试。',
        _ when e.type == DioExceptionType.connectionError =>
          '网络连接失败，请检查网络后重试。',
        _ => '下载失败${status != null ? '（HTTP $status）' : ''}，请稍后重试或前往 Releases 页下载。',
      };
      setState(() {
        _downloading = false;
        _error = friendly;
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
    final path = _apkPath;
    if (path == null) return;
    if (!AppPlatform.isAndroid) {
      _toast('当前平台不支持直接安装 APK。文件已保存到：\n$path');
      return;
    }
    final ok = await ApkInstaller.install(path);
    if (!ok && mounted) {
      _toast('未能拉起安装器。Android 8+ 需先开启「安装未知应用」权限，'
          '请到系统设置完成授权后重新点击安装。');
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  String _fmtMb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = _total == null || _total == 0
        ? 0.0
        : (_received / _total!).clamp(0.0, 1.0).toDouble();

    return AlertDialog(
      title: const Text('下载新版本'),
      content: SizedBox(
        width: 320,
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
            ] else if (_apkPath != null) ...[
              Icon(Icons.check_circle,
                  color: theme.colorScheme.primary, size: 40),
              const SizedBox(height: 12),
              Text('下载完成 · ${_fmtMb(_received)}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium),
              const SizedBox(height: 4),
              Text('APK 已保存到应用目录，点击「安装」使用系统安装器',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall),
            ] else ...[
              Icon(Icons.error_outline, color: theme.colorScheme.error, size: 36),
              const SizedBox(height: 12),
              Text(_error ?? '下载失败',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium),
            ],
          ],
        ),
      ),
      actions: [
        if (_downloading)
          TextButton(
            onPressed: () => _cancelToken?.cancel(),
            child: const Text('取消'),
          )
        else if (_apkPath != null) ...[
          TextButton(
            onPressed: _start,
            child: const Text('重新下载'),
          ),
          FilledButton.icon(
            onPressed: _install,
            icon: const Icon(Icons.system_update_alt),
            label: const Text('安装'),
          ),
        ] else ...[
          TextButton(
            onPressed: () async {
              final navigator = Navigator.of(context);
              final ok = await launchUrl(
                Uri.parse('https://github.com/3310zx/talkroom/releases/latest'),
                mode: LaunchMode.externalApplication,
              );
              if (!mounted) return;
              if (ok) {
                navigator.pop();
              } else {
                _toast('未能打开浏览器，请手动访问 GitHub Releases 下载');
              }
            },
            child: const Text('前往 Releases'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: _start,
            child: const Text('重试'),
          ),
        ],
      ],
    );
  }
}

/// 主题色 bottom sheet 的实时预览卡片（模拟主色 / 容器色 / 导航指示器）。
class _SeedPreviewCard extends StatelessWidget {
  const _SeedPreviewCard({required this.scheme, required this.mode});

  final ColorScheme scheme;
  final AppSeedMode mode;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          _swatch(scheme.primary, scheme.onPrimary, '主色'),
          const SizedBox(width: 8),
          _swatch(scheme.primaryContainer, scheme.onPrimaryContainer, '容器色'),
          const SizedBox(width: 8),
          // 导航栏指示器效果模拟
          Container(
            width: 64,
            height: 48,
            decoration: BoxDecoration(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(10),
            ),
            alignment: Alignment.center,
            child: Container(
              width: 36,
              height: 24,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
          const Spacer(),
          if (mode == AppSeedMode.monet)
            const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.wallpaper_outlined, size: 16),
                SizedBox(width: 4),
                Text('壁纸动态色', style: TextStyle(fontSize: 11)),
              ],
            )
          else
            Text(
              '#${(scheme.primary.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}',
              style: TextStyle(fontSize: 11, color: scheme.outline),
            ),
        ],
      ),
    );
  }

  Widget _swatch(Color bg, Color fg, String label) {
    return Container(
      width: 56,
      height: 48,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        style: TextStyle(fontSize: 11, color: fg),
      ),
    );
  }
}
