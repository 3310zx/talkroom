import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'platform.dart';

/// Android 系统分享接收服务（处理其他 App「分享 → Talkroom」传入的文本/图片/PDF）。
class AndroidSharePayload {
  const AndroidSharePayload.text(this.text)
      : path = null,
        kind = 'text';

  const AndroidSharePayload.file(this.path)
      : text = null,
        kind = 'file';

  final String kind;
  final String? text;
  final String? path;

  static AndroidSharePayload? fromMap(Map<Object?, Object?>? map) {
    if (map == null) return null;
    final kind = map['kind'];
    if (kind == 'text' && map['text'] is String) {
      final t = (map['text'] as String).trim();
      if (t.isNotEmpty) return AndroidSharePayload.text(t);
    }
    if (kind == 'file' && map['path'] is String) {
      final p = (map['path'] as String).trim();
      if (p.isNotEmpty) return AndroidSharePayload.file(p);
    }
    return null;
  }
}

class AndroidShareService {
  AndroidShareService._();

  static const MethodChannel channel = MethodChannel('talkroom/share_intent');

  static ValueChanged<AndroidSharePayload>? _handler;
  static bool _initialized = false;

  static void registerHandler(ValueChanged<AndroidSharePayload> handler) {
    if (!AppPlatform.isAndroid) return;
    _handler = handler;
    if (!_initialized) {
      _initialized = true;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'onShareReceived') {
          final payload = AndroidSharePayload.fromMap(
            call.arguments as Map<Object?, Object?>?,
          );
          if (payload != null) {
            _handler?.call(payload);
          }
        }
      });
    }
    consumeInitialShare();
  }

  static void unregisterHandler(ValueChanged<AndroidSharePayload> handler) {
    if (identical(_handler, handler)) {
      _handler = null;
    }
  }

  static Future<void> consumeInitialShare() async {
    if (!AppPlatform.isAndroid) return;
    try {
      final raw = await channel
          .invokeMethod<Map<Object?, Object?>>('consumeInitialShare');
      final payload = AndroidSharePayload.fromMap(raw);
      if (payload != null) {
        _handler?.call(payload);
      }
    } catch (_) {}
  }

  @visibleForTesting
  static void resetForTesting() {
    _initialized = false;
    _handler = null;
  }
}
