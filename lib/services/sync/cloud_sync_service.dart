import 'dart:async';

import 'package:dio/dio.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../domain/models/conversation.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../../domain/repositories/message_repository.dart';
import '../../domain/repositories/settings_repository.dart';
import 'sync_json.dart';

/// Cloudflare Worker + D1 自动云同步服务。
///
/// 与局域网同步独立维护游标（`cloud_sync_*`），互不干扰；
/// 支持：
/// - `testConnection()` 验证 Worker 可达性；
/// - `syncOnce()` 双向增量同步会话元数据（含软删除 `deleted_at`）与消息；
/// - `triggerSoon()` 2 秒防抖自动触发（消息完成/会话修改/切回前台）。
class CloudSyncService {
  CloudSyncService({
    required SettingsRepository settings,
    required ConversationRepository conversations,
    required MessageRepository messages,
    Future<String?> Function(String key)? readToken,
    Future<void> Function(String key, String value)? writeToken,
    Dio? dio,
    void Function()? onRemoteConversations,
    void Function(int conversationId)? onRemoteMessage,
    void Function(bool syncing)? onSyncingChanged,
    void Function(DateTime time)? onSynced,
    void Function(String? error)? onError,
  })  : _settings = settings,
        _conversations = conversations,
        _messages = messages,
        _readToken = readToken,
        _writeToken = writeToken,
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 25),
            )),
        _onRemoteConversations = onRemoteConversations,
        _onRemoteMessage = onRemoteMessage,
        _onSyncingChanged = onSyncingChanged,
        _onSynced = onSynced,
        _onError = onError;

  final SettingsRepository _settings;
  final ConversationRepository _conversations;
  final MessageRepository _messages;
  final Future<String?> Function(String key)? _readToken;
  final Future<void> Function(String key, String value)? _writeToken;
  final Dio _dio;

  final void Function()? _onRemoteConversations;
  final void Function(int conversationId)? _onRemoteMessage;
  final void Function(bool syncing)? _onSyncingChanged;
  final void Function(DateTime time)? _onSynced;
  final void Function(String? error)? _onError;

  Timer? _debounceTimer;
  Timer? _pollTimer;
  bool _syncing = false;
  bool _disposed = false;

  Future<String> _getOrCreateDeviceId() async {
    final existing = await _settings.getValue(AppConstants.settingLocalDeviceId);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = const Uuid().v4();
    await _settings.setValue(AppConstants.settingLocalDeviceId, id);
    return id;
  }

  Future<String> _getToken() async {
    if (_readToken != null) {
      final secure = await _readToken(AppConstants.settingCloudSyncTokenRef);
      if (secure != null && secure.isNotEmpty) return secure;
    }
    return (await _settings.getValue(AppConstants.settingCloudSyncTokenRef)) ?? '';
  }

  Future<void> saveConfig({
    required bool enabled,
    required String url,
    required String token,
  }) async {
    final normalizedUrl = _normalizeUrl(url);
    await _settings.setValue(
        AppConstants.settingCloudSyncEnabled, enabled ? '1' : '0');
    await _settings.setValue(AppConstants.settingCloudSyncUrl, normalizedUrl);
    if (token.isNotEmpty) {
      if (_writeToken != null) {
        await _writeToken(AppConstants.settingCloudSyncTokenRef, token);
      } else {
        await _settings.setValue(AppConstants.settingCloudSyncTokenRef, token);
      }
    }
    if (enabled) {
      startAutoLoop();
    } else {
      stopAutoLoop();
    }
  }

  static String _normalizeUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  void startAutoLoop() {
    _disposed = false;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      unawaited(syncOnce());
    });
  }

  void stopAutoLoop() {
    _debounceTimer?.cancel();
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  void dispose() {
    _disposed = true;
    stopAutoLoop();
  }

  /// 2 秒防抖自动触发云同步（仅在启用时执行）。
  void triggerSoon() {
    if (_disposed) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(seconds: 2), () {
      if (!_disposed) unawaited(syncOnce());
    });
  }

  /// 测试 Worker 连通性（GET /health）。
  Future<(bool, String)> testConnection({required String url}) async {
    final base = _normalizeUrl(url);
    if (base.isEmpty || (!base.startsWith('http://') && !base.startsWith('https://'))) {
      return (false, '请填写完整的 Worker 地址（以 https:// 开头）');
    }
    try {
      final resp = await _dio.get<Map<String, dynamic>>('$base/health');
      final data = resp.data;
      if (resp.statusCode == 200 && data?['service'] == 'talkroom_cloud_sync') {
        return (true, '连接成功，Cloudflare Worker 运行正常');
      }
      return (false, '返回异常：状态码 ${resp.statusCode}');
    } on DioException catch (e) {
      return (false, '连接失败：${e.message}');
    } catch (e) {
      return (false, '连接失败：$e');
    }
  }

  /// 执行一轮双向增量同步。返回 `(ok, message)`。
  Future<(bool, String)> syncOnce({bool force = false}) async {
    if (_syncing) return (true, '同步正在进行中');
    final enabled = await _settings.getValue(AppConstants.settingCloudSyncEnabled);
    if (!force && enabled != '1') return (false, '云同步未启用');

    final baseUrl = _normalizeUrl(
        (await _settings.getValue(AppConstants.settingCloudSyncUrl)) ?? '');
    final token = await _getToken();
    if (baseUrl.isEmpty || token.isEmpty) {
      return (false, '请先配置 Worker 地址和 SYNC_TOKEN');
    }

    _syncing = true;
    _onSyncingChanged?.call(true);
    try {
      final deviceId = await _getOrCreateDeviceId();
      final lastConvAt =
          await _settings.getInt(AppConstants.settingCloudSyncLastConvAt, 0);
      final lastMsgId =
          await _settings.getInt(AppConstants.settingCloudSyncLastMsgId, 0);
      final lastPushAt =
          await _settings.getInt(AppConstants.settingCloudSyncLastPushAt, 0);

      // 1. 收集本地待推送会话（含软删除）
      final convsToPush = await _conversations.listUpdatedAfter(lastConvAt);
      final convPayload = <Map<String, Object?>>[];
      for (final c in convsToPush) {
        if (c.id == null) continue;
        final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
            ? c.syncUuid!
            : await _conversations.ensureSyncUuid(c.id!);
        convPayload.add(conversationToSyncJson(c.copyWith(syncUuid: uuid)));
      }

      // 2. 收集本地待推送消息（以 createdAt/updatedAt > lastPushAt 为准）
      final allActiveConvs = await _conversations.getAll();
      final msgPayload = <Map<String, Object?>>[];
      var maxLocalMsgTs = lastPushAt;
      for (final c in allActiveConvs) {
        if (c.id == null) continue;
        final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
            ? c.syncUuid!
            : await _conversations.ensureSyncUuid(c.id!);
        final list = await _messages.listByConversation(c.id!);
        for (final m in list) {
          if (m.status == 'streaming') continue;
          final ts = m.updatedAt ?? m.createdAt;
          if (ts <= lastPushAt) continue;
          if (ts > maxLocalMsgTs) maxLocalMsgTs = ts;
          final itemDeviceId =
              (m.deviceId != null && m.deviceId!.isNotEmpty) ? m.deviceId! : deviceId;
          msgPayload.add(
            toSyncJson(
              m.copyWith(deviceId: itemDeviceId, updatedAt: ts),
              conversationSyncUuid: uuid,
            )..remove('server_id'),
          );
        }
      }

      // 3. 调用 Worker /v1/cloud/sync
      final resp = await _dio.post<Map<String, dynamic>>(
        '$baseUrl/v1/cloud/sync',
        data: {
          'conversations_since': lastConvAt,
          'messages_since': lastMsgId,
          'conversations': convPayload,
          'messages': msgPayload,
        },
        options: Options(
          headers: {'Authorization': 'Bearer $token'},
        ),
      );

      final data = resp.data;
      if (data == null || data['ok'] != true) {
        final msg = data?['message'] as String? ?? '云同步返回异常';
        _onError?.call(msg);
        return (false, msg);
      }

      // 4. 合并远端会话
      var newMaxConvAt = lastConvAt;
      var convChanged = false;
      final rawConvs = data['conversations'];
      if (rawConvs is List) {
        for (final raw in rawConvs) {
          if (raw is! Map) continue;
          final incoming = conversationFromSyncJson(raw.cast<String, Object?>());
          final uuid = incoming.syncUuid;
          if (uuid == null || uuid.isEmpty) continue;
          if (incoming.updatedAt > newMaxConvAt) newMaxConvAt = incoming.updatedAt;
          final existing = await _conversations.findBySyncUuid(uuid);
          if (existing == null) {
            await _conversations.insert(incoming);
            convChanged = true;
          } else if (incoming.updatedAt > existing.updatedAt) {
            await _conversations.update(existing.copyWith(
              deletedAt: incoming.deletedAt,
              clearDeletedAt: incoming.deletedAt == null,
              title: incoming.title,
              modelId: incoming.modelId,
              systemPrompt: incoming.systemPrompt,
              temperature: incoming.temperature,
              maxTokens: incoming.maxTokens,
              topP: incoming.topP,
              frequencyPenalty: incoming.frequencyPenalty,
              presencePenalty: incoming.presencePenalty,
              pinned: incoming.pinned,
              archived: incoming.archived,
              lastMessage: incoming.lastMessage,
              updatedAt: incoming.updatedAt,
            ));
            convChanged = true;
          }
        }
      }
      if (convChanged) _onRemoteConversations?.call();

      // 5. 合并远端消息（按 (device_id, created_at) 幂等去重）
      var newMaxMsgId = lastMsgId;
      final touchedConvIds = <int>{};
      final rawMsgs = data['messages'];
      if (rawMsgs is List) {
        for (final raw in rawMsgs) {
          if (raw is! Map) continue;
          final map = raw.cast<String, Object?>();
          final sid = (map['server_id'] as num?)?.toInt() ?? 0;
          if (sid > newMaxMsgId) newMaxMsgId = sid;

          final msgDeviceId = map['device_id'] as String? ?? '';
          final createdAt = (map['created_at'] as num?)?.toInt() ?? 0;
          if (msgDeviceId.isEmpty || createdAt <= 0) continue;

          // 按 (device_id, created_at) 幂等跳过已存在的消息
          final dup =
              await _messages.existsByDeviceAndClientTs(msgDeviceId, createdAt);
          if (dup) continue;

          final convUuid = map['conversation_sync_uuid'] as String?;
          if (convUuid == null || convUuid.isEmpty) continue;
          var conv = await _conversations.findBySyncUuid(convUuid);
          if (conv == null) {
            final newId = await _conversations.insert(Conversation(
              syncUuid: convUuid,
              title: AppConstants.defaultConversationTitle,
              updatedAt: createdAt,
              createdAt: createdAt,
            ));
            conv = await _conversations.getById(newId);
            _onRemoteConversations?.call();
          }
          if (conv?.id == null) continue;

          final msg = fromSyncJson(map).copyWith(
            conversationId: conv!.id!,
            serverId: null, // 不覆盖局域网同步使用的 server_id
          );
          await _messages.insert(msg);
          touchedConvIds.add(conv.id!);
        }
      }
      for (final cid in touchedConvIds) {
        _onRemoteMessage?.call(cid);
      }

      // 6. 持久化游标
      final syncedAt = DateTime.now();
      await _settings.setValue(
          AppConstants.settingCloudSyncLastConvAt, '$newMaxConvAt');
      await _settings.setValue(
          AppConstants.settingCloudSyncLastMsgId, '$newMaxMsgId');
      await _settings.setValue(
          AppConstants.settingCloudSyncLastPushAt, '$maxLocalMsgTs');
      await _settings.setValue(
          AppConstants.settingCloudSyncLastAt, '${syncedAt.millisecondsSinceEpoch}');
      _onSynced?.call(syncedAt);
      _onError?.call(null);
      return (true, '云同步完成');
    } on DioException catch (e) {
      final data = e.response?.data;
      final msg = data is Map
          ? (data['message'] as String? ?? '云同步失败：${e.message}')
          : '云同步失败：${e.message}';
      _onError?.call(msg);
      return (false, msg);
    } catch (e) {
      final msg = '云同步失败：$e';
      _onError?.call(msg);
      return (false, msg);
    } finally {
      _syncing = false;
      _onSyncingChanged?.call(false);
    }
  }
}
