import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/constants.dart';
import '../../data/secure_storage/api_key_store.dart';
import '../../domain/models/api_config.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/message.dart';
import '../../domain/models/sync_cursor.dart';
import '../../domain/repositories/api_config_repository.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../../domain/repositories/message_repository.dart';
import '../../domain/repositories/settings_repository.dart';
import '../../domain/repositories/sync_cursor_repository.dart';
import '../local_server/lan_discovery.dart';
import 'sync_json.dart';
import 'sync_socket.dart';

/// 客户端同步引擎（PRD 第 7 章，v2 增强）。
///
/// - 电脑端（权威源，[isServerRole]=true）：只拉取手机端新消息并刷新本地缓存；
///   本地新消息通过 LocalServerService.finalizeLocalMessages 分配 server_id。
/// - 手机端（[isServerRole]=false）：
///   1. 通过 `sync_uuid` 双向同步会话元数据，避免两端本地自增 id 撞号；
///   2. 拉增量消息并按 `conversation_sync_uuid` 映射到本地会话；
///   3. 鉴权 WebSocket 实时推送 + 25s ping/pong 心跳保活 + 30s 轮询兜底；
///   4. 支持主地址（LAN）与备用地址（Tailscale / ZeroTier / 反代）自动故障切换；
///   5. 支持一键从电脑端导入已启用 API 服务商配置。
class SyncEngine {
  SyncEngine({
    required SettingsRepository settings,
    required MessageRepository messages,
    required ConversationRepository conversations,
    required SyncCursorRepository cursors,
    required this.isServerRole,
    ApiConfigRepository? apiConfigs,
    Future<void> Function(String refKey, String value)? writeApiKey,
    Future<List<DiscoveredLanServer>> Function()? discoverServers,
    void Function(ChatMessage message)? onRemoteMessage,
    void Function()? onRemoteConversations,
    void Function(bool connected)? onConnectionChanged,
    void Function(String host, int port, bool usingFallback)? onEndpointChanged,
    void Function(DateTime time)? onSynced,
    void Function(int count, String summary)? onConflict,
  })  : _settings = settings,
        _messages = messages,
        _conversations = conversations,
        _cursors = cursors,
        _apiConfigs = apiConfigs,
        _writeApiKey = writeApiKey,
        _discoverServers = discoverServers,
        _onRemoteMessage = onRemoteMessage,
        _onRemoteConversations = onRemoteConversations,
        _onConnectionChanged = onConnectionChanged,
        _onEndpointChanged = onEndpointChanged,
        _onSynced = onSynced,
        _onConflict = onConflict;

  final SettingsRepository _settings;
  final MessageRepository _messages;
  final ConversationRepository _conversations;
  final SyncCursorRepository _cursors;
  final ApiConfigRepository? _apiConfigs;
  final Future<void> Function(String refKey, String value)? _writeApiKey;
  final Future<List<DiscoveredLanServer>> Function()? _discoverServers;

  /// 电脑端（server 角色）：本地库即权威源
  final bool isServerRole;

  final void Function(ChatMessage message)? _onRemoteMessage;
  final void Function()? _onRemoteConversations;
  final void Function(bool connected)? _onConnectionChanged;
  final void Function(String host, int port, bool usingFallback)?
      _onEndpointChanged;
  final void Function(DateTime time)? _onSynced;
  final void Function(int count, String summary)? _onConflict;

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 30),
  ));

  SyncSocketConnection? _ws;
  Timer? _pollTimer;
  Timer? _reconnectTimer;
  Timer? _heartbeatTimer;
  Timer? _triggerTimer;
  bool _disposed = false;
  bool _syncing = false;
  bool _rediscovering = false;
  int _consecutiveFailures = 0;

  String _host = '';
  int _port = 0;
  String _altHost = '';
  int _altPort = 0;
  bool _usingFallback = false;
  String _serverDeviceId = '';
  String _deviceId = '';
  String _token = '';

  bool get isConnected => _ws?.isOpen ?? false;
  String get activeHost => _usingFallback && _altHost.isNotEmpty ? _altHost : _host;
  int get activePort =>
      _usingFallback && _altHost.isNotEmpty ? (_altPort > 0 ? _altPort : _port) : _port;
  bool get usingFallback => _usingFallback && _altHost.isNotEmpty;

  /// 读取持久化配置，若启用同步则启动引擎。
  Future<void> startIfEnabled() async {
    final enabled = await _settings.getValue(AppConstants.settingSyncEnabled);
    if (enabled != '1') {
      await _drain();
      return;
    }
    _host = await _settings.getValue(AppConstants.settingSyncHost) ?? '';
    _port = await _settings.getInt(AppConstants.settingSyncPort, 0);
    _altHost = (await _settings.getValue(AppConstants.settingSyncAltHost) ?? '').trim();
    _altPort = await _settings.getInt(AppConstants.settingSyncAltPort, 0);
    _serverDeviceId = await _settings.getValue(AppConstants.settingServerDeviceId) ?? '';
    _deviceId = await _settings.getValue('sync_device_id') ?? '';
    _token = await _settings.getValue(AppConstants.settingSyncToken) ?? '';
    _usingFallback = false;
    _consecutiveFailures = 0;
    if (_host.isEmpty || _port <= 0 || _deviceId.isEmpty) {
      await _drain();
      return;
    }
    _onEndpointChanged?.call(activeHost, activePort, usingFallback);
    await _startLoop();
  }

  /// 更新备用地址（如 Tailscale / ZeroTier / 反代地址）。
  Future<void> saveAltEndpoint({required String host, int? port}) async {
    _altHost = host.trim();
    _altPort = (port != null && port > 0) ? port : 0;
    await _settings.setValue(AppConstants.settingSyncAltHost, _altHost);
    await _settings.setValue(AppConstants.settingSyncAltPort, _altPort > 0 ? '$_altPort' : '');
    if (_altHost.isEmpty) {
      _usingFallback = false;
    }
    _onEndpointChanged?.call(activeHost, activePort, usingFallback);
  }

  Future<void> _startLoop() async {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 30), (_) => syncOnce());
    await syncOnce();
    _connectWs();
  }

  Future<void> _drain() async {
    _pollTimer?.cancel();
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    _triggerTimer?.cancel();
    await _ws?.close();
    _ws = null;
    _setConnected(false);
  }

  /// 事件驱动触发同步（300ms 防抖），用于本机消息落库或会话变更后立即推送，
  /// 无需等待 30 秒轮询周期。
  void triggerSoon() {
    if (_disposed || (_host.isEmpty && _altHost.isEmpty) || _deviceId.isEmpty) {
      return;
    }
    _triggerTimer?.cancel();
    _triggerTimer = Timer(const Duration(milliseconds: 300), () {
      if (!_disposed) unawaited(syncOnce());
    });
  }

  /// IP 漂移自动寻回：通过局域网 UDP 广播查找与已配对 `_serverDeviceId`
  /// 匹配的电脑端，自动更新 host/port 并切换回更快的局域网连接。
  Future<bool> tryRediscoverServer() async {
    if (_rediscovering || _serverDeviceId.isEmpty || _disposed) return false;
    _rediscovering = true;
    try {
      final discover = _discoverServers ?? discoverLanServers;
      final servers = await discover();
      final match = servers
          .where((s) => s.serverDeviceId == _serverDeviceId)
          .firstOrNull;
      if (match == null) return false;
      final changed = match.host != _host || match.port != _port || _usingFallback;
      if (!changed) return true;
      _host = match.host;
      _port = match.port;
      _usingFallback = false;
      _consecutiveFailures = 0;
      await _settings.setValue(AppConstants.settingSyncHost, _host);
      await _settings.setValue(AppConstants.settingSyncPort, '$_port');
      _onEndpointChanged?.call(activeHost, activePort, usingFallback);
      _connectWs();
      return true;
    } catch (_) {
      return false;
    } finally {
      _rediscovering = false;
    }
  }

  /// 停止引擎（解除连接与定时器）。
  Future<void> stop() async {
    _disposed = true;
    await _drain();
  }

  /// 尝试请求某个 POST 端点；主地址不可达且配置了备用地址时自动切换重试。
  Future<Response<Map<String, dynamic>>> _postWithFallback(
    String path,
    Map<String, Object?> data,
  ) async {
    final candidates = <(String host, int port, bool fallback)>[
      if (_usingFallback && _altHost.isNotEmpty)
        (_altHost, _altPort > 0 ? _altPort : _port, true),
      if (_host.isNotEmpty && _port > 0) (_host, _port, false),
      if (!_usingFallback && _altHost.isNotEmpty)
        (_altHost, _altPort > 0 ? _altPort : _port, true),
    ];
    DioException? lastErr;
    for (final c in candidates) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          'http://${c.$1}:${c.$2}$path',
          data: data,
        );
        if (_usingFallback != c.$3) {
          _usingFallback = c.$3;
          _onEndpointChanged?.call(activeHost, activePort, usingFallback);
        }
        return resp;
      } on DioException catch (e) {
        lastErr = e;
        // 若服务器返回了业务错误（如 401/429），不切换地址，直接抛出
        if (e.response != null) rethrow;
      }
    }
    if (lastErr != null) throw lastErr;
    throw StateError('未配置同步服务器地址');
  }

  // ---- 配对 ----

  /// 向服务器发起配对，成功后持久化连接配置并启动引擎。
  /// 返回 (success, message)。
  Future<(bool, String)> pair({
    required String host,
    required int port,
    required String pairCode,
    required String deviceName,
  }) async {
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        'http://$host:$port/v1/pair',
        data: {
          'device_name': deviceName,
          'device_type': 'client',
          'pair_code': pairCode,
        },
      );
      final data = resp.data;
      if (data == null || data['ok'] != true) {
        return (false, data?['message'] as String? ?? '配对失败');
      }
      final deviceId = data['device_id'] as String? ?? '';
      final token = data['device_token'] as String? ?? '';
      final serverDeviceId = data['server_device_id'] as String? ?? '';
      if (deviceId.isEmpty || token.isEmpty) return (false, '服务器返回数据不完整');

      await _settings.setValue(AppConstants.settingSyncHost, host);
      await _settings.setValue(AppConstants.settingSyncPort, '$port');
      await _settings.setValue('sync_device_id', deviceId);
      await _settings.setValue(AppConstants.settingSyncToken, token);
      await _settings.setValue(AppConstants.settingServerDeviceId, serverDeviceId);
      await _settings.setValue(AppConstants.settingSyncEnabled, '1');

      _host = host;
      _port = port;
      _altHost = (await _settings.getValue(AppConstants.settingSyncAltHost) ?? '').trim();
      _altPort = await _settings.getInt(AppConstants.settingSyncAltPort, 0);
      _serverDeviceId = serverDeviceId;
      _usingFallback = false;
      _consecutiveFailures = 0;
      _deviceId = deviceId;
      _token = token;
      _disposed = false;
      _onEndpointChanged?.call(activeHost, activePort, usingFallback);
      await _startLoop();
      return (true, '配对成功');
    } on DioException catch (e) {
      final data = e.response?.data;
      String? msg;
      if (data is Map) {
        msg = data['message'] as String?;
      }
      return (false, msg ?? '无法连接服务器：${e.message}');
    } catch (e) {
      return (false, '配对失败：$e');
    }
  }

  // ---- 一键导入电脑端 API 配置 ----

  /// 从电脑端拉取已启用的 API 配置并合并到本地（按 base_url + name 去重）。
  /// 返回 (ok, message, importedOrUpdatedCount)。
  Future<(bool, String, int)> importApiConfigsFromServer() async {
    final repo = _apiConfigs;
    if (repo == null) {
      return (false, '当前环境不支持导入 API 配置', 0);
    }
    if (_deviceId.isEmpty || _token.isEmpty) {
      return (false, '请先与电脑端完成配对', 0);
    }
    try {
      final resp = await _postWithFallback('/v1/config/export', {
        'device_id': _deviceId,
        'device_token': _token,
      });
      final data = resp.data;
      if (data == null || data['ok'] != true) {
        return (false, data?['message'] as String? ?? '获取配置失败', 0);
      }
      final raw = data['configs'];
      if (raw is! List || raw.isEmpty) {
        return (true, '电脑端暂无已启用的 API 配置', 0);
      }
      final existing = await repo.getAll();
      final now = DateTime.now().millisecondsSinceEpoch;
      var count = 0;
      for (final item in raw) {
        if (item is! Map) continue;
        final name = (item['name'] as String? ?? '').trim();
        final baseUrl = (item['base_url'] as String? ?? '').trim();
        final apiKey = (item['api_key'] as String? ?? '').trim();
        final modelIds = (item['model_ids'] is List)
            ? (item['model_ids'] as List).map((e) => '$e').where((e) => e.isNotEmpty).toList()
            : const <String>[];
        if (name.isEmpty || baseUrl.isEmpty) continue;

        final match = existing
            .where((e) =>
                e.baseUrl.toLowerCase() == baseUrl.toLowerCase() &&
                e.name.toLowerCase() == name.toLowerCase())
            .firstOrNull;
        if (match != null) {
          final mergedModels = {...match.modelIds, ...modelIds}.toList();
          if (apiKey.isNotEmpty && _writeApiKey != null && match.apiKeyRef.isNotEmpty) {
            await _writeApiKey(match.apiKeyRef, apiKey);
          }
          await repo.update(match.copyWith(
            modelIds: mergedModels,
            enabled: true,
            updatedAt: now,
          ));
        } else {
          final refKey = ApiKeyStore.generateRefKey();
          if (apiKey.isNotEmpty && _writeApiKey != null) {
            await _writeApiKey(refKey, apiKey);
          }
          await repo.insert(ApiConfig(
            name: name,
            baseUrl: baseUrl,
            apiKeyRef: refKey,
            modelIds: modelIds,
            enabled: true,
            favorite: item['favorite'] == true,
            createdAt: now,
            updatedAt: now,
          ));
        }
        count++;
      }
      return (true, '已从电脑同步 $count 项 API 配置', count);
    } on DioException catch (e) {
      final data = e.response?.data;
      final msg = data is Map ? data['message'] as String? : null;
      return (false, msg ?? '导入失败：${e.message}', 0);
    } catch (e) {
      return (false, '导入失败：$e', 0);
    }
  }

  // ---- 同步 ----

  /// 单轮同步：先同步会话元数据（避免 id 撞号），再上传待同步消息，最后增量拉取。
  Future<void> syncOnce() async {
    if (_syncing) return;
    _syncing = true;
    try {
      if (!isServerRole) {
        await _syncConversations();
        await _uploadPending();
      }
      await _pullIncremental();
    } finally {
      _syncing = false;
    }
  }

  /// 通过 `sync_uuid` 双向同步会话元数据。
  Future<void> _syncConversations() async {
    if (_host.isEmpty && _altHost.isEmpty) return;
    try {
      final allLocal = await _conversations.getAll();
      final payload = <Map<String, Object?>>[];
      for (final c in allLocal) {
        if (c.id == null) continue;
        final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
            ? c.syncUuid!
            : await _conversations.ensureSyncUuid(c.id!);
        payload.add(conversationToSyncJson(c.copyWith(syncUuid: uuid)));
      }
      final resp = await _postWithFallback('/v1/conversations', {
        'device_id': _deviceId,
        'device_token': _token,
        'since': 0,
        'conversations': payload,
      });
      final data = resp.data;
      if (data == null || data['ok'] != true) return;
      final raw = data['conversations'];
      if (raw is List && raw.isNotEmpty) {
        await _mergeConversations(
          raw.whereType<Map>().map((e) => e.cast<String, Object?>()).toList(),
        );
      }
    } on DioException {
      // 离线静默，等待下次轮询或前后台切换
    } catch (_) {
      // 忽略单次异常
    }
  }

  Future<void> _mergeConversations(List<Map<String, Object?>> rawList) async {
    var changed = false;
    for (final map in rawList) {
      final incoming = conversationFromSyncJson(map);
      final uuid = incoming.syncUuid;
      if (uuid == null || uuid.isEmpty) continue;
      final existing = await _conversations.findBySyncUuid(uuid);
      if (existing == null) {
        await _conversations.insert(incoming);
        changed = true;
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
        changed = true;
      }
    }
    if (changed) {
      _onRemoteConversations?.call();
    }
  }

  Future<void> _pullIncremental() async {
    if (_host.isEmpty && _altHost.isEmpty) return;
    final conversations = await _conversations.getAll();
    if (conversations.isEmpty) return;

    final cursors = <String, int>{};
    final cursorsByUuid = <String, int>{};
    for (final c in conversations) {
      final convId = c.id ?? 0;
      final cur = await _cursors.getCursor(_deviceId, convId);
      final val = cur?.lastSyncedMsgId ?? 0;
      cursors['$convId'] = val;
      final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
          ? c.syncUuid!
          : (c.id != null ? await _conversations.ensureSyncUuid(c.id!) : '');
      if (uuid.isNotEmpty) {
        cursorsByUuid[uuid] = val;
      }
    }

    try {
      final resp = await _postWithFallback('/v1/sync', {
        'device_id': _deviceId,
        'device_token': _token,
        'cursors': cursors,
        'cursors_by_uuid': cursorsByUuid,
      });
      final data = resp.data;
      if (data == null || data['ok'] != true) return;

      final rawConvs = data['conversations'];
      if (rawConvs is List && rawConvs.isNotEmpty) {
        await _mergeConversations(
          rawConvs.whereType<Map>().map((e) => e.cast<String, Object?>()).toList(),
        );
      }

      final rawMessages = data['messages'];
      if (rawMessages is List && rawMessages.isNotEmpty) {
        await _mergeRawMessages(
          rawMessages
              .whereType<Map>()
              .map((e) => e.cast<String, Object?>())
              .toList(),
        );
      }
      final syncedAt = DateTime.now();
      await _settings.setValue(
          AppConstants.settingSyncLastSyncAt, '${syncedAt.millisecondsSinceEpoch}');
      _consecutiveFailures = 0;
      _onSynced?.call(syncedAt);
      _setConnected(true);
    } on DioException {
      _handleConnectionFailure();
    } catch (_) {
      _handleConnectionFailure();
    }
  }

  void _handleConnectionFailure() {
    _setConnected(false);
    _consecutiveFailures += 1;
    if (_consecutiveFailures >= 2 && _serverDeviceId.isNotEmpty) {
      unawaited(tryRediscoverServer());
    }
  }

  Future<void> _uploadPending() async {
    if (_host.isEmpty && _altHost.isEmpty) return;
    final pending = await _messages.listPendingUpload(_deviceId);
    if (pending.isEmpty) return;

    final uuidCache = <int, String>{};
    final payload = <Map<String, Object?>>[];
    for (final m in pending) {
      final uuid = uuidCache[m.conversationId] ??
          await _conversations.ensureSyncUuid(m.conversationId);
      uuidCache[m.conversationId] = uuid;
      final json = toSyncJson(m, conversationSyncUuid: uuid)
        ..remove('server_id')
        ..remove('updated_at');
      payload.add(json);
    }

    try {
      final resp = await _postWithFallback('/v1/messages', {
        'device_id': _deviceId,
        'device_token': _token,
        'messages': payload,
      });
      final data = resp.data;
      if (data == null || data['ok'] != true) return;
      final assigned = data['assigned'];
      if (assigned is List) {
        for (final item in assigned) {
          if (item is! Map) continue;
          final clientTs = item['client_ts'] as int?;
          final serverId = item['server_id'] as int?;
          if (clientTs == null || serverId == null) continue;
          final local = pending.where((m) => m.createdAt == clientTs).firstOrNull;
          if (local == null || local.id == null) continue;
          final now = DateTime.now().millisecondsSinceEpoch;
          await _messages.update(
            local.copyWith(serverId: serverId, updatedAt: now),
          );
        }
      }
    } on DioException {
      // 离线：保留本地队列，下轮重试
    }
  }

  Future<void> _mergeRawMessages(List<Map<String, Object?>> rawList) async {
    final resolved = <ChatMessage>[];
    for (final map in rawList) {
      var msg = fromSyncJson(map);
      final convUuid = map['conversation_sync_uuid'] as String?;
      if (convUuid != null && convUuid.isNotEmpty) {
        var conv = await _conversations.findBySyncUuid(convUuid);
        if (conv == null) {
          final now = DateTime.now().millisecondsSinceEpoch;
          final newId = await _conversations.insert(Conversation(
            syncUuid: convUuid,
            title: AppConstants.defaultConversationTitle,
            updatedAt: msg.updatedAt ?? msg.createdAt,
            createdAt: msg.createdAt > 0 ? msg.createdAt : now,
          ));
          conv = await _conversations.getById(newId);
          _onRemoteConversations?.call();
        }
        if (conv?.id != null) {
          msg = msg.copyWith(conversationId: conv!.id!);
        }
      }
      resolved.add(msg);
    }
    await _mergeMessages(resolved);
  }

  /// 合并服务器增量消息到本地缓存（幂等：按 server_id 去重）。
  Future<void> _mergeMessages(List<ChatMessage> remote) async {
    final maxByConv = <int, int>{};
    var conflictCount = 0;
    for (final m in remote) {
      final existing = m.serverId == null ? null : await _messages.findByServerId(m.serverId!);
      if (existing != null) {
        final contentChanged = existing.content != m.content ||
            existing.contentType != m.contentType;
        // 服务器为权威源：保留本地自增 id，其余字段以服务器为准
        final merged = existing.copyWith(
          role: m.role,
          content: m.content,
          contentType: m.contentType,
          status: m.status,
          modelId: m.modelId,
          promptTokens: m.promptTokens,
          completionTokens: m.completionTokens,
          errorMessage: m.errorMessage,
          attachments: m.attachments,
          deviceId: m.deviceId,
          serverId: m.serverId,
          updatedAt: m.updatedAt,
        );
        await _messages.update(merged);
        if (contentChanged) conflictCount++;
      } else {
        await _messages.insert(m);
      }
      final conv = m.conversationId;
      final sid = m.serverId ?? 0;
      if (sid > (maxByConv[conv] ?? 0)) maxByConv[conv] = sid;
    }
    if (maxByConv.isNotEmpty) {
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final e in maxByConv.entries) {
        await _cursors.setCursor(SyncCursor(
          deviceId: _deviceId,
          conversationId: e.key,
          lastSyncedMsgId: e.value,
          updatedAt: now,
        ));
      }
    }
    if (conflictCount > 0) {
      _onConflict?.call(
          conflictCount, '检测到 $conflictCount 条消息内容冲突，已以服务器版本为准');
    }
    for (final m in remote) {
      _onRemoteMessage?.call(m);
    }
  }

  // ---- WebSocket ----

  Future<void> _connectWs() async {
    _reconnectTimer?.cancel();
    _heartbeatTimer?.cancel();
    if (_disposed || activeHost.isEmpty || activePort <= 0) return;
    try {
      final uri = Uri(
        scheme: 'ws',
        host: activeHost,
        port: activePort,
        path: '/v1/ws',
        queryParameters: {
          'device_id': _deviceId,
          'device_token': _token,
        },
      );
      final conn = await connectSyncSocket(uri.toString());
      if (_disposed) {
        await conn.close();
        return;
      }
      _ws = conn;
      _setConnected(true);
      _startHeartbeat(conn);
      conn.messages.listen(
        _handleWsMessage,
        onDone: () {
          if (identical(_ws, conn)) {
            _ws = null;
            _heartbeatTimer?.cancel();
          }
          _setConnected(false);
          _scheduleReconnect();
        },
        onError: (_) {
          if (identical(_ws, conn)) {
            _ws = null;
            _heartbeatTimer?.cancel();
          }
          _setConnected(false);
          _scheduleReconnect();
        },
        cancelOnError: true,
      );
    } catch (_) {
      _setConnected(false);
      _scheduleReconnect();
    }
  }

  void _startHeartbeat(SyncSocketConnection conn) {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_disposed || !identical(_ws, conn) || !conn.isOpen) {
        _heartbeatTimer?.cancel();
        return;
      }
      conn.send(jsonEncode({'type': 'ping'}));
    });
  }

  void _scheduleReconnect() {
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 10), () {
      if (!_disposed) _connectWs();
    });
  }

  void _handleWsMessage(Object? raw) {
    if (raw is! String) return;
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return;
      if (data['type'] == 'pong') return;
      if (data['type'] == 'conversation' && data['conversation'] is Map) {
        final rawConv = (data['conversation'] as Map).cast<String, Object?>();
        unawaited(_mergeConversations([rawConv]));
        return;
      }
      if (data['type'] == 'message') {
        final rawMsg = (data['message'] as Map).cast<String, Object?>();
        // 收到推送的单条消息：按 conversation_sync_uuid 映射后异步合并
        unawaited(_mergeRawMessages([rawMsg]));
      }
    } catch (_) {
      // 忽略畸形帧
    }
  }

  void _setConnected(bool connected) {
    _onConnectionChanged?.call(connected);
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull {
    final it = iterator;
    return it.moveNext() ? it.current : null;
  }
}
