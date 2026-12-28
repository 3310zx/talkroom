import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/conversations_provider.dart';
import '../../application/providers/messages_provider.dart';
import '../../application/providers/ui_state_provider.dart';
import '../../core/constants.dart';
import '../../core/macos_window.dart';
import '../../core/md1_tokens.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../domain/models/conversation.dart';
import '../about/about_page.dart';
import '../chat/chat_detail_panel.dart';
import '../chat/chat_page.dart';
import '../search/global_search_page.dart';
import '../settings/macos_settings_page.dart';
import 'desktop_chat_actions.dart';
import 'desktop_glass.dart';
import 'desktop_sidebar.dart';
import 'desktop_split_handle.dart';

/// 内容区当前视图（聊天 / 桌面设置）。
enum DesktopContentView { chat, settings }

/// macOS 桌面前端外壳（P1-A 结构分离 / P2 原生玻璃 / P3 工具栏动作迁移）。
///
/// 与平板/手机路径完全分离：由该外壳承担 Scaffold 与标题栏，
/// 左侧为 [DesktopSidebar]（可折叠），右侧内容区嵌入既有聊天页
/// （`ChatPage(embedded: true)`，不再自带 AppBar / 会话抽屉）或桌面设置页
/// （[MacosSettingsPage]，与平板端 iOS 风格设置页不共用）。
///
/// 材质分层（P2）：窗口背景透明，原生层在最底层铺玻璃；
/// Scaffold 与侧栏 / 工具栏均不绘制底色（透出原生材质），
/// 仅右侧内容区保持不透明 [ColorScheme.surface]，保证阅读区不受壁纸干扰。
/// 玻璃不可用时侧栏与工具栏回退纯色，与 P1-A 视觉一致。
///
/// P3：会话参数、导出、压缩上下文、详情四个动作从内容区迁移到窗口标题栏
/// 工具栏（配合菜单栏 ⌘⌥P / ⌘⇧E / ⌘⇧K / ⌘I 快捷键），侧栏折叠状态落盘。
class DesktopShell extends ConsumerStatefulWidget {
  const DesktopShell({super.key});

  /// 标题栏根节点 key（widget 测试用于定位）。
  static const Key titleBarKey = Key('desktop-shell-title-bar');

  /// 内容区（标题栏之下的整块区域）key（widget 测试用于折叠后宽度断言）。
  static const Key contentKey = Key('desktop-shell-content');

  /// 右侧详情面板根节点 key（widget 测试用于验证 ⌘I 实际挂载）。
  static const Key detailPanelKey = Key('desktop-shell-detail-panel');

  /// 右侧详情面板默认宽度。
  static const double defaultDetailWidth = 300;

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

  /// 切换侧栏折叠（工具栏按钮 / ⌘⌃S / 菜单栏共用，状态落盘）。
  Future<void> toggleSidebar() async {
    await ref.read(desktopSidebarCollapsedProvider.notifier).toggle();
  }

  /// 切换聊天详情面板（工具栏按钮 / ⌘I / 菜单栏共用）。
  void toggleDetailPanel() {
    final notifier = ref.read(detailPanelVisibleProvider.notifier);
    notifier.state = !notifier.state;
  }

  /// 打开跨会话搜索（工具栏按钮 / ⌘F / 菜单栏共用）。
  void openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
    );
  }

  /// 按侧栏视觉顺序相对切换会话（delta = -1 上一个，+1 下一个）。
  void selectRelativeConversation(int delta) {
    final ordered = orderedSidebarConversations(ref.read(conversationsProvider));
    if (ordered.isEmpty) return;
    final current = ref.read(selectedConversationProvider);
    final idx = current == null
        ? -1
        : ordered.indexWhere((c) => c.id == current.id);
    final int nextIdx;
    if (idx == -1) {
      nextIdx = delta >= 0 ? 0 : ordered.length - 1;
    } else {
      nextIdx = (idx + delta) % ordered.length;
    }
    _activateConversation(ordered[nextIdx < 0 ? nextIdx + ordered.length : nextIdx]);
  }

  /// 按 0-based 序号直接跳转侧栏会话（对应 ⌘1..⌘9）。
  void selectConversationByIndex(int index) {
    final ordered = orderedSidebarConversations(ref.read(conversationsProvider));
    if (index < 0 || index >= ordered.length) return;
    _activateConversation(ordered[index]);
  }

  void _activateConversation(Conversation target) {
    openChat();
    ref.read(selectedConversationProvider.notifier).state = target;
    if (target.id != null) {
      ref.read(messagesProvider.notifier).loadForConversation(target.id!);
    }
  }

  /// 执行会话动作：先切回聊天视图，再交由聊天页处理。
  ///
  /// 设置视图下触发会话参数/导出等命令时，用户期望回到会话上下文，
  /// 因此这里统一先 openChat()；聊天页尚未挂载时动作被总线安全丢弃。
  void runChatAction(DesktopChatAction action) {
    openChat();
    // 等待一帧让 IndexedStack 切回聊天视图，聊天页 State 已保活无需重建。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      DesktopChatActionBus.fire(action);
    });
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = ref.watch(desktopSidebarCollapsedProvider);
    final detailVisible = ref.watch(detailPanelVisibleProvider);
    final detailWidth = ref.watch(desktopDetailWidthProvider);
    final colorScheme = Theme.of(context).colorScheme;
    // P2：窗口背景由原生玻璃承担，Scaffold 不铺底色；内容区自行不透明。
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true): () =>
            selectRelativeConversation(-1),
        const SingleActivator(LogicalKeyboardKey.bracketRight, meta: true):
            () => selectRelativeConversation(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () =>
            selectRelativeConversation(-1),
        const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () =>
            selectRelativeConversation(1),
        for (int i = 0; i < 9; i++)
          SingleActivator(
            LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i),
            meta: true,
          ): () => selectConversationByIndex(i),
      },
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: Row(
          children: [
            if (!collapsed) ...[
              DesktopSidebar(
                onOpenSettings: openSettings,
                onOpenAbout: _openAbout,
                settingsSelected: _view == DesktopContentView.settings,
              ),
              DesktopSplitHandle(
                onDragDelta: (dx) => ref
                    .read(desktopSidebarWidthProvider.notifier)
                    .updateByDelta(dx),
                onDragEnd: () =>
                    ref.read(desktopSidebarWidthProvider.notifier).persist(),
                onDoubleTap: () =>
                    ref.read(desktopSidebarWidthProvider.notifier).reset(),
              ),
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
                      color: md1Enabled
                          ? Md1Tokens.paperFor(Theme.of(context).brightness)
                          : colorScheme.surface,
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: KeyedSubtree(
                              key: DesktopShell.contentKey,
                              // IndexedStack 保活：切到设置再返回时聊天草稿/滚动
                              // 位置不丢；聊天视图下右侧可按需展开详情面板。
                              child: IndexedStack(
                                index: _view.index,
                                children: [
                                  Row(
                                    children: [
                                      const Expanded(
                                        child: ChatPage(embedded: true),
                                      ),
                                      if (detailVisible) ...[
                                        DesktopSplitHandle(
                                          onDragDelta: (dx) => ref
                                              .read(
                                                desktopDetailWidthProvider
                                                    .notifier,
                                              )
                                              .updateByDelta(-dx),
                                          onDragEnd: () => ref
                                              .read(
                                                desktopDetailWidthProvider
                                                    .notifier,
                                              )
                                              .persist(),
                                          onDoubleTap: () => ref
                                              .read(
                                                desktopDetailWidthProvider
                                                    .notifier,
                                              )
                                              .reset(),
                                        ),
                                        SizedBox(
                                          key: DesktopShell.detailPanelKey,
                                          width: detailWidth,
                                          child: ChatDetailPanel(
                                            embedded: true,
                                            onClose: toggleDetailPanel,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const MacosSettingsPage(),
                                ],
                              ),
                            ),
                          ),
                          // MD1：空态下的主操作浮起为右下角 56dp 圆形 FAB。
                          if (md1Enabled &&
                              _view == DesktopContentView.chat &&
                              ref.watch(selectedConversationProvider) == null)
                            Positioned(
                              right: (detailVisible ? detailWidth + 1 : 0) + 16,
                              bottom: 96,
                              child: _buildMd1EmptyStateFab(),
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
      ),
    );
  }

  /// MD1 顶栏：实色 AppBar + 4dp 阴影、标题左对齐、次要动作收进右上角溢出菜单。
  ///
  /// 玻璃材质结构保留：[DesktopGlassSurface] 仍包裹工具栏，MD1 下由外层
  /// [Material] 的实色 + elevation 覆盖（关掉 [md1Enabled] 即回退原生玻璃顶栏）。
  Widget _buildMd1TitleBar(BuildContext context, bool collapsed) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final winState = ref.watch(macosWindowStateProvider);
    final leftInset = collapsed ? winState.effectiveLeftInset : 0.0;
    final selected = ref.watch(selectedConversationProvider);
    final showingSettings = _view == DesktopContentView.settings;
    final title = showingSettings
        ? '设置'
        : (selected == null
            ? AppConstants.appName
            : conversationDisplayTitle(selected.title));
    final foreground = colorScheme.onPrimary;

    return SizedBox(
      key: DesktopShell.titleBarKey,
      height: 52,
      child: Material(
        // MD1 实色顶栏：主色铺满 + 4dp 下方阴影（不做透明/模糊）。
        color: colorScheme.primary,
        elevation: Md1Tokens.appBarElevation,
        child: DesktopGlassSurface(
          fallbackColor: colorScheme.primary,
          child: Padding(
            padding: EdgeInsets.only(left: 8 + leftInset, right: 8),
            child: Row(
              children: [
                IconButton(
                  tooltip: collapsed ? '显示侧栏（⌘⌃S）' : '隐藏侧栏（⌘⌃S）',
                  icon: Icon(
                    collapsed
                        ? Icons.view_sidebar_outlined
                        : Icons.view_sidebar,
                    size: 20,
                    color: foreground,
                  ),
                  iconSize: 20,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    toggleSidebar();
                  },
                ),
                const SizedBox(width: 4),
                // 标题左对齐（MD1 规范：不做 centerTitle）；仅在标题及右侧空白区挂载窗口拖拽与双击缩放，
                // 避免 onDoubleTap 手势识别器给两侧按钮引入 300ms 点击延迟。
                Expanded(
                  child: MacosWindowDragArea(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: Md1Tokens.primaryFontSize,
                          fontWeight: Md1Tokens.primaryFontWeight,
                          color: foreground,
                        ),
                      ),
                    ),
                  ),
                ),
                // 次要动作（会话参数/导出/压缩/摘要/详情）收进右上角溢出菜单。
                if (!showingSettings) _buildMd1OverflowMenu(selected),
                IconButton(
                  tooltip: DesktopShortcuts.searchChatsHint,
                  icon: Icon(Icons.search, size: 20, color: foreground),
                  iconSize: 20,
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    openSearch();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// MD1 右上角溢出菜单：把标题栏次要动作收纳为单入口。
  Widget _buildMd1OverflowMenu(Conversation? selected) {
    final theme = Theme.of(context);
    final foreground = theme.colorScheme.onPrimary;
    final enabled = selected != null;
    final hasSummary = (selected?.contextSummary ?? '').trim().isNotEmpty;
    final detailVisible = ref.watch(detailPanelVisibleProvider);

    return PopupMenuButton<_Md1OverflowAction>(
      tooltip: '更多操作',
      icon: Icon(Icons.more_vert, size: 20, color: foreground),
      iconSize: 20,
      onSelected: (action) {
        HapticFeedback.selectionClick();
        switch (action) {
          case _Md1OverflowAction.conversationParams:
            DesktopChatActionBus.fire(DesktopChatAction.conversationParams);
          case _Md1OverflowAction.exportConversation:
            DesktopChatActionBus.fire(DesktopChatAction.exportConversation);
          case _Md1OverflowAction.compressContext:
            DesktopChatActionBus.fire(DesktopChatAction.compressContext);
          case _Md1OverflowAction.viewContextSummary:
            DesktopChatActionBus.fire(DesktopChatAction.viewContextSummary);
          case _Md1OverflowAction.clearContextSummary:
            DesktopChatActionBus.fire(DesktopChatAction.clearContextSummary);
          case _Md1OverflowAction.toggleDetailPanel:
            toggleDetailPanel();
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<_Md1OverflowAction>>[
        PopupMenuItem<_Md1OverflowAction>(
          value: _Md1OverflowAction.conversationParams,
          enabled: enabled,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune, size: 18),
            title: const Text(DesktopShortcuts.conversationParamsHint),
          ),
        ),
        PopupMenuItem<_Md1OverflowAction>(
          value: _Md1OverflowAction.exportConversation,
          enabled: enabled,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.ios_share, size: 18),
            title: const Text(DesktopShortcuts.exportConversationHint),
          ),
        ),
        PopupMenuItem<_Md1OverflowAction>(
          value: _Md1OverflowAction.compressContext,
          enabled: enabled,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.compress, size: 18),
            title: const Text(DesktopShortcuts.compressContextHint),
          ),
        ),
        if (hasSummary)
          PopupMenuItem<_Md1OverflowAction>(
            value: _Md1OverflowAction.viewContextSummary,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.notes, size: 18),
              title: const Text('查看历史摘要'),
            ),
          ),
        if (hasSummary)
          PopupMenuItem<_Md1OverflowAction>(
            value: _Md1OverflowAction.clearContextSummary,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.restore, size: 18),
              title: const Text('清除历史摘要'),
            ),
          ),
        const PopupMenuDivider(),
        PopupMenuItem<_Md1OverflowAction>(
          value: _Md1OverflowAction.toggleDetailPanel,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              detailVisible ? Icons.info : Icons.info_outline,
              size: 18,
            ),
            title: Text(
              detailVisible ? '收起详情面板（⌘I）' : '展开详情面板（⌘I）',
            ),
          ),
        ),
      ],
    );
  }

  /// MD1 空态 FAB：56dp 正圆、Pink A200 底、白色图标（尺寸/颜色由主题令牌注入）。
  Widget _buildMd1EmptyStateFab() {
    return FloatingActionButton(
      key: const Key('md1-empty-state-fab'),
      tooltip: '新建会话',
      onPressed: () {
        HapticFeedback.selectionClick();
        // 空态语义：清空选中会话即回到「新对话」状态（与 ⌘N 一致）。
        ref.read(selectedConversationProvider.notifier).state = null;
        openChat();
      },
      child: const Icon(Icons.add),
    );
  }

  Widget _buildTitleBar(BuildContext context, bool collapsed) {
    // MD1：切换为实色顶栏 + 溢出菜单布局；关闭开关回退下方原生玻璃顶栏。
    if (md1Enabled) return _buildMd1TitleBar(context, collapsed);

    final colorScheme = Theme.of(context).colorScheme;
    final winState = ref.watch(macosWindowStateProvider);
    final leftInset = collapsed ? winState.effectiveLeftInset : 0.0;
    final selected = ref.watch(selectedConversationProvider);
    final showingSettings = _view == DesktopContentView.settings;
    final title = showingSettings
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
          padding: EdgeInsets.only(left: 8 + leftInset, right: 8),
          child: Row(
            children: [
              IconButton(
                tooltip: collapsed ? '显示侧栏（⌘⌃S）' : '隐藏侧栏（⌘⌃S）',
                icon: Icon(
                  collapsed ? Icons.view_sidebar_outlined : Icons.view_sidebar,
                ),
                iconSize: 20,
                onPressed: () {
                  HapticFeedback.selectionClick();
                  toggleSidebar();
                },
              ),
              const SizedBox(width: 4),
              Expanded(
                child: MacosWindowDragArea(
                  child: Align(
                    alignment: Alignment.centerLeft,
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
                ),
              ),
              // 设置视图下不展示会话相关动作（无会话上下文）。
              if (!showingSettings) ..._buildConversationActions(selected),
              _buildDetailAction(),
              IconButton(
                tooltip: DesktopShortcuts.searchChatsHint,
                icon: const Icon(Icons.search),
                iconSize: 20,
                onPressed: () {
                  HapticFeedback.selectionClick();
                  openSearch();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// P3：会话参数 / 导出 / 上下压缩（含查看、清除摘要）四个动作的工具栏入口。
  List<Widget> _buildConversationActions(Conversation? selected) {
    final enabled = selected != null;
    final hasSummary = (selected?.contextSummary ?? '').trim().isNotEmpty;
    return [
      IconButton(
        tooltip: DesktopShortcuts.conversationParamsHint,
        icon: const Icon(Icons.tune),
        iconSize: 20,
        // 未选中会话时禁用（保持可见，避免工具栏跳动）。
        onPressed: enabled
            ? () {
                HapticFeedback.selectionClick();
                DesktopChatActionBus.fire(
                  DesktopChatAction.conversationParams,
                );
              }
            : null,
      ),
      IconButton(
        tooltip: DesktopShortcuts.exportConversationHint,
        icon: const Icon(Icons.ios_share),
        iconSize: 20,
        onPressed: enabled
            ? () {
                HapticFeedback.selectionClick();
                DesktopChatActionBus.fire(
                  DesktopChatAction.exportConversation,
                );
              }
            : null,
      ),
      IconButton(
        tooltip: DesktopShortcuts.compressContextHint,
        icon: const Icon(Icons.compress),
        iconSize: 20,
        onPressed: enabled
            ? () {
                HapticFeedback.selectionClick();
                DesktopChatActionBus.fire(DesktopChatAction.compressContext);
              }
            : null,
      ),
      // 「查看 / 清除历史摘要」为低频动作，收进溢出菜单，避免工具栏过挤。
      PopupMenuButton<DesktopChatAction>(
        tooltip: '更多会话操作',
        iconSize: 20,
        enabled: enabled,
        onSelected: (action) {
          HapticFeedback.selectionClick();
          DesktopChatActionBus.fire(action);
        },
        itemBuilder: (context) => <PopupMenuEntry<DesktopChatAction>>[
          PopupMenuItem<DesktopChatAction>(
            value: DesktopChatAction.compressContext,
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.compress, size: 18),
              title: const Text('压缩上下文'),
            ),
          ),
          if (hasSummary)
            PopupMenuItem<DesktopChatAction>(
              value: DesktopChatAction.viewContextSummary,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.notes, size: 18),
                title: const Text('查看历史摘要'),
              ),
            ),
          if (hasSummary)
            PopupMenuItem<DesktopChatAction>(
              value: DesktopChatAction.clearContextSummary,
              child: ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.restore, size: 18),
                title: const Text('清除历史摘要'),
              ),
            ),
        ],
      ),
    ];
  }

  /// P3：详情面板开关（原内容区按钮迁移到标题栏，始终可用）。
  Widget _buildDetailAction() {
    final visible = ref.watch(detailPanelVisibleProvider);
    return IconButton(
      tooltip: visible ? '收起详情面板（⌘I）' : '展开详情面板（⌘I）',
      icon: Icon(visible ? Icons.info : Icons.info_outline),
      iconSize: 20,
      onPressed: () {
        HapticFeedback.selectionClick();
        toggleDetailPanel();
      },
    );
  }

  void _openAbout() {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const AboutPage()),
    );
  }
}

/// MD1 顶栏溢出菜单的动作集合（会话动作 + 详情面板开关）。
enum _Md1OverflowAction {
  conversationParams,
  exportConversation,
  compressContext,
  viewContextSummary,
  clearContextSummary,
  toggleDetailPanel,
}
