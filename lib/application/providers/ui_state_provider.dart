import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/glass.dart';
import '../../core/platform.dart';
import '../../domain/models/api_config.dart';
import '../../domain/models/conversation.dart';

/// 当前选中会话（三栏/移动端共用）。
final selectedConversationProvider =
    StateProvider<Conversation?>((ref) => null);

/// 当前选中 API 配置（聊天页顶栏展示模型名/API 名）。
final selectedApiConfigProvider = StateProvider<ApiConfig?>((ref) => null);

/// 移动端底部 Tab 索引（0=聊天，1=设置），供「去添加 API」引导切换。
final mobileTabProvider = StateProvider<int>((ref) => 0);

/// 跨会话搜索跳转目标消息 id（R12，v1.0.15）。
///
/// 全局搜索页命中后写入，ChatPage 监听到非空值时滚动定位到该消息，
/// 定位完成后自动清空，避免重复滚动。
final pendingSearchMessageIdProvider = StateProvider<int?>((ref) => null);

/// 桌面端聊天详情面板显隐（Talkroom macOS 重构：默认隐藏，聊天页「详情」
/// 按钮展开；平板端保持默认展开以维持既有三栏布局，不破坏平板体验）。
final detailPanelVisibleProvider = StateProvider<bool>((ref) {
  return AppPlatform.isMacOS ? false : true;
});

/// 桌面端侧栏折叠状态（Talkroom macOS 重构 P1-A）。
///
/// false = 展开（280dp 原生 sidebar）；true = 折叠（内容区占满窗口）。
/// 状态保存在本 provider 中，窗口重排、会话切换、视图切换后仍记忆；
/// 落盘持久化在 P3「桌面细节」阶段接入设置表。
final desktopSidebarCollapsedProvider = StateProvider<bool>((ref) => false);

/// 桌面端原生玻璃材质类型（Talkroom macOS 重构 P2）。
///
/// 启动时由 [LlmChatApp] 读取 Runner 注入的窗口底层材质后写入；
/// [DesktopGlassKind.none] 表示材质不可用（非 macOS / 系统降低透明度 /
/// 注入失败），侧栏与工具栏回退为纯色表面。测试可直接 override。
final desktopGlassKindProvider = StateProvider<DesktopGlassKind>(
  (ref) => AppGlass.effectiveKind,
);
