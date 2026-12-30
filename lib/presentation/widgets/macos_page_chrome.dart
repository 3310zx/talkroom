import 'package:flutter/material.dart';

import '../../core/macos_window.dart';
import '../../core/platform.dart';

/// 适配 macOS 原生融合标题栏（`.fullSizeContentView`）的通用 AppBar：
///
/// - macOS 非全屏下自动将返回按钮（及自定义 leading）右移避开左上角红绿灯，
///   并将标题栏空白区包裹在 [MacosWindowDragArea] 中支持拖拽移动与双击缩放；
/// - 移动端 / Web 保持标准 Material AppBar 表现。
class MacosSafeAppBar extends StatelessWidget implements PreferredSizeWidget {
  const MacosSafeAppBar({
    super.key,
    this.title,
    this.leading,
    this.automaticallyImplyLeading = true,
    this.actions,
    this.bottom,
    this.centerTitle,
    this.backgroundColor,
    this.foregroundColor,
    this.elevation,
    this.scrolledUnderElevation,
  });

  final Widget? title;
  final Widget? leading;
  final bool automaticallyImplyLeading;
  final List<Widget>? actions;
  final PreferredSizeWidget? bottom;
  final bool? centerTitle;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? elevation;
  final double? scrolledUnderElevation;

  double get _toolbarHeight => AppPlatform.isMacOS ? 46.0 : kToolbarHeight;

  @override
  Size get preferredSize => Size.fromHeight(
        _toolbarHeight + (bottom?.preferredSize.height ?? 0.0),
      );

  @override
  Widget build(BuildContext context) {
    if (!AppPlatform.isMacOS) {
      return AppBar(
        title: title,
        leading: leading,
        automaticallyImplyLeading: automaticallyImplyLeading,
        actions: actions,
        bottom: bottom,
        centerTitle: centerTitle,
        backgroundColor: backgroundColor,
        foregroundColor: foregroundColor,
        elevation: elevation,
        scrolledUnderElevation: scrolledUnderElevation,
      );
    }

    return ValueListenableBuilder<MacosWindowState>(
      valueListenable: MacosWindowService.stateNotifier,
      builder: (context, winState, _) {
        final leftInset = winState.effectiveLeftInset;
        final canPop = Navigator.of(context).canPop();
        final Widget? effectiveLeading;
        final double? effectiveLeadingWidth;

        if (leading != null) {
          effectiveLeading = Padding(
            padding: EdgeInsets.only(left: leftInset),
            child: leading,
          );
          effectiveLeadingWidth = leftInset + 48.0;
        } else if (automaticallyImplyLeading && canPop) {
          effectiveLeading = Padding(
            padding: EdgeInsets.only(left: leftInset),
            child: IconButton(
              icon: const Icon(Icons.chevron_left, size: 22),
              tooltip: '返回（⌘←）',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
          );
          effectiveLeadingWidth = leftInset + 48.0;
        } else {
          effectiveLeading = null;
          effectiveLeadingWidth = leftInset > 0 ? leftInset : null;
        }

        return MacosWindowDragArea(
          child: AppBar(
            toolbarHeight: _toolbarHeight,
            title: title,
            centerTitle: centerTitle ?? true,
            automaticallyImplyLeading: false,
            leading: effectiveLeading,
            leadingWidth: effectiveLeadingWidth,
            actions: actions,
            backgroundColor: backgroundColor,
            foregroundColor: foregroundColor,
            elevation: elevation ?? 0,
            scrolledUnderElevation: scrolledUnderElevation ?? 0,
            bottom: bottom ??
                const PreferredSize(
                  preferredSize: Size.fromHeight(1),
                  child: Divider(height: 1),
                ),
          ),
        );
      },
    );
  }
}

/// 大屏设备（macOS / 平板横屏）内容居中限宽容器，避免表单与列表铺满 1440px+ 整屏。
class ResponsivePageBody extends StatelessWidget {
  const ResponsivePageBody({
    super.key,
    required this.child,
    this.maxWidth = 740.0,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
