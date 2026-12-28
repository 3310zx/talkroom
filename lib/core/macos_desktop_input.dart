import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform.dart';

/// macOS 桌面端原生输入增强服务（Finder 文件/位图拖拽 & 剪贴板图片/文件直粘）。
class MacosDesktopInputService {
  MacosDesktopInputService._();

  static const MethodChannel channel = MethodChannel('talkroom/desktop_input');

  /// 当前是否有外部文件/图片正在窗口上方拖拽悬停（用于渲染投放遮罩）。
  static final ValueNotifier<bool> draggingNotifier =
      ValueNotifier<bool>(false);

  static ValueChanged<List<String>>? _dropHandler;
  static bool _initialized = false;

  static void ensureInitialized() {
    if (!AppPlatform.isMacOS || _initialized) return;
    _initialized = true;
    channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'onDragHover':
          draggingNotifier.value = call.arguments == true;
        case 'onFilesDropped':
          draggingNotifier.value = false;
          final raw = call.arguments;
          if (raw is List) {
            final paths = raw
                .whereType<String>()
                .where((p) => p.trim().isNotEmpty)
                .toList();
            if (paths.isNotEmpty) {
              _dropHandler?.call(paths);
            }
          }
      }
    });
  }

  static void registerDropHandler(ValueChanged<List<String>> handler) {
    ensureInitialized();
    _dropHandler = handler;
  }

  static void unregisterDropHandler(ValueChanged<List<String>> handler) {
    if (identical(_dropHandler, handler)) {
      _dropHandler = null;
    }
    draggingNotifier.value = false;
  }

  /// 检查 macOS 系统剪贴板是否包含待粘贴的文件或纯截屏位图。
  ///
  /// - 若用户在 Finder 中复制了文件，返回对应文件路径列表；
  /// - 若剪贴板无纯文本（如 `⌘⌃⇧4` 系统截屏），自动落盘为临时 PNG 并返回路径；
  /// - 若剪贴板为常规文本（含富文本附带预览图），返回空列表以走默认文本粘贴。
  static Future<List<String>> readClipboardAttachmentPaths() async {
    if (!AppPlatform.isMacOS) return const <String>[];
    ensureInitialized();
    try {
      final res = await channel
          .invokeMethod<Map<Object?, Object?>>('readClipboardAttachments');
      final raw = res?['paths'];
      if (raw is List) {
        return raw
            .whereType<String>()
            .where((p) => p.trim().isNotEmpty)
            .toList();
      }
    } catch (_) {}
    return const <String>[];
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _dropHandler = null;
    draggingNotifier.value = false;
  }
}

/// 桌面端粘贴拦截钩子：允许聊天页优先消费剪贴板中的位图/文件附件，无附件时回退普通文本粘贴。
class DesktopPasteInterceptor {
  DesktopPasteInterceptor._();

  static Future<bool> Function()? onPaste;

  static Future<bool> tryHandlePaste() async {
    final handler = onPaste;
    if (handler == null) return false;
    return handler();
  }
}
