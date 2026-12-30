import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'application/providers/settings_provider.dart';
import 'application/providers/ui_state_provider.dart';
import 'core/accessibility.dart';
import 'core/constants.dart';
import 'core/glass.dart';
import 'core/macos_desktop_input.dart';
import 'core/macos_window.dart';
import 'core/platform.dart';
import 'core/theme.dart';
import 'presentation/home_page.dart';
import 'presentation/menu_commands.dart';

/// 应用根组件：主题（跟随系统/强制浅色/强制深色，取色源 preset/custom/monet）
/// + 首页。莫奈模式通过 [DynamicColorBuilder] 读取系统动态配色；
/// 非 Android 12+ 平台返回 null，自动降级为自定义色/预设色。
///
/// macOS 专属：外层包裹 [PlatformMenuBar] 定制应用菜单栏（应用/文件/编辑/
/// 视图），菜单动作经 [MenuCommandBus] 交给 HomePage 处理；编辑菜单通过
/// Flutter 文本命令通道修复默认 xib 菜单对 Flutter 文本框无效的问题。
class LlmChatApp extends ConsumerStatefulWidget {
  const LlmChatApp({super.key});

  @override
  ConsumerState<LlmChatApp> createState() => _LlmChatAppState();
}

class _LlmChatAppState extends ConsumerState<LlmChatApp> {
  final GlobalKey<NavigatorState> _navigatorKey = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    if (AppPlatform.isAndroid) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    AppAccessibility.changeNotifier.addListener(_onAccessibilityChanged);
    // 读取系统辅助功能偏好（增加对比度/降低透明度）+ 窗口底层原生材质类型
    // （macOS 26+ Liquid Glass / 12–15 NSVisualEffectView）；macOS 专属，
    // 异步读取不阻塞启动，两者都只影响「玻璃区域」的呈现方式。
    Future.wait([
      AppAccessibility.load(),
      AppGlass.load(),
      MacosWindowService.initialize(),
    ]).then((_) {
      if (!mounted) return;
      // 材质可用性受「降低透明度」约束，统一落到 provider 供侧栏/工具栏消费。
      ref.read(desktopGlassKindProvider.notifier).state =
          AppGlass.effectiveKind;
      ref.read(macosWindowStateProvider.notifier).state =
          MacosWindowService.stateNotifier.value;
      setState(() {});
    });
  }

  void _onAccessibilityChanged() {
    if (!mounted) return;
    ref.read(desktopGlassKindProvider.notifier).state = AppGlass.effectiveKind;
    setState(() {});
  }

  @override
  void dispose() {
    AppAccessibility.changeNotifier.removeListener(_onAccessibilityChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final themeMode = AppThemeMode.fromValue(
      settings[AppConstants.settingThemeMode],
    );
    final seedMode = AppSeedMode.fromValue(
      settings[AppConstants.settingThemeSeedMode],
    );
    final customSeed = AppTheme.parseHexColor(
      settings[AppConstants.settingThemeCustomSeed],
    );
    final seed = (seedMode == AppSeedMode.custom && customSeed != null)
        ? customSeed
        : (seedMode == AppSeedMode.monet &&
                AppPlatform.isMacOS &&
                AppAccessibility.accentColor != null)
            ? AppAccessibility.accentColor!
            : AppTheme.brandGreen;

    final app = DynamicColorBuilder(
      builder: (dynamicLight, dynamicDark) {
        final useDynamic = seedMode == AppSeedMode.monet &&
            dynamicLight != null &&
            dynamicDark != null;
        return MaterialApp(
          navigatorKey: _navigatorKey,
          title: AppConstants.appName,
          debugShowCheckedModeBanner: false,
          theme: useDynamic
              ? AppTheme.monet(
                  dynamicLight,
                  highContrast: AppAccessibility.increaseContrast,
                )
              : AppTheme.build(
                  seed: seed,
                  highContrast: AppAccessibility.increaseContrast,
                ),
          darkTheme: useDynamic
              ? AppTheme.monet(
                  dynamicDark,
                  brightness: Brightness.dark,
                  highContrast: AppAccessibility.increaseContrast,
                )
              : AppTheme.build(
                  seed: seed,
                  brightness: Brightness.dark,
                  highContrast: AppAccessibility.increaseContrast,
                ),
          themeMode: themeMode.themeMode,
          builder: AppPlatform.isAndroid
              ? (context, child) {
                  final theme = Theme.of(context);
                  final isDark = theme.brightness == Brightness.dark;
                  final barBg = theme.appBarTheme.backgroundColor ??
                      theme.colorScheme.primary;
                  final barIsDark =
                      ThemeData.estimateBrightnessForColor(barBg) ==
                          Brightness.dark;
                  return AnnotatedRegion<SystemUiOverlayStyle>(
                    value: SystemUiOverlayStyle(
                      statusBarColor: Colors.transparent,
                      statusBarIconBrightness:
                          barIsDark ? Brightness.light : Brightness.dark,
                      statusBarBrightness:
                          barIsDark ? Brightness.dark : Brightness.light,
                      systemNavigationBarColor: Colors.transparent,
                      systemNavigationBarIconBrightness:
                          isDark ? Brightness.light : Brightness.dark,
                      systemNavigationBarContrastEnforced: false,
                    ),
                    child: child ?? const SizedBox.shrink(),
                  );
                }
              : null,
          home: const HomePage(),
        );
      },
    );

    if (!AppPlatform.isMacOS) {
      return app;
    }
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.arrowLeft, meta: true):
            _MacosPopRouteIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _MacosPopRouteIntent: CallbackAction<_MacosPopRouteIntent>(
            onInvoke: (_) {
              _navigatorKey.currentState?.maybePop();
              return null;
            },
          ),
        },
        child: PlatformMenuBar(
          menus: _buildMenus(),
          child: app,
        ),
      ),
    );
  }

  List<PlatformMenu> _buildMenus() {
    return [
      PlatformMenu(
        label: AppConstants.appName,
        menus: [
          PlatformMenuItem(
            label: '关于 ${AppConstants.appName}',
            onSelected: () => MenuCommandBus.fire(MenuAction.about),
          ),
          PlatformMenuItem(
            label: '设置…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.comma,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.settings),
          ),
          PlatformMenuItem(
            label: '检查更新…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyU,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.checkUpdate),
          ),
          if (PlatformProvidedMenuItem.hasMenu(
            PlatformProvidedMenuItemType.quit,
          ))
            const PlatformProvidedMenuItem(
              type: PlatformProvidedMenuItemType.quit,
            )
          else
            PlatformMenuItem(
              label: '退出 ${AppConstants.appName}',
              shortcut: const SingleActivator(
                LogicalKeyboardKey.keyQ,
                meta: true,
              ),
              onSelected: () => SystemNavigator.pop(),
            ),
        ],
      ),
      PlatformMenu(
        label: '文件',
        menus: [
          PlatformMenuItem(
            label: '新建会话',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyN,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.newConversation),
          ),
          PlatformMenuItem(
            label: '同步服务器…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyS,
              meta: true,
              shift: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.openSyncServer),
          ),
        ],
      ),
      // P3：会话动作菜单（与窗口标题栏工具栏同源，经 DesktopChatActionBus）。
      PlatformMenu(
        label: '会话',
        menus: [
          PlatformMenuItem(
            label: '会话参数…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyP,
              meta: true,
              alt: true,
            ),
            onSelected: () =>
                MenuCommandBus.fire(MenuAction.conversationParams),
          ),
          PlatformMenuItem(
            label: '导出会话…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyE,
              meta: true,
              shift: true,
            ),
            onSelected: () =>
                MenuCommandBus.fire(MenuAction.exportConversation),
          ),
          PlatformMenuItem(
            label: '压缩上下文',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyK,
              meta: true,
              shift: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.compressContext),
          ),
          PlatformMenuItem(
            label: '查看历史摘要',
            onSelected: () =>
                MenuCommandBus.fire(MenuAction.viewContextSummary),
          ),
          PlatformMenuItem(
            label: '清除历史摘要',
            onSelected: () =>
                MenuCommandBus.fire(MenuAction.clearContextSummary),
          ),
          PlatformMenuItem(
            label: '上一个会话',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.bracketLeft,
              meta: true,
            ),
            onSelected: () =>
                MenuCommandBus.fire(MenuAction.previousConversation),
          ),
          PlatformMenuItem(
            label: '下一个会话',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.bracketRight,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.nextConversation),
          ),
        ],
      ),
      // P3：视图菜单（侧栏 / 详情面板 / 搜索）。
      PlatformMenu(
        label: '视图',
        menus: [
          PlatformMenuItem(
            label: '显示 / 隐藏侧栏',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyS,
              meta: true,
              control: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.toggleSidebar),
          ),
          PlatformMenuItem(
            label: '显示 / 隐藏详情面板',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyI,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.toggleDetailPanel),
          ),
          PlatformMenuItem(
            label: '搜索会话…',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyF,
              meta: true,
            ),
            onSelected: () => MenuCommandBus.fire(MenuAction.searchChats),
          ),
        ],
      ),
      PlatformMenu(
        label: '编辑',
        menus: [
          PlatformMenuItem(
            label: '撤销',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyZ,
              meta: true,
            ),
            onSelected: () =>
                _dispatchFocusedIntent(const UndoTextIntent(SelectionChangedCause.keyboard)),
          ),
          PlatformMenuItem(
            label: '重做',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyZ,
              meta: true,
              shift: true,
            ),
            onSelected: () =>
                _dispatchFocusedIntent(const RedoTextIntent(SelectionChangedCause.keyboard)),
          ),
          PlatformMenuItem(
            label: '剪切',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyX,
              meta: true,
            ),
            onSelected: () => _dispatchFocusedIntent(
              CopySelectionTextIntent.cut(SelectionChangedCause.keyboard),
            ),
          ),
          PlatformMenuItem(
            label: '复制',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyC,
              meta: true,
            ),
            onSelected: () =>
                _dispatchFocusedIntent(CopySelectionTextIntent.copy),
          ),
          PlatformMenuItem(
            label: '粘贴',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyV,
              meta: true,
            ),
            onSelected: _handleMenuPaste,
          ),
          PlatformMenuItem(
            label: '全选',
            shortcut: const SingleActivator(
              LogicalKeyboardKey.keyA,
              meta: true,
            ),
            onSelected: () => _dispatchFocusedIntent(
              const SelectAllTextIntent(SelectionChangedCause.keyboard),
            ),
          ),
        ],
      ),
    ];
  }

  void _dispatchFocusedIntent(Intent intent) {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return;
    Actions.maybeInvoke(focusContext, intent);
  }

  Future<void> _handleMenuPaste() async {
    if (await DesktopPasteInterceptor.tryHandlePaste()) {
      return;
    }
    _dispatchFocusedIntent(
      const PasteTextIntent(SelectionChangedCause.keyboard),
    );
  }
}

class _MacosPopRouteIntent extends Intent {
  const _MacosPopRouteIntent();
}
