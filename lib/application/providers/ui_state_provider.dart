import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/glass.dart';
import '../../core/platform.dart';
import '../../domain/models/api_config.dart';
import '../../domain/models/conversation.dart';
import 'database_provider.dart';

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

/// 桌面端侧栏折叠状态（Talkroom macOS 重构 P1-A / P3 持久化）。
///
/// false = 展开（280dp 原生 sidebar）；true = 折叠（内容区占满窗口）。
/// 窗口重排、会话切换、视图切换后仍记忆，并在 P3 落盘到 settings 表，
/// 应用重启后恢复上次状态。
final desktopSidebarCollapsedProvider =
    StateNotifierProvider<DesktopSidebarCollapsedNotifier, bool>((ref) {
  return DesktopSidebarCollapsedNotifier(ref);
});

/// 侧栏折叠状态控制器（内存状态 + settings 表持久化）。
///
/// 读取失败（如测试未注入数据库）时保持默认「展开」，不影响外壳渲染。
class DesktopSidebarCollapsedNotifier extends StateNotifier<bool> {
  DesktopSidebarCollapsedNotifier(this._ref) : super(false) {
    _restore();
  }

  /// settings 表中的键名（与移动端设置项共享同一 kv 表，键前缀区分）。
  static const String storageKey = 'desktop.sidebarCollapsed';

  final Ref _ref;

  Future<void> _restore() async {
    try {
      final value = await _ref
          .read(appDatabaseProvider)
          .settingsRepository
          .getValue(storageKey);
      if (!mounted || value == null) return;
      state = value == '1';
    } catch (_) {
      // 数据库不可用（部分测试场景）：保留默认展开态。
    }
  }

  /// 设置折叠态并落盘（值未变化时不重复写库）。
  Future<void> setCollapsed(bool collapsed) async {
    if (state == collapsed) return;
    state = collapsed;
    try {
      await _ref
          .read(appDatabaseProvider)
          .settingsRepository
          .setValue(storageKey, collapsed ? '1' : '0');
    } catch (_) {
      // 写库失败只影响下次启动的恢复，不影响当前交互。
    }
  }

  /// 切换折叠态（工具栏按钮 / ⌘⌃S 共用）。
  Future<void> toggle() => setCollapsed(!state);
}

/// 桌面端原生玻璃材质类型（Talkroom macOS 重构 P2）。
///
/// 启动时由 [LlmChatApp] 读取 Runner 注入的窗口底层材质后写入；
/// [DesktopGlassKind.none] 表示材质不可用（非 macOS / 系统降低透明度 /
/// 注入失败），侧栏与工具栏回退为纯色表面。测试可直接 override。
final desktopGlassKindProvider = StateProvider<DesktopGlassKind>(
  (ref) => AppGlass.effectiveKind,
);

/// 桌面端可拖拽侧栏宽度（默认 280dp，范围 220..420dp，落盘持久化）。
final desktopSidebarWidthProvider =
    StateNotifierProvider<DesktopDimensionNotifier, double>((ref) {
  return DesktopDimensionNotifier(
    ref,
    storageKey: 'desktop.sidebarWidth',
    defaultValue: 280.0,
    minValue: 220.0,
    maxValue: 420.0,
  );
});

/// 桌面端可拖拽右侧详情面板宽度（默认 300dp，范围 260..460dp，落盘持久化）。
final desktopDetailWidthProvider =
    StateNotifierProvider<DesktopDimensionNotifier, double>((ref) {
  return DesktopDimensionNotifier(
    ref,
    storageKey: 'desktop.detailWidth',
    defaultValue: 300.0,
    minValue: 260.0,
    maxValue: 460.0,
  );
});

/// 通用桌面列宽持久化控制器：拖拽期间内存实时更新，松手或重置时写入 settings 表。
class DesktopDimensionNotifier extends StateNotifier<double> {
  DesktopDimensionNotifier(
    this._ref, {
    required this.storageKey,
    required this.defaultValue,
    required this.minValue,
    required this.maxValue,
  }) : super(defaultValue) {
    _restore();
  }

  final Ref _ref;
  final String storageKey;
  final double defaultValue;
  final double minValue;
  final double maxValue;

  Future<void> _restore() async {
    try {
      final raw = await _ref
          .read(appDatabaseProvider)
          .settingsRepository
          .getValue(storageKey);
      if (!mounted || raw == null) return;
      final parsed = double.tryParse(raw);
      if (parsed != null) {
        state = parsed.clamp(minValue, maxValue).toDouble();
      }
    } catch (_) {}
  }

  void updateByDelta(double delta) {
    final next = (state + delta).clamp(minValue, maxValue).toDouble();
    if (next != state) {
      state = next;
    }
  }

  Future<void> persist() async {
    try {
      await _ref
          .read(appDatabaseProvider)
          .settingsRepository
          .setValue(storageKey, state.toStringAsFixed(1));
    } catch (_) {}
  }

  Future<void> reset() async {
    state = defaultValue;
    await persist();
  }
}
