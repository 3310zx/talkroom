import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../application/providers/active_task_scheduler_provider.dart';
import '../application/providers/active_tasks_provider.dart';
import '../application/providers/api_configs_provider.dart';
import '../application/providers/cloud_sync_provider.dart';
import '../application/providers/conversations_provider.dart';
import '../application/providers/local_server_provider.dart';
import '../application/providers/messages_provider.dart';
import '../application/providers/settings_provider.dart';
import '../application/providers/sync_provider.dart';
import '../application/providers/ui_state_provider.dart';
import '../core/constants.dart';
import '../core/macos_system_service.dart';
import '../core/platform.dart';
import '../core/utils.dart';
import '../services/update_service.dart';
import 'about/about_page.dart';
import 'chat/chat_detail_panel.dart';
import 'chat/chat_page.dart';
import 'desktop/desktop_chat_actions.dart';
import 'desktop/desktop_shell.dart';
import 'desktop/macos_update_dialog.dart';
import 'menu_commands.dart';
import 'session_list/session_list_page.dart';
import 'settings/settings_page.dart';
import 'sync/local_server_page.dart';

/// 首页：M3 自适应导航骨架。
///
/// - 宽屏（>= 840dp，平板/电脑）：左侧 NavigationRail + 双栏布局
///   （会话列表 | 聊天）；聊天区足够宽（>= 1200dp）时再分栏出右侧详情面板；
///   设置页以左侧抽屉（Drawer）呈现。
/// - 窄屏（手机）：底部 NavigationBar 单栏 + IndexedStack 多 Tab（聊天/设置）。
class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage>
    with WidgetsBindingObserver {
  /// 宽屏 Scaffold key：用于打开设置抽屉。
  final GlobalKey<ScaffoldState> _wideScaffoldKey = GlobalKey<ScaffoldState>();

  /// H2：聊天区保活 key。宽屏（840/1100dp 断点切换、双栏/三栏互切）与窄屏
  /// 底部 Tab 之间共享同一 GlobalKey，Flutter 会复用 ChatPage 的 Element/State，
  /// 从而保留草稿、附件、滚动位置与生成中上下文。
  final GlobalKey _chatKeepAliveKey = GlobalKey();

  /// M7：宽屏 NavigationRail 选中态跟随设置抽屉开合。
  bool _railSettingsSelected = false;

  /// P1-A：macOS 桌面外壳实例引用，用于把菜单栏命令路由进 shell
  /// （设置 → 内容区切设置视图；新建会话 → 切回聊天视图）。
  final GlobalKey<DesktopShellState> _desktopShellKey =
      GlobalKey<DesktopShellState>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (AppPlatform.isMacOS) {
      MenuCommandBus.register(MenuAction.about, _showAboutDialog);
      MenuCommandBus.register(MenuAction.settings, _openSettingsFromMenu);
      MenuCommandBus.register(MenuAction.checkUpdate, _checkUpdateFromMenu);
      MenuCommandBus.register(
          MenuAction.newConversation, _newConversationFromMenu);
      MenuCommandBus.register(MenuAction.openSyncServer, _openSyncServerFromMenu);
      // P3：桌面端会话 / 视图命令，统一经桌面外壳转发到聊天页。
      MenuCommandBus.register(
        MenuAction.conversationParams,
        () => _desktopChatAction(DesktopChatAction.conversationParams),
      );
      MenuCommandBus.register(
        MenuAction.exportConversation,
        () => _desktopChatAction(DesktopChatAction.exportConversation),
      );
      MenuCommandBus.register(
        MenuAction.compressContext,
        () => _desktopChatAction(DesktopChatAction.compressContext),
      );
      MenuCommandBus.register(
        MenuAction.viewContextSummary,
        () => _desktopChatAction(DesktopChatAction.viewContextSummary),
      );
      MenuCommandBus.register(
        MenuAction.clearContextSummary,
        () => _desktopChatAction(DesktopChatAction.clearContextSummary),
      );
      MenuCommandBus.register(MenuAction.toggleSidebar, _toggleSidebarFromMenu);
      MenuCommandBus.register(
        MenuAction.toggleDetailPanel,
        _toggleDetailPanelFromMenu,
      );
      MenuCommandBus.register(MenuAction.searchChats, _openSearchFromMenu);
      MenuCommandBus.register(
        MenuAction.previousConversation,
        () => _desktopShellKey.currentState?.selectRelativeConversation(-1),
      );
      MenuCommandBus.register(
        MenuAction.nextConversation,
        () => _desktopShellKey.currentState?.selectRelativeConversation(1),
      );
      MacosSystemService.registerActionHandler(_handleMacosSystemAction);
    }
    Future<void>(() async {
      try {
        await ref.read(apiConfigsProvider.notifier).load();
        await ref.read(conversationsProvider.notifier).load();
        await ref.read(settingsProvider.notifier).load();
        // 主动消息：加载任务并启动调度器（含启动补跑检查）
        await ref.read(activeTasksProvider.notifier).load();
        ref.read(activeTaskSchedulerProvider).start();
        // P1 局域网同步：按设置自动拉起本地服务器（电脑端）与同步引擎（客户端）
        await _maybeAutoStartServer();
        await _maybeStartSyncEngine();
        // 启动行为：按设置定位会话（回到退出时对话 / 保持新建状态）
        await _applyStartupBehavior();
      } catch (e, st) {
        // M1：启动链任一步失败不再中断后续流程，仅记录日志避免静默。
        debugPrint('HomePage startup chain failed: $e\n$st');
      }
    });
  }

  /// 启动行为：'last' 时自动选中最近使用的会话并加载消息；否则保持新建状态。
  Future<void> _applyStartupBehavior() async {
    final settings = ref.read(settingsProvider);
    if (settings[AppConstants.settingStartupBehavior] !=
        AppConstants.startupBehaviorLast) {
      // R18：非“回到上次会话”模式时，冷启动/进入主界面直接进入新会话
      // 状态（聊天页在无选中会话时输入即自动创建新会话）。
      ref.read(selectedConversationProvider.notifier).state = null;
      return;
    }
    final conversations = ref.read(conversationsProvider);
    if (conversations.isEmpty) return;
    // 仓储已按最近更新时间倒序，列表首项即最近使用的会话。
    final last = conversations.first;
    ref.read(selectedConversationProvider.notifier).state = last;
    await ref.read(messagesProvider.notifier).loadForConversation(last.id!);
  }

  /// 电脑端：开启「自动启动」时，从上次使用端口（默认 8787）探测顺延并拉起服务器。
  Future<void> _maybeAutoStartServer() async {
    final settings = ref.read(settingsProvider);
    if (settings[AppConstants.settingServerAutoStart] != '1') return;
    final service = ref.read(localServerServiceProvider);
    // 防重入：已在运行（如本地服务器页手动启动后返回）时不再重复拉起。
    if (service.isRunning) return;
    try {
      final lastPort =
          int.tryParse(settings[AppConstants.settingServerLastPort] ?? '') ??
              AppConstants.defaultServerPort;
      final port = await service.probePort(startPort: lastPort);
      await service.start(port: port);
      final ips = await service.getLanIpv4Addresses();
      final info = await service.pairInfo();
      final code = info['pair_code_set'] == true
          ? await service.getPairCode()
          : await service.ensurePairCode();
      await ref
          .read(settingsProvider.notifier)
          .set(AppConstants.settingServerLastPort, '$port');
      ref.read(localServerStatusProvider.notifier).state = LocalServerState(
        port: port,
        lanIps: ips,
        startedAt: DateTime.now(),
        pairCode: code,
        serverDeviceId: info['server_device_id'] as String?,
        pairedDevices: info['paired_devices'] as int? ?? 0,
        pairLocked: info['pair_locked'] == true,
        pairRemainingLockMs: info['pair_remaining_lock_ms'] as int? ?? 0,
      );
    } catch (_) {
      // 自动拉起失败不影响主流程，用户可在设置页手动启动
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final settings = ref.read(settingsProvider);
      if (settings[AppConstants.settingSyncEnabled] == '1') {
        unawaited(ref.read(syncEngineProvider).syncOnce());
      }
      if (settings[AppConstants.settingCloudSyncEnabled] == '1') {
        unawaited(ref.read(cloudSyncServiceProvider).syncOnce());
      }
    }
  }

  /// 客户端：已启用同步时恢复会话（WebSocket 实时 + 增量拉取）。
  Future<void> _maybeStartSyncEngine() async {
    final settings = ref.read(settingsProvider);
    if (settings[AppConstants.settingCloudSyncEnabled] == '1') {
      final cloud = ref.read(cloudSyncServiceProvider);
      ref.read(cloudSyncStatusProvider.notifier).setConfig(
            enabled: true,
            url: settings[AppConstants.settingCloudSyncUrl] ?? '',
          );
      cloud.startAutoLoop();
      unawaited(cloud.syncOnce());
    }
    if (settings[AppConstants.settingSyncEnabled] != '1') return;
    final engine = ref.read(syncEngineProvider);
    await engine.startIfEnabled();
    ref.read(syncStatusProvider.notifier).setEnabled(true);
    ref.read(syncStatusProvider.notifier).setEndpoint(
          engine.activeHost,
          engine.activePort,
          usingFallback: engine.usingFallback,
        );
    ref.read(syncStatusProvider.notifier).setConnected(engine.isConnected);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (AppPlatform.isMacOS) {
      MenuCommandBus.unregister(MenuAction.about);
      MenuCommandBus.unregister(MenuAction.settings);
      MenuCommandBus.unregister(MenuAction.checkUpdate);
      MenuCommandBus.unregister(MenuAction.newConversation);
      MenuCommandBus.unregister(MenuAction.openSyncServer);
      MenuCommandBus.unregister(MenuAction.conversationParams);
      MenuCommandBus.unregister(MenuAction.exportConversation);
      MenuCommandBus.unregister(MenuAction.compressContext);
      MenuCommandBus.unregister(MenuAction.viewContextSummary);
      MenuCommandBus.unregister(MenuAction.clearContextSummary);
      MenuCommandBus.unregister(MenuAction.toggleSidebar);
      MenuCommandBus.unregister(MenuAction.toggleDetailPanel);
      MenuCommandBus.unregister(MenuAction.searchChats);
      MenuCommandBus.unregister(MenuAction.previousConversation);
      MenuCommandBus.unregister(MenuAction.nextConversation);
      MacosSystemService.unregisterActionHandler(_handleMacosSystemAction);
    }
    super.dispose();
  }

  // ── macOS 菜单栏命令响应 ────────────────────────────────────────

  /// R21：macOS 菜单「关于」跳转关于页（版本号、更新日志、开源信息、
  /// GitHub Releases 跳转），替代旧版简单弹窗。
  void _showAboutDialog() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AboutPage()),
    );
  }

  void _openSettingsFromMenu() {
    // P1-A：macOS 走桌面外壳的设置视图（侧栏保持可见），不再走宽屏 rail 分支。
    if (AppPlatform.isMacOS) {
      _desktopShellKey.currentState?.openSettings();
      return;
    }
    final width = MediaQuery.of(context).size.width;
    if (width >= 840) {
      setState(() => _railSettingsSelected = true);
      // macOS 使用全宽「左侧导航 + 右侧详情」设置视图（见 _buildWide），
      // 不再弹出抽屉；iPad 继续走左侧 Drawer。
      if (!AppPlatform.isMacOS) {
        _wideScaffoldKey.currentState?.openDrawer();
      }
    } else {
      ref.read(mobileTabProvider.notifier).state = 1;
    }
  }

  void _newConversationFromMenu() {
    ref.read(selectedConversationProvider.notifier).state = null;
    // P1-A：macOS 桌面外壳下先切回聊天视图，再提示已新建会话。
    if (AppPlatform.isMacOS) {
      _desktopShellKey.currentState?.openChat();
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('已新建会话')));
  }

  /// P3：会话动作通过桌面外壳转发（先回到聊天视图再触发动作）。
  void _desktopChatAction(DesktopChatAction action) {
    _desktopShellKey.currentState?.runChatAction(action);
  }

  /// P3：显示 / 隐藏侧栏（⌘⌃S），状态由外壳落盘持久化。
  void _toggleSidebarFromMenu() {
    _desktopShellKey.currentState?.toggleSidebar();
  }

  /// P3：显示 / 隐藏详情面板（⌘I）。
  void _toggleDetailPanelFromMenu() {
    _desktopShellKey.currentState?.toggleDetailPanel();
  }

  /// P3：打开跨会话搜索（⌘F）。
  void _openSearchFromMenu() {
    _desktopShellKey.currentState?.openSearch();
  }

  void _handleMacosSystemAction(String action, Map<String, Object?> args) {
    if (!mounted) return;
    switch (action) {
      case 'newConversation':
        _newConversationFromMenu();
      case 'searchChats':
        _openSearchFromMenu();
      case 'settings':
        _openSettingsFromMenu();
      case 'focusInput':
        _desktopChatAction(DesktopChatAction.focusInput);
      case 'openConversation':
        final id = args['id'];
        if (id is int) {
          final convs = ref.read(conversationsProvider);
          final target = convs.where((c) => c.id == id).firstOrNull;
          if (target != null) {
            _desktopShellKey.currentState?.openChat();
            ref.read(selectedConversationProvider.notifier).state = target;
            ref.read(messagesProvider.notifier).loadForConversation(id);
          }
        }
    }
  }

  void _syncMacosSystemPrefs(Map<String, String> settings) {
    MacosSystemService.configure(
      menuBarIcon: settings[AppConstants.settingMacosMenuBarIcon] != '0',
      globalHotkey: settings[AppConstants.settingMacosGlobalHotkey] != '0',
      closeToBackground:
          settings[AppConstants.settingMacosCloseToBackground] != '0',
    );
  }

  void _syncDockConversations() {
    final convs = ref.read(conversationsProvider);
    final items = <({int id, String title})>[
      for (final c in convs)
        if (!c.archived && c.id != null)
          (id: c.id!, title: conversationDisplayTitle(c.title)),
    ];
    MacosSystemService.updateRecentConversations(items);
  }

  void _openSyncServerFromMenu() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const LocalServerPage()),
    );
  }

  /// 菜单「检查更新」：macOS 统一复用应用内 pkg 下载安装链路；其它平台兜底跳转 Releases 页。
  Future<void> _checkUpdateFromMenu() async {
    if (AppPlatform.isMacOS) {
      await runMacosUpdateCheck(context);
      return;
    }
    try {
      final update = await UpdateService().fetchLatestRelease();
      final current = await UpdateService.currentVersion();
      if (UpdateService.compareVersions(update.version, current) > 0) {
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text('发现新版本 ${update.version}'),
            content: SingleChildScrollView(
              child: Text(
                update.body.isEmpty ? '暂无更新说明' : update.body,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('稍后'),
              ),
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  launchUrl(
                    Uri.parse(
                      'https://github.com/3310zx/talkroom/releases/latest',
                    ),
                    mode: LaunchMode.externalApplication,
                  );
                },
                icon: const Icon(Icons.download),
                label: const Text('前往 Releases 页'),
              ),
            ],
          ),
        );
      } else {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('当前已是最新版本 $current')));
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('检查更新失败：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    // Talkroom macOS 重构 P1-A：电脑端与平板端 UI 完全分离。
    // macOS 直接进入原生 sidebar 两栏外壳（DesktopShell 承担 Scaffold 与
    // 标题栏）；下方 840dp 分支仅服务平板/手机，逻辑保持逐字不变。
    if (AppPlatform.isMacOS) {
      ref.listen(settingsProvider, (_, next) {
        _syncMacosSystemPrefs(next);
      });
      ref.listen(conversationsProvider, (_, __) {
        _syncDockConversations();
      });
      return DesktopShell(key: _desktopShellKey);
    }
    final mobileTab = ref.watch(mobileTabProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth;
        final maxHeight = constraints.maxHeight;
        final isShortLandscape = maxHeight < 500;
        // 仅在「宽度足够且非手机矮横屏」时进入双栏/三栏平板布局；
        // 手机横屏（如 915x412）走紧凑 NavigationRail + 单栏，释放垂直高度。
        final wide = maxWidth >= 840 && !isShortLandscape;
        if (wide) {
          return _buildWide(context, constraints);
        }
        // 中等屏幕（600..839，折叠屏展开 / 小平板竖屏）及手机横屏：
        // 左侧紧凑 NavigationRail + 单栏 IndexedStack，兼顾纵向视野与双手操作。
        final useRail = maxWidth >= 600 || isShortLandscape;
        if (useRail) {
          return PopScope(
            canPop: mobileTab == 0,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop && mobileTab != 0) {
                ref.read(mobileTabProvider.notifier).state = 0;
              }
            },
            child: Scaffold(
              body: Row(
                children: [
                  _buildRailWithStatusBar(
                    context,
                    NavigationRail(
                      selectedIndex: mobileTab,
                      onDestinationSelected: (index) =>
                          ref.read(mobileTabProvider.notifier).state = index,
                      labelType: isShortLandscape
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      destinations: const [
                        NavigationRailDestination(
                          icon: Icon(Icons.chat_bubble_outline),
                          selectedIcon: Icon(Icons.chat_bubble),
                          label: Text('聊天'),
                        ),
                        NavigationRailDestination(
                          icon: Icon(Icons.settings_outlined),
                          selectedIcon: Icon(Icons.settings),
                          label: Text('设置'),
                        ),
                      ],
                    ),
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: IndexedStack(
                      index: mobileTab,
                      children: [
                        ChatPage(key: _chatKeepAliveKey),
                        const SettingsPage(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        // 窄屏竖屏（手机）：底部 NavigationBar 单栏 + IndexedStack 多 Tab。
        // 设置 Tab 按系统返回键优先切回聊天 Tab，避免误退出应用。
        return PopScope(
          canPop: mobileTab == 0,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && mobileTab != 0) {
              ref.read(mobileTabProvider.notifier).state = 0;
            }
          },
          child: Scaffold(
            body: IndexedStack(
              index: mobileTab,
              children: [
                ChatPage(key: _chatKeepAliveKey, bottomNavPresent: true),
                const SettingsPage(bottomNavPresent: true),
              ],
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: mobileTab,
              onDestinationSelected: (index) =>
                  ref.read(mobileTabProvider.notifier).state = index,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.chat_bubble_outline),
                  selectedIcon: Icon(Icons.chat_bubble),
                  label: '聊天',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: '设置',
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 宽屏（>= 840dp）：NavigationRail + 双栏布局（会话列表 | 聊天）。
  /// 聊天区足够宽（>= 1200dp，v1.2.0 M1）时再分栏出右侧详情面板；
  /// 设置页抽屉化（左侧 Drawer）。
  Widget _buildWide(BuildContext context, BoxConstraints constraints) {
    final maxWidth = constraints.maxWidth;
    // v1.2.0 H3：会话列表列宽对齐 M3 大屏建议（280-360dp）。
    final leftWidth = (maxWidth * 0.20).clamp(280.0, 360.0).toDouble();
    // v1.2.0 M1：详情面板宽度下限提升至 300，避免三栏下聊天区过窄。
    final rightWidth = (maxWidth * 0.22).clamp(300.0, 360.0).toDouble();
    // Talkroom macOS 重构：详情面板由聊天页「详情」按钮显隐（默认隐藏），
    // 两栏（会话列表+聊天区）为默认形态；macOS 断点放宽到 1000dp（窗口
    // 缩放时优先保证聊天区），平板端维持 1200dp 自动三栏，互不影响。
    final detailVisible = ref.watch(detailPanelVisibleProvider);
    final detailBreakpoint = AppPlatform.isMacOS ? 1000.0 : 1200.0;
    final showDetail = detailVisible && maxWidth >= detailBreakpoint;
    // 仅在 >= 1440dp 时展开 NavigationRail，避免 1200dp 平板横屏三栏下
    // 扩展 rail（256dp）+ 列表（280dp）+ 详情（300dp）过度挤压核心聊天区。
    final extendRail = maxWidth >= 1440;
    return Scaffold(
      key: _wideScaffoldKey,
      // 设置面板从左侧滑入（覆盖 NavigationRail 之上）；v1.2.0 L1 固定 360dp 对齐 M3。
      drawer: Drawer(
        width: 360,
        child: const SettingsPage(),
      ),
      // M7：抽屉开合同步 NavigationRail 选中态，关闭时自动回到「聊天」。
      onDrawerChanged: (isOpen) {
        if (_railSettingsSelected != isOpen) {
          setState(() => _railSettingsSelected = isOpen);
        }
      },
      body: Row(
        children: [
          _buildRailWithStatusBar(
            context,
            NavigationRail(
              selectedIndex: _railSettingsSelected ? 1 : 0,
              onDestinationSelected: (index) {
                if (index == 1) {
                  // 设置：macOS 直接切换全宽设置视图；iPad 从左侧滑出抽屉。
                  setState(() => _railSettingsSelected = true);
                  if (!AppPlatform.isMacOS) {
                    _wideScaffoldKey.currentState?.openDrawer();
                  }
                } else {
                  setState(() => _railSettingsSelected = false);
                  if (!AppPlatform.isMacOS) {
                    _wideScaffoldKey.currentState?.closeDrawer();
                  }
                  ref.read(mobileTabProvider.notifier).state = index;
                }
              },
              extended: extendRail,
              labelType: extendRail
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              destinations: const [
                NavigationRailDestination(
                  icon: Icon(Icons.chat_bubble_outline),
                  selectedIcon: Icon(Icons.chat_bubble),
                  label: Text('聊天'),
                ),
                NavigationRailDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: Text('设置'),
                ),
              ],
            ),
          ),
          const VerticalDivider(width: 1),
          // macOS：选中「设置」时右侧整区切换为桌面端设置视图
          //（左侧分类导航 + 右侧详情面板），与会话区互斥；
          // iPad 仍走 Drawer 弹出设置页（上方 drawer 参数），此处不受影响。
          if (AppPlatform.isMacOS && _railSettingsSelected)
            const Expanded(child: SettingsPage())
          else ...[
            SizedBox(width: leftWidth, child: const SessionListPage()),
            const VerticalDivider(width: 1),
            Expanded(
              // H2：聊天区在 840/1200dp 断点互切时共享同一 GlobalKey 保活 State。
              // Talkroom macOS：详情面板显隐由 detailVisible（按钮开关）控制。
              child: showDetail
                  ? Row(
                      children: [
                        Expanded(child: ChatPage(key: _chatKeepAliveKey)),
                        const VerticalDivider(width: 1),
                        SizedBox(
                            width: rightWidth, child: const ChatDetailPanel()),
                      ],
                    )
                  : ChatPage(key: _chatKeepAliveKey),
            ),
          ],
        ],
      ),
    );
  }

  /// 左侧 NavigationRail 容器：顶部用与 AppBar 相同的底色填满状态栏高度，
  /// 避免 Edge-to-Edge 平板横屏下左侧状态栏时钟落在黑色/深色块上看不清。
  Widget _buildRailWithStatusBar(BuildContext context, NavigationRail rail) {
    final theme = Theme.of(context);
    final appBarBg =
        theme.appBarTheme.backgroundColor ?? theme.colorScheme.primary;
    final railBg = theme.navigationRailTheme.backgroundColor ??
        theme.colorScheme.surfaceContainer;
    final topInset = MediaQuery.paddingOf(context).top;
    return ColoredBox(
      color: railBg,
      child: Stack(
        children: [
          Padding(
            padding: EdgeInsets.only(top: topInset),
            child: SafeArea(
              top: false,
              right: false,
              child: rail,
            ),
          ),
          if (topInset > 0)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: topInset,
              child: ColoredBox(color: appBarBg),
            ),
        ],
      ),
    );
  }
}
