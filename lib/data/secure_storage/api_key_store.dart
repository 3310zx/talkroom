import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

/// API Key 安全存储封装（PRD 6.2）。
///
/// 原则：明文不落盘数据库。数据库 `api_configs.api_key_ref` 只保存引用键
/// （如 `api_key:<id>`），真正密钥优先存系统安全存储：
/// macOS Keychain / Windows Credential Manager / Android Keystore / iOS Keychain。
///
/// macOS ad-hoc 签名兜底：未公证 / 无 Apple Developer Team ID 的本地构建在
/// App Sandbox 下调用 Keychain 可能触发 `OSStatus -34018 (errSecMissingEntitlement)`，
/// 此时自动降级至应用沙盒私有目录 `ApplicationSupport/.talkroom_keystore.dat`
/// （仅当前用户可读 `0600`），确保 macOS 保存与读取密钥始终可用。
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

  /// 当前会话是否已探测到 macOS Keychain 不可用（如 ad-hoc 签名 -34018）。
  static bool _useMacosSandboxFallback = false;

  static bool get _isMacosNative =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  /// 平台级初始化：对 macOS Keychain / 各平台安全存储做一次可用性探测。
  static Future<void> initialize() async {
    try {
      await _storage.write(key: _markerKey, value: 'ok');
      final check = await _storage.read(key: _markerKey);
      if (check != 'ok') {
        debugPrint('ApiKeyStore: 安全存储初始化校验未通过');
      }
    } catch (e) {
      if (_isMacosNative && _isMacosKeychainEntitlementError(e)) {
        _useMacosSandboxFallback = true;
        debugPrint('ApiKeyStore: macOS Keychain 无签名组权限（-34018），已切换至沙盒私有密钥存储');
      } else {
        debugPrint('ApiKeyStore: 安全存储初始化不可用（$e），密钥读写将失败并提示用户');
      }
    }
  }

  /// 生成引用键：`api_key:<id>`
  static String refKeyFor(int apiConfigId) => 'api_key:$apiConfigId';

  /// 生成唯一引用键（新建配置时使用）。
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

  static bool _isMacosKeychainEntitlementError(Object error) {
    final text = error.toString();
    return text.contains('-34018') ||
        text.contains('errSecMissingEntitlement') ||
        text.contains('A required entitlement isn\'t present') ||
        text.contains('Keychain');
  }

  static Future<File?> _macosFallbackFile() async {
    if (!_isMacosNative) return null;
    final dir = await getApplicationSupportDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/.talkroom_keystore.dat');
  }

  static Future<Map<String, String>> _readFallbackMap() async {
    try {
      final file = await _macosFallbackFile();
      if (file == null || !await file.exists()) return {};
      final raw = (await file.readAsString()).trim();
      if (raw.isEmpty) return {};
      final decodedBytes = base64Decode(raw);
      final map = jsonDecode(utf8.decode(decodedBytes));
      if (map is! Map) return {};
      return map.map((k, v) => MapEntry(k.toString(), v.toString()));
    } catch (_) {
      return {};
    }
  }

  static Future<void> _writeFallbackMap(Map<String, String> map) async {
    final file = await _macosFallbackFile();
    if (file == null) return;
    final encoded = base64Encode(utf8.encode(jsonEncode(map)));
    await file.writeAsString(encoded, flush: true);
    try {
      await Process.run('chmod', ['600', file.path]);
    } catch (_) {}
  }

  /// 读取密钥；遇到 Android KeyStore 解密损坏（`BadPaddingException` 等）时
  /// 自动清理失效密文并返回 null；macOS ad-hoc 签名 Keychain 不可用时自动读取沙盒兜底文件。
  static Future<String?> read(String refKey) async {
    if (_useMacosSandboxFallback) {
      final map = await _readFallbackMap();
      return map[refKey];
    }
    try {
      final value = await _storage.read(key: refKey);
      if (value != null) return value;
      if (_isMacosNative) {
        final fallback = await _readFallbackMap();
        return fallback[refKey];
      }
      return null;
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
      if (_isMacosNative && _isMacosKeychainEntitlementError(e)) {
        _useMacosSandboxFallback = true;
        final map = await _readFallbackMap();
        return map[refKey];
      }
      rethrow;
    }
  }

  static Future<void> write(String refKey, String value) async {
    if (_useMacosSandboxFallback) {
      final map = await _readFallbackMap();
      map[refKey] = value;
      await _writeFallbackMap(map);
      return;
    }
    try {
      await _storage.write(key: refKey, value: value);
    } on PlatformException catch (e) {
      if (_isMacosNative && _isMacosKeychainEntitlementError(e)) {
        _useMacosSandboxFallback = true;
        final map = await _readFallbackMap();
        map[refKey] = value;
        await _writeFallbackMap(map);
        return;
      }
      rethrow;
    }
  }

  static Future<void> delete(String refKey) async {
    if (_isMacosNative) {
      try {
        final map = await _readFallbackMap();
        if (map.remove(refKey) != null) {
          await _writeFallbackMap(map);
        }
      } catch (_) {}
    }
    if (_useMacosSandboxFallback) return;
    try {
      await _storage.delete(key: refKey);
    } on PlatformException catch (e) {
      if (_isMacosNative && _isMacosKeychainEntitlementError(e)) {
        _useMacosSandboxFallback = true;
        return;
      }
      rethrow;
    }
  }
}
