import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform.dart';

/// 系统辅助功能与外观偏好（macOS Liquid Glass 回退 + 系统强调色动态取色）。
///
/// - [increaseContrast]：系统「增加对比度」开启 → 主题切换到高对比变体；
/// - [reduceTransparency]：系统「降低透明度」开启 → 界面减少依赖玻璃质感；
/// - [accentColor]：macOS 系统强调色（`NSColor.controlAccentColor`），用于莫奈模式兜底。
///
/// 仅 macOS 生效；其他平台保持默认值，不影响移动/平板端。
class AppAccessibility {
  static const MethodChannel _channel = MethodChannel('talkroom/accessibility');

  /// 系统「增加对比度」偏好（读取成功后缓存）。
  static bool increaseContrast = false;

  /// 系统「降低透明度」偏好（读取成功后缓存）。
  static bool reduceTransparency = false;

  /// macOS 系统强调色（`#RRGGBB` 解析后的 [Color]）。
  static Color? accentColor;

  /// 任一系统偏好或强调色变化时自增，供根组件实时刷新主题与材质。
  static final ValueNotifier<int> changeNotifier = ValueNotifier<int>(0);

  static bool _loaded = false;

  /// 加载系统偏好并注册实时变化监听（幂等：只执行一次；失败静默保持默认）。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    if (!AppPlatform.isMacOS) return;

    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onAccessibilityChanged':
          final map = call.arguments as Map<Object?, Object?>?;
          increaseContrast = map?['increaseContrast'] == true;
          reduceTransparency = map?['reduceTransparency'] == true;
          changeNotifier.value++;
        case 'onAccentColorChanged':
          final hex = (call.arguments as Map<Object?, Object?>?)?['hex'];
          accentColor = _parseHex(hex is String ? hex : null);
          changeNotifier.value++;
      }
    });

    try {
      final result =
          await _channel.invokeMethod<Map<Object?, Object?>>('getAccessibilityPrefs');
      increaseContrast = result?['increaseContrast'] == true;
      reduceTransparency = result?['reduceTransparency'] == true;
      final hex = result?['accentColor'];
      if (hex is String) {
        accentColor = _parseHex(hex);
      }
    } catch (_) {
      // 读取失败（旧版系统/权限差异）保持默认，界面不因偏好读取异常崩溃。
    }
  }

  static Color? _parseHex(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.trim().replaceFirst('#', '');
    if (cleaned.length != 6) return null;
    final value = int.tryParse(cleaned, radix: 16);
    if (value == null) return null;
    return Color(0xFF000000 | value);
  }

  @visibleForTesting
  static void resetForTesting() {
    _loaded = false;
    increaseContrast = false;
    reduceTransparency = false;
    accentColor = null;
    changeNotifier.value = 0;
  }
}
