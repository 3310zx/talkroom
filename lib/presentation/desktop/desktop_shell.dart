import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/ui_state_provider.dart';
import '../../core/constants.dart';
import '../../core/utils.dart';
import '../about/about_page.dart';
import '../chat/chat_page.dart';
import '../search/global_search_page.dart';
import '../settings/macos_settings_page.dart';
import 'desktop_glass.dart';
import 'desktop_sidebar.dart';

/// 内容区当前视图（聊天 / 桌面设置）。
enum DesktopContentView { chat, settings }

/// macOS 桌面前端外壳（P1-A 结构分离 / P2 原生玻璃）。
///
/// 与平板/手机路径完全分离：由本外币承担 Scaffold 与标题栏，
/// 左侧为 [DesktopSidebar]（可折叠），右侧内容区嵌入既有聊天页
/// （`ChatPage(embedded: true)`，不再自带 AppBar / 会话抽屉）或桌面设置页
/// （[MacosSettingsPage]，与平板端 iOS 风格设置页不共用）。
///
/// 材质分层（P2）：窗口背景透明，原生层在最底层铺玻璃；
/// Scaffold 与侧栏 / 工具栏均不绘制底色（透出原生材质），
/// 仅右侧内容区保持不透明 [ColorScheme.surface]，保证阅读区不受壁纸干扰。
/// 玻璃不可用时侧栏与工具栏回退纯色，与 P1-A 视觉一致。
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  /// 标题栏根节点 key（widget 测试用于定位）。
  static const Key titleBarKey = Key('desktop-shell-title-bar');

  /// 内容区（标题栏之下的整块区域）key（widget 测试用于折叠后宽度断言）。
  static const Key contentKey = Key('desktop-shell-content');

  @override
  ConsumerState<DesktopShell> createState() => DesktopShellState();
}

class DesktopShellState extends ConsumerState<DesktopShell> {
  DesktopContentView _view = DesktopContentView.chat;

  /// 切到设置视图（macOS 菜单栏「设置」命令由此进入）。
  void openSettings() {
    if (_view == DesktopContentView.settings) return;
    setState(() => _view = DesktopContentView.settings);
  }

  /// 切回聊天视图（macOS 菜单栏「新建会话」命令由此进入）。
  void openChat() {
    if (_view == DesktopContentView.chat) return;
    setState(() => _view = DesktopContentView.chat);
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = ref.watch(desktopSidebarCollapsedProvider);
    final colorScheme = Theme.of(context).colorScheme;
    // P2：窗口背景由原生玻璃承担，Scaffold 不铺底色；内容区自行不透明。
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Row(
        children: [
          if (!collapsed) ...[
            DesktopSidebar(
              onOpenSettings: openSettings,
              onOpenAbout: _openAbout,
              settingsSelected: _view == DesktopContentView.settings,
            ),
            const VerticalDivider(width: 1),
          ],
          Expanded(
            child: Column(
              children: [
                _buildTitleBar(context, collapsed),
                const Divider(height: 1),
                Expanded(
                  child: ColoredBox(
                    // 内容区必须不透明：玻璃仅用于侧栏/工具栏，聊天阅读区
                    // 不能被壁纸穿透，否则文字可读性下降。
                    color: colorScheme.surface,
                    child: KeyedSubtree(
                      key: DesktopShell.contentKey,
                      // IndexedStack 保活：切到设置再返回时聊天草稿/滚动位置不丢。
                      child: IndexedStack(
                        index: _view.index,
                        children: const [
                          ChatPage(embedded: true),
                          MacosSettingsPage(),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTitleBar(BuildContext context, bool collapsed) {
    final colorScheme = Theme.of(context).colorScheme;
    final selected = ref.watch(selectedConversationProvider);
    final title = _view == DesktopContentView.settings
        ? '设置'
        : (selected == null
            ? AppConstants.appName
            : conversationDisplayTitle(selected.title));

    return SizedBox(
      key: DesktopShell.titleBarKey,
      height: 52,
      // P2：工具栏为原生玻璃材质区域；不可用时回退 surface 纯色。
      child: DesktopGlassSurface(
        fallbackColor: colorScheme.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              IconButton(
                tooltip: collapsed ? '显示侧栏' : '隐藏侧栏',
                icon: Icon(
                  collapsed ? Icons.view_sidebar_outlined : Icons.view_sidebar,
                ),
                iconSize: 20,
                onPressed: () {
                  ref.read(desktopSidebarCollapsedProvider.notifier).state =
                      !collapsed;
                },
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              IconButton(
                tooltip: '搜索聊天记录',
                icon: const Icon(Icons.search),
                iconSize: 20,
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openAbout() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AboutPage()),
    );
  }
}
