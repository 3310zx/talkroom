import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'platform.dart';

/// macOS 原生窗口布局状态（红绿灯融合顶栏 + 全屏感知）。
@immutable
class MacosWindowState {
  const MacosWindowState({
    this.fullSizeTitlebar = false,
    this.isFullScreen = false,
    this.trafficLightWidth = 76.0,
    this.trafficLightHeight = 28.0,
  });

  /// Runner 是否已启用 `.fullSizeContentView` 融合标题栏。
  final bool fullSizeTitlebar;

  /// 当前窗口是否处于 macOS 原生全屏状态（全屏下系统自动收起红绿灯）。
  final bool isFullScreen;

  /// 红绿灯按钮组占用的左侧水平安全宽度（默认 76dp）。
  final double trafficLightWidth;

  /// 红绿灯按钮组占用的顶部垂直安全高度（默认 28dp）。
  final double trafficLightHeight;

  /// 当前生效的左侧红绿灯避让宽度（仅在融合标题栏且非全屏时生效）。
  double get effectiveLeftInset =>
      (fullSizeTitlebar && !isFullScreen) ? trafficLightWidth : 0.0;

  /// 当前生效的侧栏顶部红绿灯避让高度（仅在融合标题栏且非全屏时生效）。
  double get effectiveTopInset =>
      (fullSizeTitlebar && !isFullScreen) ? trafficLightHeight : 0.0;

  MacosWindowState copyWith({
    bool? fullSizeTitlebar,
    bool? isFullScreen,
    double? trafficLightWidth,
    double? trafficLightHeight,
  }) {
    return MacosWindowState(
      fullSizeTitlebar: fullSizeTitlebar ?? this.fullSizeTitlebar,
      isFullScreen: isFullScreen ?? this.isFullScreen,
      trafficLightWidth: trafficLightWidth ?? this.trafficLightWidth,
      trafficLightHeight: trafficLightHeight ?? this.trafficLightHeight,
    );
  }

  static MacosWindowState fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const MacosWindowState();
    return MacosWindowState(
      fullSizeTitlebar: map['fullSizeTitlebar'] == true,
      isFullScreen: map['isFullScreen'] == true,
      trafficLightWidth:
          (map['trafficLightWidth'] as num?)?.toDouble() ?? 76.0,
      trafficLightHeight:
          (map['trafficLightHeight'] as num?)?.toDouble() ?? 28.0,
    );
  }
}

/// macOS 原生窗口交互通道（拖拽移动窗口、双击标题栏缩放/最小化、红绿灯状态同步）。
class MacosWindowService {
  MacosWindowService._();

  static const MethodChannel channel = MethodChannel('talkroom/window');

  static final ValueNotifier<MacosWindowState> stateNotifier =
      ValueNotifier<MacosWindowState>(const MacosWindowState());

  static bool _initialized = false;

  /// 初始化窗口状态并监听全屏切换事件。
  static Future<void> initialize() async {
    if (!AppPlatform.isMacOS) return;
    if (!_initialized) {
      _initialized = true;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'onWindowStateChanged') {
          final map = call.arguments as Map<Object?, Object?>?;
          stateNotifier.value = MacosWindowState.fromMap(map);
        }
      });
    }
    try {
      final map =
          await channel.invokeMethod<Map<Object?, Object?>>('getState');
      if (map != null) {
        stateNotifier.value = MacosWindowState.fromMap(map);
      }
    } catch (_) {
      // 测试环境或旧版 Runner 未注册通道时静默保持默认（不避让）。
    }
  }

  /// 触发原生窗口拖拽（`NSWindow.performDrag`）。
  static Future<void> startDrag() async {
    if (!AppPlatform.isMacOS) return;
    try {
      await channel.invokeMethod<void>('startDrag');
    } catch (_) {}
  }

  /// 触发原生标题栏双击行为（遵循系统 AppleActionOnDoubleClick 偏好）。
  static Future<void> doubleClickTitlebar() async {
    if (!AppPlatform.isMacOS) return;
    try {
      await channel.invokeMethod<void>('doubleClickTitlebar');
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTesting([MacosWindowState state = const MacosWindowState()]) {
    _initialized = false;
    stateNotifier.value = state;
  }
}

/// 供桌面组件响应式监听窗口红绿灯与全屏状态。
final macosWindowStateProvider = StateProvider<MacosWindowState>((ref) {
  void listener() {
    ref.controller.state = MacosWindowService.stateNotifier.value;
  }

  MacosWindowService.stateNotifier.addListener(listener);
  ref.onDispose(() {
    MacosWindowService.stateNotifier.removeListener(listener);
  });
  return MacosWindowService.stateNotifier.value;
});

/// 自定义标题栏可拖拽区域：空白处按下拖动移动窗口，双击触发缩放/最小化；
/// 子组件内的按钮仍优先响应自身点击事件。
class MacosWindowDragArea extends StatelessWidget {
  const MacosWindowDragArea({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!AppPlatform.isMacOS) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => MacosWindowService.startDrag(),
      onDoubleTap: MacosWindowService.doubleClickTitlebar,
      child: child,
    );
  }
}
