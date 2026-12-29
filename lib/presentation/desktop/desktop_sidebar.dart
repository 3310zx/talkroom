import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/cloud_sync_provider.dart';
import '../../application/providers/conversations_provider.dart';
import '../../application/providers/local_server_provider.dart';
import '../../application/providers/messages_provider.dart';
import '../../application/providers/sync_provider.dart';
import '../../application/providers/ui_state_provider.dart';
import '../../core/macos_window.dart';
import '../../core/md1_tokens.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../domain/models/conversation.dart';
import '../search/global_search_page.dart';
import 'desktop_glass.dart';

/// 侧栏会话分组（macOS 原生 sidebar 形态：按更新时间分组）。
class DesktopSidebarGroup {
  const DesktopSidebarGroup({required this.label, required this.conversations});

  /// 分组标题（置顶 / 今天 / 昨天 / 最近 7 天 / 最近 30 天 / 更早）。
  final String label;

  /// 该分组下的会话（按 updatedAt 倒序）。
  final List<Conversation> conversations;
}

/// 分组顺序（置顶固定在最前，其后的时间段按由新到旧）。
const List<String> desktopSidebarGroupOrder = <String>[
  '置顶',
  '今天',
  '昨天',
  '最近 7 天',
  '最近 30 天',
  '更早',
];

/// 按更新时间把会话归入 macOS sidebar 风格的时间分组。
///
/// - 归档会话不进入侧栏（归档列表仍有独立入口，避免两处内容重复）；
/// - 置顶会话单独成组，且不受时间影响；
/// - [now] 显式传入，便于测试构造确定的时间边界。
List<DesktopSidebarGroup> groupConversationsByTime(
  List<Conversation> conversations, {
  required DateTime now,
}) {
  final today = DateTime(now.year, now.month, now.day);
  final yesterdayStart = today.subtract(const Duration(days: 1));
  final weekStart = today.subtract(const Duration(days: 6));
  final monthStart = today.subtract(const Duration(days: 29));

  final buckets = <String, List<Conversation>>{};
  for (final conversation in conversations) {
    if (conversation.archived) continue;
    final String label;
    if (conversation.pinned) {
      label = '置顶';
    } else {
      final at = DateTime.fromMillisecondsSinceEpoch(conversation.updatedAt);
      final day = DateTime(at.year, at.month, at.day);
      if (!day.isBefore(today)) {
        label = '今天';
      } else if (!day.isBefore(yesterdayStart)) {
        label = '昨天';
      } else if (!day.isBefore(weekStart)) {
        label = '最近 7 天';
      } else if (!day.isBefore(monthStart)) {
        label = '最近 30 天';
      } else {
        label = '更早';
      }
    }
    buckets.putIfAbsent(label, () => <Conversation>[]).add(conversation);
  }

  final groups = <DesktopSidebarGroup>[];
  for (final label in desktopSidebarGroupOrder) {
    final items = buckets[label];
    if (items == null || items.isEmpty) continue;
    // 仓储返回的列表已按 updatedAt 倒序，这里再排一次以不依赖上游顺序。
    items.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    groups.add(DesktopSidebarGroup(label: label, conversations: items));
  }
  return groups;
}

/// 按侧栏视觉顺序展平可见会话列表（供键盘上下切换与 ⌘1..9 快捷定位使用）。
List<Conversation> orderedSidebarConversations(
  List<Conversation> conversations, {
  DateTime? now,
}) {
  final groups = groupConversationsByTime(
    conversations,
    now: now ?? DateTime.now(),
  );
  return <Conversation>[
    for (final g in groups) ...g.conversations,
  ];
}

/// macOS 原生形态侧栏（P1-A 结构分离 / P2 原生玻璃）。
///
/// 顶部：搜索入口 + 新建会话；中部：按时间分组的会话列表；
/// 底部：设置 / 关于。宽度固定 280dp，由 [DesktopShell] 负责折叠。
///
/// 背景经 [DesktopGlassSurface] 交给 Runner 注入的窗口底层原生材质
/// （macOS 26+ Liquid Glass / 12–15 NSVisualEffectView）；材质不可用时
/// 回退为 [ColorScheme.surfaceContainerLow] 纯色，Flutter 侧不做自绘模糊。
class DesktopSidebar extends ConsumerWidget {
  const DesktopSidebar({
    super.key,
    required this.onOpenSettings,
    required this.onOpenAbout,
    this.settingsSelected = false,
    this.now,
  });

  /// 侧栏宽度（macOS 惯例 260-300dp，取 280dp）。
  static const double width = 280;

  /// 侧栏根节点 key（供 widget 测试与折叠断言使用）。
  static const Key sidebarKey = Key('desktop-sidebar');

  /// 点击底部「设置」。
  final VoidCallback onOpenSettings;

  /// 点击底部「关于」。
  final VoidCallback onOpenAbout;

  /// 当前是否处于设置视图（用于高亮底部设置入口）。
  final bool settingsSelected;

  /// 分组基准时间，默认当前时间；测试可注入固定值。
  final DateTime? now;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final winState = ref.watch(macosWindowStateProvider);
    final currentWidth = ref.watch(desktopSidebarWidthProvider);
    final conversations = ref.watch(conversationsProvider);
    final selected = ref.watch(selectedConversationProvider);
    final groups = groupConversationsByTime(
      conversations,
      now: now ?? DateTime.now(),
    );

    return SizedBox(
      key: sidebarKey,
      width: currentWidth,
      // P2：原生玻璃材质区域 —— 玻璃可用时透明透出窗口底层材质，
      // 不可用时回退为 surfaceContainerLow 纯色。
      child: DesktopGlassSurface(
        fallbackColor: colorScheme.surfaceContainerLow,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (winState.effectiveTopInset > 0)
              MacosWindowDragArea(
                child: SizedBox(height: winState.effectiveTopInset),
              ),
            _buildHeader(context, ref),
            const Divider(height: 1),
            Expanded(
              child: groups.isEmpty
                  ? _buildEmptyState(context)
                  : ListView(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      children: [
                        for (final group in groups) ...[
                          _buildGroupLabel(context, group.label),
                          for (final conversation in group.conversations)
                            _SidebarConversationTile(
                              conversation: conversation,
                              selected: selected?.id == conversation.id,
                              onTap: () =>
                                  _selectConversation(ref, conversation),
                            ),
                        ],
                      ],
                    ),
            ),
            const Divider(height: 1),
            _buildFooter(context, ref),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final radius =
        md1Enabled ? Md1Tokens.radius : BorderRadius.circular(8);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      child: Row(
        children: [
          Expanded(
            child: Material(
              color: colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.55,
              ),
              borderRadius: radius,
              child: InkWell(
                borderRadius: radius,
                // P3：悬停高亮（深浅色均可见），光标提示可点击。
                hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
                focusColor: colorScheme.onSurface.withValues(alpha: 0.08),
                mouseCursor: SystemMouseCursors.click,
                onTap: () => _openSearch(context),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search,
                        size: 16,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '搜索会话',
                        style: TextStyle(
                          fontSize: 12,
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '新建会话',
            iconSize: 20,
            onPressed: () => _createConversation(ref),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupLabel(BuildContext context, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          '还没有会话',
          style: TextStyle(
            fontSize: 12,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, WidgetRef ref) {
    final serverStatus = ref.watch(localServerStatusProvider);
    final cloudStatus = ref.watch(cloudSyncStatusProvider);
    final lanSync = ref.watch(syncStatusProvider);
    final hasAnySync =
        serverStatus != null || cloudStatus.enabled || lanSync.enabled;
    final syncing = cloudStatus.syncing;
    final syncColor = syncing
        ? Colors.blue
        : (cloudStatus.lastError != null
            ? Theme.of(context).colorScheme.error
            : ((serverStatus != null || cloudStatus.enabled || lanSync.connected)
                ? const Color(0xFF07C160)
                : Colors.orange));
    final syncLabel = syncing
        ? '云同步中…'
        : (cloudStatus.enabled
            ? '云同步已开启'
            : (serverStatus != null
                ? '本地服务 :${serverStatus.port}'
                : (lanSync.connected ? '局域网已连接' : '同步等待连接')));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Column(
        children: [
          if (hasAnySync)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 2, 10, 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: () {
                  if (cloudStatus.enabled && !cloudStatus.syncing) {
                    ref.read(cloudSyncServiceProvider).syncOnce(force: true);
                  } else {
                    onOpenSettings();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: syncColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          syncLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.sync,
                        size: 13,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          _SidebarFooterTile(
            icon: Icons.settings_outlined,
            label: '设置',
            selected: settingsSelected,
            onTap: onOpenSettings,
          ),
          _SidebarFooterTile(
            icon: Icons.info_outline,
            label: '关于',
            onTap: onOpenAbout,
          ),
        ],
      ),
    );
  }

  void _openSearch(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
    );
  }

  Future<void> _createConversation(WidgetRef ref) async {
    final id = await ref.read(conversationsProvider.notifier).create();
    Conversation? created;
    for (final conversation in ref.read(conversationsProvider)) {
      if (conversation.id == id) {
        created = conversation;
        break;
      }
    }
    if (created == null) return;
    ref.read(selectedConversationProvider.notifier).state = created;
    await ref.read(messagesProvider.notifier).loadForConversation(id);
  }

  void _selectConversation(WidgetRef ref, Conversation conversation) {
    ref.read(selectedConversationProvider.notifier).state = conversation;
    final id = conversation.id;
    if (id != null) {
      ref.read(messagesProvider.notifier).loadForConversation(id);
    }
  }
}

/// 侧栏会话条目（选中态用 secondaryContainer 轻量高亮，贴合 macOS 侧栏观感）。
class _SidebarConversationTile extends StatelessWidget {
  const _SidebarConversationTile({
    required this.conversation,
    required this.selected,
    required this.onTap,
  });

  final Conversation conversation;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected
            ? colorScheme.secondaryContainer.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          // P3：悬停态反馈；选中项叠加更明显的色块，避免鼠标位置感丢失。
          hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
          focusColor: colorScheme.onSurface.withValues(alpha: 0.08),
          mouseCursor: SystemMouseCursors.click,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (conversation.pinned) ...[
                      Icon(
                        Icons.push_pin_outlined,
                        size: 12,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        conversationDisplayTitle(conversation.title),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.bodyMedium?.copyWith(
                          fontSize: 13,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                  ],
                ),
                if (conversation.lastMessage.trim().isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    conversation.lastMessage,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 侧栏底部入口（设置 / 关于）。
class _SidebarFooterTile extends StatelessWidget {
  const _SidebarFooterTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? colorScheme.secondaryContainer.withValues(alpha: 0.55)
          : Colors.transparent,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        // P3：悬停态反馈（与列表条目保持一致）。
        hoverColor: colorScheme.onSurface.withValues(alpha: 0.08),
        focusColor: colorScheme.onSurface.withValues(alpha: 0.08),
        mouseCursor: SystemMouseCursors.click,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            children: [
              Icon(
                icon,
                size: 17,
                color: selected
                    ? colorScheme.onSecondaryContainer
                    : colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  color: selected
                      ? colorScheme.onSecondaryContainer
                      : colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
