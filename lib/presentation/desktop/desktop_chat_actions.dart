import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// macOS 桌面端会话动作（原生工具栏 / 菜单栏 → 嵌入的聊天页）。
///
/// P3：会话参数、导出、压缩上下文三个动作原本只存在于聊天页自带 AppBar
/// （移动端形态）。桌面端由 [DesktopShell] 承担标题栏，`ChatPage(embedded: true)`
/// 不渲染自身 AppBar，因此通过本总线把动作从内容区上移到窗口标题栏。
enum DesktopChatAction {
  /// 会话参数（模型、温度、系统提示词等）
  conversationParams,

  /// 导出当前会话（Markdown / 纯文本 / PDF）
  exportConversation,

  /// 手动压缩上下文
  compressContext,

  /// 查看历史摘要（仅在已有摘要时可用）
  viewContextSummary,

  /// 清除历史摘要（仅在已有摘要时可用）
  clearContextSummary,

  /// 聚焦聊天输入框（即使尚未选中会话也可触发）
  focusInput,
}

/// 桌面端会话动作总线（工具栏按钮与菜单栏命令共用）。
///
/// 嵌入的 [ChatPage] 在 initState 注册回调，dispose 注销；外壳只负责触发。
/// 聊天页尚未挂载时（如设置视图首帧）动作被安全忽略，不抛异常。
class DesktopChatActionBus {
  DesktopChatActionBus._();

  static ValueChanged<DesktopChatAction>? _handler;

  /// 当前是否有聊天页接管动作（测试与调试用）。
  static bool get hasHandler => _handler != null;

  static void register(ValueChanged<DesktopChatAction> handler) {
    _handler = handler;
  }

  static void unregister(ValueChanged<DesktopChatAction> handler) {
    if (identical(_handler, handler)) _handler = null;
  }

  static void fire(DesktopChatAction action) {
    _handler?.call(action);
  }

  /// 测试收尾清理，避免总线状态跨用例泄漏。
  @visibleForTesting
  static void reset() {
    _handler = null;
  }
}

/// 桌面端快捷键定义（菜单栏 [PlatformMenuItem] 与工具栏 tooltip 共用）。
///
/// 取值遵循 macOS 惯例并避开系统/应用已占用组合：
/// - ⌘, 设置、⌘N 新建会话、⌘⇧S 同步服务器、⌘U 检查更新（既有）
/// - ⌘⌥P 会话参数、⌘⇧E 导出、⌘⇧K 压缩上下文
/// - ⌘I 详情面板（对齐 macOS「显示简介」）、⌘⌃S 侧栏、⌘F 搜索
class DesktopShortcuts {
  DesktopShortcuts._();

  static const SingleActivator conversationParams = SingleActivator(
    LogicalKeyboardKey.keyP,
    meta: true,
    alt: true,
  );

  static const SingleActivator exportConversation = SingleActivator(
    LogicalKeyboardKey.keyE,
    meta: true,
    shift: true,
  );

  static const SingleActivator compressContext = SingleActivator(
    LogicalKeyboardKey.keyK,
    meta: true,
    shift: true,
  );

  static const SingleActivator toggleDetailPanel = SingleActivator(
    LogicalKeyboardKey.keyI,
    meta: true,
  );

  static const SingleActivator toggleSidebar = SingleActivator(
    LogicalKeyboardKey.keyS,
    meta: true,
    control: true,
  );

  static const SingleActivator searchChats = SingleActivator(
    LogicalKeyboardKey.keyF,
    meta: true,
  );

  /// 工具栏 tooltip 用的快捷键提示（与菜单栏展示一致）。
  static const String conversationParamsHint = '会话参数（⌘⌥P）';
  static const String exportConversationHint = '导出会话（⌘⇧E）';
  static const String compressContextHint = '压缩上下文（⌘⇧K）';
  static const String toggleDetailPanelHint = '详情面板（⌘I）';
  static const String toggleSidebarHint = '显示/隐藏侧栏（⌘⌃S）';
  static const String searchChatsHint = '搜索聊天记录（⌘F）';
}
