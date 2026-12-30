import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// API Key 安全存储封装（PRD 6.2）。
///
/// 原则：明文不落盘。数据库 `api_configs.api_key_ref` 只保存引用键
/// （如 `api_key:<id>`），真正密钥存系统安全存储：
/// macOS Keychain / Windows Credential Manager / Android Keystore / iOS Keychain。
class ApiKeyStore {
  ApiKeyStore._();

  /// Android 端开启 `resetOnError: true`：当系统更新 / 备份恢复 / 重装导致
  /// KeyStore 密钥失效并触发 `BadPaddingException / BAD_DECRYPT` 时自动重置，
  /// 避免整屏抛出 Java 堆栈。
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: true),
  );

  /// 初始化标记键（不敏感，仅用于验证安全存储可用性）。
  static const String _markerKey = 'store_init_marker';

  /// 平台级初始化：对 macOS Keychain / 各平台安全存储做一次可用性探测。
  ///
  /// 探测失败不抛出（不阻断启动），仅记录警告；读写路径本身不依赖本次
  /// 探测结果，Keychain 实际不可用时会由对应读写调用自然失败。
  static Future<void> initialize() async {
    try {
      await _storage.write(key: _markerKey, value: 'ok');
      final check = await _storage.read(key: _markerKey);
      if (check != 'ok') {
        debugPrint('ApiKeyStore: 安全存储初始化校验未通过');
      }
    } catch (e) {
      debugPrint('ApiKeyStore: 安全存储初始化不可用（$e），密钥读写将失败并提示用户');
    }
  }

  /// 生成引用键：`api_key:<id>`
  static String refKeyFor(int apiConfigId) => 'api_key:$apiConfigId';

  /// 生成唯一引用键（新建配置时使用）。
  ///
  /// 修复：旧实现由调用方传入 `now % 100000`（秒级取模），同一秒内保存
  /// 多个配置会得到相同 refKey 并互相覆盖 Keychain 中的密钥。新实现使用
  /// 微秒时间戳 + 随机数，保证同秒多配置互不冲突。
  static String generateRefKey() {
    final ms = DateTime.now().microsecondsSinceEpoch;
    final rand = Random().nextInt(0x7fffffff);
    return 'api_key:${ms}_$rand';
  }

  static bool _isDecryptCorruption(Object error) {
    final text = error.toString();
    return text.contains('BadPaddingException') ||
        text.contains('BAD_DECRYPT') ||
        text.contains('AEADBadTagException') ||
        text.contains('KeyStoreException');
  }

  /// 读取密钥；遇到 Android KeyStore 解密损坏（`BadPaddingException` 等）时
  /// 自动清理失效密文并返回 null，由上层提示用户重填 API Key，不再暴露原生堆栈。
  static Future<String?> read(String refKey) async {
    try {
      return await _storage.read(key: refKey);
    } on PlatformException catch (e) {
      if (_isDecryptCorruption(e)) {
        debugPrint('ApiKeyStore.read 检测到安全存储密文损坏，自动清理：$refKey');
        try {
          await _storage.delete(key: refKey);
        } catch (_) {
          try {
            await _storage.deleteAll();
          } catch (_) {}
        }
        return null;
      }
      rethrow;
    }
  }

  static Future<void> write(String refKey, String value) =>
      _storage.write(key: refKey, value: value);

  static Future<void> delete(String refKey) => _storage.delete(key: refKey);
}
