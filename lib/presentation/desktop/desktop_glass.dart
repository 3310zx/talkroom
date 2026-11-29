import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/ui_state_provider.dart';
import '../../core/glass.dart';

/// 当前是否启用原生玻璃透底（材质可用且系统未要求降低透明度）。
bool isDesktopGlassActive(WidgetRef ref) =>
    ref.watch(desktopGlassKindProvider) != DesktopGlassKind.none;

/// 玻璃区域底（Talkroom macOS P2）。
///
/// 原生玻璃由 Runner 铺在窗口最底层（Flutter 视图之下）：
/// - 玻璃可用时本组件完全透明，让窗口底层材质「透」上来，
///   Flutter 侧不自绘模糊，材质始终是系统原生效果；
/// - 玻璃不可用（非 macOS / macOS 12–15 注入失败 / 系统「降低透明度」）
///   时回退为 [fallbackColor] 纯色，视觉与移动端一致且可读性有保障。
///
/// 仅用于侧栏与工具栏；内容区必须保持不透明表面。
class DesktopGlassSurface extends ConsumerWidget {
  const DesktopGlassSurface({
    super.key,
    required this.fallbackColor,
    required this.child,
    this.borderRadius,
  });

  /// 玻璃不可用时的回退底色。
  final Color fallbackColor;

  /// 内容（在玻璃之上绘制）。
  final Widget child;

  /// 圆角（浮层类材质区域使用）。
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final glass = isDesktopGlassActive(ref);
    if (glass) {
      // 原生材质跟随界面明暗（系统外观与 App 主题可能不一致，
      // 原料跟随系统会与浅色界面割裂）。幂等下发，不会抖动。
      AppGlass.syncAppearance(Theme.of(context).brightness);
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: glass ? Colors.transparent : fallbackColor,
        borderRadius: borderRadius,
      ),
      child: child,
    );
  }
}
