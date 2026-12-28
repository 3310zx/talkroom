import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform.dart';

/// macOS 原生系统集成服务（菜单栏常驻图标 / 全局快捷键 ⌥Space / Dock 菜单与角标 / 关闭驻留后台）。
class MacosSystemService {
  MacosSystemService._();

  static const MethodChannel channel = MethodChannel('talkroom/system');

  static void Function(String action, Map<String, Object?> args)?
      _actionHandler;
  static bool _initialized = false;

  static void registerActionHandler(
    void Function(String action, Map<String, Object?> args) handler,
  ) {
    _actionHandler = handler;
    ensureInitialized();
  }

  static void unregisterActionHandler(
    void Function(String action, Map<String, Object?> args) handler,
  ) {
    if (identical(_actionHandler, handler)) {
      _actionHandler = null;
    }
  }

  static void ensureInitialized() {
    if (!AppPlatform.isMacOS || _initialized) return;
    _initialized = true;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'onSystemAction') {
        final map = call.arguments as Map<Object?, Object?>?;
        final action = map?['action'];
        if (action is String) {
          final args = <String, Object?>{};
          map?.forEach((k, v) {
            if (k is String && k != 'action') {
              args[k] = v;
            }
          });
          _actionHandler?.call(action, args);
        }
      }
    });
  }

  /// 同步桌面系统集成开关到原生 Runner。
  static Future<void> configure({
    required bool menuBarIcon,
    required bool globalHotkey,
    required bool closeToBackground,
  }) async {
    if (!AppPlatform.isMacOS) return;
    ensureInitialized();
    try {
      await channel.invokeMethod<void>('configure', {
        'menuBarIcon': menuBarIcon,
        'globalHotkey': globalHotkey,
        'closeToBackground': closeToBackground,
      });
    } catch (_) {}
  }

  /// 同步最近会话到 macOS Dock 右键菜单。
  static Future<void> updateRecentConversations(
    List<({int id, String title})> items,
  ) async {
    if (!AppPlatform.isMacOS) return;
    ensureInitialized();
    try {
      await channel.invokeMethod<void>('setRecentConversations', [
        for (final item in items.take(5))
          {'id': item.id, 'title': item.title},
      ]);
    } catch (_) {}
  }

  /// 设置 Dock 图标角标（传入 null 或空串时清除角标）。
  static Future<void> setDockBadge(String? label) async {
    if (!AppPlatform.isMacOS) return;
    ensureInitialized();
    try {
      await channel.invokeMethod<void>('setDockBadge', label ?? '');
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _actionHandler = null;
  }
}
