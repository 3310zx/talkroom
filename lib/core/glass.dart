import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'accessibility.dart';
import 'platform.dart';

/// 桌面窗口原生材质类型（Talkroom macOS P2 原生玻璃）。
///
/// 材质由 Runner 原生层铺在窗口最底层（Flutter 视图之下），Flutter 侧只
/// 负责在「侧栏 / 工具栏」区域留空让材质透出，不做任何自绘模糊。
enum DesktopGlassKind {
  /// 无原生材质：非 macOS、原生注入失败，或系统要求「降低透明度」。
  /// 所有材质区域回退为纯色表面。
  none,

  /// macOS 12–15：[NSVisualEffectView] 的 sidebar 材质（半透明毛玻璃）。
  vibrancy,

  /// macOS 26+：[NSGlassEffectView] 的 Liquid Glass 材质。
  liquid,
}

/// macOS 原生玻璃材质能力查询。
///
/// 与 [AppAccessibility] 同构：启动时异步读取一次，失败静默回退纯色，
/// 不阻塞启动、不影响移动端。仅在 macOS 生效。
class AppGlass {
  /// 原生材质通道（Runner 侧实现：`getBackdrop` 返回 `{kind: String}`）。
  static const MethodChannel channel = MethodChannel('talkroom/glass');

  /// 原生层实际注入的材质类型（未读取成功时保持 [DesktopGlassKind.none]）。
  static DesktopGlassKind kind = DesktopGlassKind.none;

  static bool _loaded = false;

  /// 界面实际可用的材质：系统开启「降低透明度」时强制回退纯色，
  /// 保证系统级辅助功能偏好优先于视觉效果。
  static DesktopGlassKind get effectiveKind {
    if (AppAccessibility.reduceTransparency) return DesktopGlassKind.none;
    return kind;
  }

  /// 加载原生材质能力（幂等：只执行一次；异常静默回退纯色）。
  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    if (!AppPlatform.isMacOS) return;
    try {
      final result =
          await channel.invokeMethod<Map<Object?, Object?>>('getBackdrop');
      kind = parseKind(result?['kind'] as String?);
    } catch (_) {
      // 旧版本 Runner / 通道不可用：保持 none，侧栏走纯色回退。
      kind = DesktopGlassKind.none;
    }
  }

  /// 同步界面明暗给原生材质（幂等：仅在变化时下发）。
  ///
  /// 系统外观与 App 主题可能不一致（例如系统深色 + App 浅色），
  /// 原生玻璃若跟随系统外观会渲染成深色块，与浅色界面割裂；
  /// 这里以 Flutter 实际主题亮度为准，让材质外观与界面一致。
  static void syncAppearance(Brightness brightness) {
    if (!AppPlatform.isMacOS) return;
    if (effectiveKind == DesktopGlassKind.none) return;
    final value = brightness == Brightness.dark ? 'dark' : 'light';
    if (_lastAppearance == value) return;
    _lastAppearance = value;
    channel.invokeMethod<void>('setAppearance', value).catchError((_) {});
  }

  static String? _lastAppearance;

  /// 解析原生返回的材质标识（未知值一律视为无材质，避免误判导致透底）。
  static DesktopGlassKind parseKind(String? raw) {
    switch (raw) {
      case 'liquid':
        return DesktopGlassKind.liquid;
      case 'vibrancy':
        return DesktopGlassKind.vibrancy;
      default:
        return DesktopGlassKind.none;
    }
  }

  /// 测试用：重置缓存，便于串行用例重复调用 [load]。
  @visibleForTesting
  static void resetForTesting() {
    _loaded = false;
    kind = DesktopGlassKind.none;
  }
}
