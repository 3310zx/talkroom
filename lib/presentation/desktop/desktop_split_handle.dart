import 'package:flutter/material.dart';

/// 桌面端可拖拽分栏分隔线。
///
/// 布局几何宽度严格保持 `1.0` dp（与标准 `VerticalDivider(width: 1)` 完全等价，
/// 不破坏窗口列宽计算不变量），同时利用 `Stack(clipBehavior: Clip.none)`
/// 向左右各扩展 3.5dp 的透明鼠标交互热区（合计 8dp），支持：
/// - 悬停展示 `resizeColumn` 光标与高亮指示线；
/// - 水平拖拽实时调节相邻列宽；
/// - 拖拽松手回调持久化；
/// - 双击一键恢复默认列宽。
class DesktopSplitHandle extends StatefulWidget {
  const DesktopSplitHandle({
    super.key,
    required this.onDragDelta,
    this.onDragEnd,
    this.onDoubleTap,
  });

  /// 水平拖拽增量（dx > 0 向右，dx < 0 向左）。
  final ValueChanged<double> onDragDelta;

  /// 拖拽结束回调（用于落盘持久化）。
  final VoidCallback? onDragEnd;

  /// 双击恢复默认宽度回调。
  final VoidCallback? onDoubleTap;

  @override
  State<DesktopSplitHandle> createState() => _DesktopSplitHandleState();
}

class _DesktopSplitHandleState extends State<DesktopSplitHandle> {
  bool _hovering = false;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final active = _hovering || _dragging;
    final lineColor = active
        ? colorScheme.primary.withValues(alpha: _dragging ? 0.85 : 0.55)
        : Theme.of(context).dividerColor;

    return SizedBox(
      width: 1,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          ColoredBox(color: lineColor),
          Positioned(
            left: -3.5,
            right: -3.5,
            top: 0,
            bottom: 0,
            child: MouseRegion(
              cursor: SystemMouseCursors.resizeColumn,
              onEnter: (_) => setState(() => _hovering = true),
              onExit: (_) => setState(() => _hovering = false),
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onDoubleTap: widget.onDoubleTap,
                onHorizontalDragStart: (_) =>
                    setState(() => _dragging = true),
                onHorizontalDragUpdate: (details) =>
                    widget.onDragDelta(details.delta.dx),
                onHorizontalDragEnd: (_) {
                  setState(() => _dragging = false);
                  widget.onDragEnd?.call();
                },
                onHorizontalDragCancel: () {
                  setState(() => _dragging = false);
                  widget.onDragEnd?.call();
                },
                child: active
                    ? Center(
                        child: Container(
                          width: _dragging ? 2.5 : 2.0,
                          color: lineColor,
                        ),
                      )
                    : const SizedBox.expand(),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
