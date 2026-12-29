import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import 'md1_tokens.dart';

/// 全局外观总开关（单一开关，改这一处即可整体切换视觉体系）。
///
/// - `true`（默认）：Material Design 1（Quantum Paper）—— 2dp 圆角、
///   实色 AppBar + 4dp 阴影、卡片/按钮 elevation 2、FAB 6、纸面 0xFFFAFAFA，
///   并强制 `useMaterial3 = false`；
/// - `false`：回退既有 M3 方案（`useMaterial3 = true`），令牌常量保留但不生效。
///
/// 说明：主题只影响组件外观，不改任何业务逻辑与数据；莫奈（壁纸动态取色）
/// 路径在两种取值下都可用（见 [AppTheme.monet]）。
const bool md1Enabled = false;

/// 主题模式：跟随系统 / 强制浅色 / 强制深色（持久化到 settings 表）。
enum AppThemeMode {
  system('system', '跟随系统'),
  light('light', '浅色'),
  dark('dark', '深色');

  const AppThemeMode(this.value, this.label);

  /// 持久化存储值
  final String value;

  /// 设置页展示名
  final String label;

  /// MaterialApp 使用的 themeMode。
  ThemeMode get themeMode => switch (this) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
      };

  static AppThemeMode fromValue(String? value) =>
      AppThemeMode.values.where((m) => m.value == value).firstOrNull ??
      AppThemeMode.system;
}

extension on Iterable<AppThemeMode> {
  AppThemeMode? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

/// 主题取色源模式（与 [AppThemeMode] 正交：亮暗 vs 取色来源）。
enum AppSeedMode {
  preset('preset', '默认（微信绿）'),
  custom('custom', '自定义取色'),
  monet('monet', '莫奈（壁纸动态）');

  const AppSeedMode(this.value, this.label);

  /// 持久化存储值
  final String value;

  /// 设置页展示名
  final String label;

  static AppSeedMode fromValue(String? value) =>
      AppSeedMode.values.where((m) => m.value == value).firstOrNull ??
      AppSeedMode.preset;
}

extension on Iterable<AppSeedMode> {
  AppSeedMode? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

/// 全局主题：微信绿 M3 方案（M3 语义色 token + 组件主题）。
///
/// 深浅色统一走 ColorScheme.fromSeed 生成路线，surface/outline/error 等
/// M3 语义 token 显式补全；界面字体挂载 NotoSansSC；组件（AppBar/按钮/
/// 输入框/列表/卡片/导航）按 M3 规范细化。
abstract final class AppTheme {
  /// 微信品牌绿（M3 seed 色）
  static const Color brandGreen = Color(0xFF07C160);

  /// 会话/聊天浅色背景
  static const Color chatBackground = Color(0xFFEDEDED);

  /// 顶部/底部导航深色（微信深绿灰）
  static const Color navDark = Color(0xFF2E2E2E);

  /// 全局界面字体（与导出 PDF 同族字体）
  static const String fontFamily = 'NotoSansSC';

  /// 预设色板（设置页「主题色」自定义取色用，8-12 个品牌色）
  static const List<Color> presetPalette = <Color>[
    Color(0xFF07C160), // 微信绿
    Color(0xFF4CAF50), // Material 绿
    Color(0xFF2196F3), // 蓝
    Color(0xFF0E7AE6), // 微信蓝
    Color(0xFF8E44AD), // 紫
    Color(0xFFE91E63), // 粉红
    Color(0xFFFF7043), // 橙
    Color(0xFFE74C3C), // 红
    Color(0xFF16A085), // 青
    Color(0xFF34495E), // 深蓝灰
    Color(0xFFF5A623), // 琥珀
    Color(0xFF795548), // 棕
  ];

  /// 解析 HEX 颜色字符串（支持 #RRGGBB / RRGGBB / #AARRGGBB），失败返回 null。
  static Color? parseHexColor(String? hex) {
    if (hex == null) return null;
    var s = hex.trim().replaceAll('#', '');
    if (s.length == 6) s = 'FF$s';
    if (s.length != 8) return null;
    final v = int.tryParse(s, radix: 16);
    return v == null ? null : Color(v);
  }

  /// 深色模式主色提亮（保证自定义深色主题对比度）
  static Color _liftForDark(Color c) => Color.lerp(c, Colors.white, 0.30)!;

  static ThemeData get light => build();
  static ThemeData get dark => build(brightness: Brightness.dark);

  /// 按指定 seed 构建主题（preset / custom 模式）。
  /// [highContrast]：系统「增加对比度」开启时提高文字/分隔对比（Liquid
  /// Glass 弱化回退，保证深色可读性，不依赖玻璃材质）。
  static ThemeData build({
    Color seed = brandGreen,
    Brightness brightness = Brightness.light,
    bool highContrast = false,
  }) =>
      _build(brightness, seed: seed, highContrast: highContrast);

  /// 莫奈模式：直接使用系统动态 scheme 构建主题；
  /// [dynamicScheme] 为 null（非 Android 12+）时降级为普通 seed 构建。
  static ThemeData monet(
    ColorScheme? dynamicScheme, {
    Brightness brightness = Brightness.light,
    bool highContrast = false,
  }) =>
      _build(
        brightness,
        useDynamic: dynamicScheme != null,
        dynamicScheme: dynamicScheme,
        highContrast: highContrast,
      );

  static ThemeData _build(
    Brightness brightness, {
    Color seed = brandGreen,
    bool useDynamic = false,
    ColorScheme? dynamicScheme,
    bool highContrast = false,
  }) {
    final isDark = brightness == Brightness.dark;

    ColorScheme scheme;
    if (useDynamic && dynamicScheme != null) {
      // 莫奈：原样使用系统动态 scheme，禁止手工覆盖（否则壁纸色被固定值覆盖失效）
      scheme = dynamicScheme;
    } else {
      // M3：以 seed 生成完整 tonal palette，再显式补全/固定关键语义 token。
      final isPresetSeed = seed == brandGreen;
      final base = ColorScheme.fromSeed(
        seedColor: seed,
        brightness: brightness,
      );
      scheme = base.copyWith(
        // —— 品牌主色随 seed（预设=微信绿，深色保持历史提亮值；
        //    自定义=用户色，深色自动提亮保证对比度） ——
        primary: isPresetSeed
            ? (isDark ? const Color(0xFF5FC95F) : brandGreen)
            : (isDark ? _liftForDark(seed) : seed),
        onPrimary: Colors.white,
        // 预设模式保留历史固定容器色避免视觉漂移；自定义模式随 seed 自动生成
        primaryContainer: isPresetSeed
            ? (isDark ? const Color(0xFF0F3D0F) : const Color(0xFFC9F3C9))
            : base.primaryContainer,
        onPrimaryContainer: isPresetSeed
            ? (isDark ? const Color(0xFFC9F3C9) : const Color(0xFF0E2A0E))
            : base.onPrimaryContainer,
        // —— surface 语义 token（聊天灰底 / 卡片分层） ——
        surface: isDark ? const Color(0xFF111111) : Colors.white,
        onSurface: isDark ? const Color(0xFFE4E4E4) : const Color(0xFF1B1B1B),
        surfaceContainerLowest: isDark ? const Color(0xFF0C0C0C) : Colors.white,
        surfaceContainerLow:
            isDark ? const Color(0xFF171717) : const Color(0xFFF7F7F7),
        surfaceContainer:
            isDark ? const Color(0xFF1C1C1E) : const Color(0xFFF2F2F2),
        surfaceContainerHigh:
            isDark ? const Color(0xFF232325) : const Color(0xFFECECEC),
        surfaceContainerHighest:
            isDark ? const Color(0xFF2A2A2C) : const Color(0xFFE4E4E4),
        // —— outline 语义 token（分隔线 / 边框） ——
        outline: isDark ? const Color(0xFF8A8A8E) : const Color(0xFF747474),
        outlineVariant:
            isDark ? const Color(0xFF3A3A3C) : const Color(0xFFDCDCDC),
        // —— error 语义 token ——
        error: isDark ? const Color(0xFFF2B8B5) : const Color(0xFFBA1A1A),
        onError: Colors.white,
        errorContainer:
            isDark ? const Color(0xFF93000A) : const Color(0xFFFFDAD6),
        onErrorContainer:
            isDark ? const Color(0xFFFFDAD6) : const Color(0xFF410002),
      );
    }

    // MD1 品牌语义色：仅在使用默认预设色（非莫奈动态、非自定义取色）时，
    // 把主色对齐 MD1 品牌 Indigo 500、强调色对齐 Pink A200。
    // 莫奈（壁纸取色）与自定义取色保持用户/系统色值，不做覆盖。
    if (md1Enabled &&
        !(useDynamic && dynamicScheme != null) &&
        seed == brandGreen) {
      scheme = scheme.copyWith(
        primary: Md1Tokens.brandIndigo,
        onPrimary: Colors.white,
        secondary: Md1Tokens.accentPink,
        onSecondary: Colors.white,
        secondaryContainer:
            isDark ? const Color(0xFF5C1B33) : const Color(0xFFFFD9E2),
        onSecondaryContainer:
            isDark ? const Color(0xFFFFD9E2) : const Color(0xFF3E001D),
      );
    }

    // Talkroom Liquid Glass 回退：系统「增加对比度」时提高文字/分隔/
    // 表面层次对比，保证深色模式可读性（不依赖玻璃材质；对不支持
    // Liquid Glass 的旧版 macOS 同样受益）。
    if (highContrast) {
      scheme = scheme.copyWith(
        onSurface: isDark ? Colors.white : const Color(0xFF000000),
        onSurfaceVariant:
            isDark ? const Color(0xFFCFCFD2) : const Color(0xFF3C3C3E),
        outline: isDark ? const Color(0xFFB4B4B8) : const Color(0xFF4A4A4C),
        outlineVariant:
            isDark ? const Color(0xFF4E4E52) : const Color(0xFFB8B8BC),
        surfaceContainerLowest:
            isDark ? const Color(0xFF0A0A0A) : const Color(0xFFFFFFFF),
        surfaceContainerLow:
            isDark ? const Color(0xFF141414) : const Color(0xFFF5F5F5),
        surfaceContainer:
            isDark ? const Color(0xFF1A1A1C) : const Color(0xFFEFEFEF),
        surfaceContainerHigh:
            isDark ? const Color(0xFF212124) : const Color(0xFFE8E8E8),
        surfaceContainerHighest:
            isDark ? const Color(0xFF28282B) : const Color(0xFFE0E0E0),
      );
    }

    return _buildThemeData(scheme, isDark: isDark);
  }

  /// MD1 文字层级（2014 Roboto 基准）。
  ///
  /// - 一级：16sp / w500 / 黑(白) 87%（titleMedium、bodyLarge）；
  /// - 二级：13sp / height 1.4 / 54%（bodyMedium），12sp 用于更小说明（bodySmall）。
  static TextTheme _md1TextTheme({required bool isDark}) {
    final brightness = isDark ? Brightness.dark : Brightness.light;
    final typography = Typography.material2014(platform: defaultTargetPlatform);
    final base = isDark ? typography.white : typography.black;
    final primary = Md1Tokens.primaryTextColor(brightness);
    final secondary = Md1Tokens.secondaryTextColor(brightness);
    return base.copyWith(
      titleLarge: base.titleLarge?.copyWith(
        fontSize: 20,
        fontWeight: FontWeight.w500,
        color: primary,
      ),
      titleMedium: base.titleMedium?.copyWith(
        fontSize: Md1Tokens.primaryFontSize,
        fontWeight: Md1Tokens.primaryFontWeight,
        color: primary,
      ),
      titleSmall: base.titleSmall?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w500,
        color: primary,
      ),
      bodyLarge: base.bodyLarge?.copyWith(
        fontSize: Md1Tokens.primaryFontSize,
        color: primary,
      ),
      bodyMedium: base.bodyMedium?.copyWith(
        fontSize: Md1Tokens.secondaryFontSize,
        height: Md1Tokens.secondaryLineHeight,
        color: secondary,
      ),
      bodySmall: base.bodySmall?.copyWith(
        fontSize: 12,
        height: Md1Tokens.secondaryLineHeight,
        color: secondary,
      ),
    );
  }

  static ThemeData _buildThemeData(ColorScheme scheme, {required bool isDark}) {
    final brightness = isDark ? Brightness.dark : Brightness.light;
    return ThemeData(
      // MD1 开关：MD1 属 M2 体系，关闭 Material 3 的 tonal/大圆角范式，
      // 圆角与 elevation 全部改由 [Md1Tokens] 驱动；开关关闭时回到 M3。
      useMaterial3: !md1Enabled,
      colorScheme: scheme,
      fontFamily: fontFamily,
      // MD1 纸面底色（浅色 0xFFFAFAFA / 深色 0xFF121212）；M3 沿用 surface。
      scaffoldBackgroundColor:
          md1Enabled ? Md1Tokens.paperFor(brightness) : scheme.surface,
      // MD1 文字层级：一级 16sp/w500 87%、二级 13sp/height1.4 54%。
      textTheme: md1Enabled ? _md1TextTheme(isDark: isDark) : null,
      // 页面转场：Android 启用系统预测性返回手势过渡，其它平台保持 FadeForwards。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      // MD1：实色 AppBar + 4dp 阴影 + 标题左对齐（M3 为透明底 + 居中标题）。
      // 状态栏图标明暗随 AppBar 底色亮度自适应，避免浅紫/深色底上图标看不清。
      appBarTheme: () {
        final appBarBg = md1Enabled
            ? scheme.primary
            : (isDark ? scheme.surfaceContainer : Colors.white);
        final appBarFg = md1Enabled
            ? scheme.onPrimary
            : (isDark ? Colors.white : Colors.black87);
        final barIsDark =
            ThemeData.estimateBrightnessForColor(appBarBg) == Brightness.dark;
        return AppBarTheme(
          backgroundColor: appBarBg,
          foregroundColor: appBarFg,
          surfaceTintColor: Colors.transparent,
          elevation: md1Enabled ? Md1Tokens.appBarElevation : 0.5,
          scrolledUnderElevation: md1Enabled ? Md1Tokens.appBarElevation : 2,
          centerTitle: !md1Enabled,
          systemOverlayStyle: SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness:
                barIsDark ? Brightness.light : Brightness.dark,
            statusBarBrightness:
                barIsDark ? Brightness.dark : Brightness.light,
            systemNavigationBarColor: Colors.transparent,
            systemNavigationBarIconBrightness:
                isDark ? Brightness.light : Brightness.dark,
            systemNavigationBarContrastEnforced: false,
          ),
          titleTextStyle: md1Enabled
              ? TextStyle(
                  fontSize: Md1Tokens.primaryFontSize,
                  fontWeight: Md1Tokens.primaryFontWeight,
                  color: appBarFg,
                )
              : null,
        );
      }(),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: isDark ? scheme.surfaceContainer : Colors.white,
        indicatorColor: scheme.primary.withValues(alpha: 0.16),
        labelTextStyle: WidgetStatePropertyAll(
          TextStyle(
            fontSize: 12,
            color: isDark ? Colors.white : Colors.black87,
          ),
        ),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: isDark ? scheme.surfaceContainer : Colors.white,
        selectedIconTheme: IconThemeData(color: scheme.primary),
        selectedLabelTextStyle: TextStyle(
          color: scheme.primary,
          fontWeight: FontWeight.w600,
        ),
        unselectedIconTheme: IconThemeData(
          color: isDark ? Colors.white70 : Colors.black54,
        ),
        unselectedLabelTextStyle: TextStyle(
          color: isDark ? Colors.white70 : Colors.black54,
        ),
        indicatorColor: scheme.primary.withValues(alpha: 0.16),
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 0.5,
        space: 0.5,
      ),
      listTileTheme: ListTileThemeData(
        selectedColor: isDark ? Colors.white : Colors.black87,
        selectedTileColor:
            scheme.primary.withValues(alpha: isDark ? 0.22 : 0.12),
        iconColor: isDark ? Colors.white70 : Colors.black54,
        shape: RoundedRectangleBorder(
          borderRadius:
              md1Enabled ? Md1Tokens.radius : BorderRadius.circular(12),
        ),
      ),
      // MD1：卡片为白色纸片 + elevation 2 + 2dp 圆角（M3 为 0 高度 + 12dp 圆角）。
      cardTheme: CardThemeData(
        color: md1Enabled
            ? Md1Tokens.cardPaperFor(brightness)
            : scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        elevation: md1Enabled ? Md1Tokens.cardElevation : 0,
        shape: RoundedRectangleBorder(
          borderRadius:
              md1Enabled ? Md1Tokens.radius : BorderRadius.circular(12),
        ),
        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      ),
      // MD1 主按钮（Raised 语义）：elevation 2 + 2dp 圆角。
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: Md1Tokens.buttonElevation,
          shape: RoundedRectangleBorder(borderRadius: Md1Tokens.radius),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          elevation: md1Enabled ? Md1Tokens.buttonElevation : 0,
          shape: RoundedRectangleBorder(
            borderRadius:
                md1Enabled ? Md1Tokens.radius : BorderRadius.circular(12),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          shape: RoundedRectangleBorder(
            borderRadius:
                md1Enabled ? Md1Tokens.radius : BorderRadius.circular(12),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.primary,
          side: BorderSide(color: scheme.outline),
          shape: RoundedRectangleBorder(
            borderRadius:
                md1Enabled ? Md1Tokens.radius : BorderRadius.circular(12),
          ),
        ),
      ),
      // MD1：56dp 圆形 FAB、Pink A200 底、elevation 6。
      floatingActionButtonTheme: md1Enabled
          ? FloatingActionButtonThemeData(
              backgroundColor: Md1Tokens.accentPink,
              foregroundColor: Colors.white,
              elevation: Md1Tokens.fabElevation,
              focusElevation: Md1Tokens.fabElevation,
              hoverElevation: Md1Tokens.fabElevation + 2,
              highlightElevation: Md1Tokens.fabElevation + 2,
              shape: const CircleBorder(),
              sizeConstraints: const BoxConstraints.tightFor(
                width: Md1Tokens.fabSize,
                height: Md1Tokens.fabSize,
              ),
            )
          : const FloatingActionButtonThemeData(),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outlineVariant),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        filled: true,
        fillColor: isDark
            ? scheme.surfaceContainerHighest
            : scheme.surfaceContainerLow,
        hintStyle: TextStyle(color: scheme.onSurfaceVariant),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor:
            isDark ? scheme.surfaceContainerHigh : const Color(0xFF323232),
        // 暗色模式可读性修复：SnackBar 文字统一白色加粗，
        // 在深灰/深色背景上均保持高对比，亮暗主题一致可读。
        contentTextStyle:
            const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        showDragHandle: true,
        surfaceTintColor: Colors.transparent,
      ),
    );
  }
}
