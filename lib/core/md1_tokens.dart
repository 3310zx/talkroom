import 'package:flutter/material.dart';

/// Material Design 1（Quantum Paper / Origami，2014–2016）设计令牌。
///
/// 设计意图：把 MD1 的「纸面 + 实色顶栏 + 实心投影」视觉参数集中到一处，
/// 避免各处硬编码圆角/阴影/透明度导致风格漂移。主题层（[AppTheme]）负责把
/// 这些令牌注入到各组件主题，页面层只引用令牌而不自行发明数值。
///
/// 与 M3（Liquid Glass / 大圆角 / tonal surface）的区别：
/// - 圆角一律 2dp（纸片裁切感），不使用 12/16dp 大圆角；
/// - 阴影为实心 elevation（卡片 2 / 按钮 2 / AppBar 4 / FAB 6），不靠描边分层；
/// - 纸面底色 0xFFFAFAFA，文字用黑/白 87% / 54% / 26% 三级不透明度。
///
/// 深色模式：MD1 原生无深色纸面，此处给出等价的 0xFF121212 纸面与白色
/// 三级不透明度，保证切换深色后层级关系不变。
abstract final class Md1Tokens {
  Md1Tokens._();

  // ── 形状 ────────────────────────────────────────────────────────

  /// 全局圆角：2dp（MD1 纸片规范）。
  static const double cornerRadius = 2;

  /// 令牌圆角对象（供 BoxDecoration / ShapeBorder 复用）。
  static const BorderRadius radius = BorderRadius.all(
    Radius.circular(cornerRadius),
  );

  /// 圆形裁切（FAB 与头像类）。MD1 FAB 为 56dp 正圆。
  static const BorderRadius circular = BorderRadius.all(Radius.circular(999));

  /// FAB 直径（MD1 默认 56dp）。
  static const double fabSize = 56;

  // ── 高度（实心投影） ─────────────────────────────────────────────

  /// 卡片 elevation。
  static const double cardElevation = 2;

  /// 按钮（Raised/Filled）elevation。
  static const double buttonElevation = 2;

  /// AppBar / 顶栏 elevation（配合 4dp 下方阴影）。
  static const double appBarElevation = 4;

  /// FAB elevation。
  static const double fabElevation = 6;

  // ── 颜色 ────────────────────────────────────────────────────────

  /// 浅色纸面底色（MD1 Grey 50）。
  static const Color paper = Color(0xFFFAFAFA);

  /// 深色纸面底色（MD1 无原生深色，取 Grey 900 作为等价纸面）。
  static const Color darkPaper = Color(0xFF121212);

  /// 卡片纸面（白色实心，靠 elevation 分层）。
  static const Color cardPaper = Color(0xFFFFFFFF);

  /// 深色卡片纸面。
  static const Color darkCardPaper = Color(0xFF1E1E1E);

  /// 品牌主色：Indigo 500。
  static const Color brandIndigo = Color(0xFF3F51B5);

  /// 强调色：Pink A200（FAB / 强调点在 MD1 中的标准用法）。
  static const Color accentPink = Color(0xFFFF4081);

  // ── 文字层级 ────────────────────────────────────────────────────

  /// 一级文字不透明度（标题/正文主信息）。
  static const double primaryTextOpacity = 0.87;

  /// 二级文字不透明度（说明/辅助信息）。
  static const double secondaryTextOpacity = 0.54;

  /// 禁用 / 空态不透明度（灰化图标与占位文案）。
  static const double disabledTextOpacity = 0.26;

  /// 一级文字字号。
  static const double primaryFontSize = 16;

  /// 一级文字字重。
  static const FontWeight primaryFontWeight = FontWeight.w500;

  /// 二级文字字号。
  static const double secondaryFontSize = 13;

  /// 二级文字行高倍数。
  static const double secondaryLineHeight = 1.4;

  // ── 空态范式 ────────────────────────────────────────────────────

  /// 空态图标尺寸。
  static const double emptyIconSize = 72;

  /// 空态图标不透明度（与禁用态同档 26%）。
  static const double emptyIconOpacity = disabledTextOpacity;

  /// 空态水平内边距。
  static const double emptyHorizontalPadding = 32;

  /// 空态图标与一级文本的间距。
  static const double emptyIconTextGap = 16;

  /// 空态一级文本与二级说明的间距。
  static const double emptyTextGap = 8;

  // ── 派生辅助 ────────────────────────────────────────────────────

  /// 纸面底色（按明暗取令牌）。
  static Color paperFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkPaper : paper;

  /// 卡片底色（按明暗取令牌）。
  static Color cardPaperFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkCardPaper : cardPaper;

  /// 一级文字色：黑/白 87%。
  static Color primaryTextColor(Brightness brightness) =>
      _baseInk(brightness).withValues(alpha: primaryTextOpacity);

  /// 二级文字色：黑/白 54%。
  static Color secondaryTextColor(Brightness brightness) =>
      _baseInk(brightness).withValues(alpha: secondaryTextOpacity);

  /// 禁用 / 空态文字与图标色：黑/白 26%。
  static Color disabledTextColor(Brightness brightness) =>
      _baseInk(brightness).withValues(alpha: disabledTextOpacity);

  /// 一级文本样式（16sp / w500 / 87%）。
  static TextStyle primaryTextStyle(Brightness brightness) => TextStyle(
        fontSize: primaryFontSize,
        fontWeight: primaryFontWeight,
        height: 1.25,
        color: primaryTextColor(brightness),
      );

  /// 二级说明文本样式（13sp / 行高 1.4 / 54%）。
  static TextStyle secondaryTextStyle(Brightness brightness) => TextStyle(
        fontSize: secondaryFontSize,
        height: secondaryLineHeight,
        color: secondaryTextColor(brightness),
      );

  /// 空态图标颜色（26% 灰化）。
  static Color emptyIconColor(Brightness brightness) =>
      _baseInk(brightness).withValues(alpha: emptyIconOpacity);

  static Color _baseInk(Brightness brightness) => brightness == Brightness.dark
      ? const Color(0xFFFFFFFF)
      : const Color(0xFF000000);
}
