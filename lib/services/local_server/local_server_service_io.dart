import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/message.dart';
import '../../domain/models/sync_cursor.dart';
import '../../domain/models/sync_device.dart';
import '../../domain/repositories/api_config_repository.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../../domain/repositories/device_repository.dart';
import '../../domain/repositories/message_repository.dart';
import '../../domain/repositories/settings_repository.dart';
import '../../domain/repositories/sync_cursor_repository.dart';
import '../sync/sync_json.dart';
import 'lan_discovery.dart';
import 'pair_guard.dart';
import 'sync_conflict.dart';

/// 局域网本地服务器（PRD 第 7 章，电脑端权威源）。
///
/// 提供：
/// - GET  /health           健康检查
/// - GET  /v1/info          服务器信息（局域网 IP / server device id / 配对状态）
/// - POST /v1/pair          设备配对（6 位配对码 + 防猜锁定，成功加入白名单）
/// - POST /v1/conversations 会话元数据双向增量同步（基于 sync_uuid）
/// - POST /v1/sync          增量同步（会话元数据 + 基于 server_id 游标的消息）
/// - POST /v1/messages      手机端批量上传新消息（服务端裁决冲突并分配 server_id）
/// - POST /v1/config/export 导出已启用 API 配置（需已配对鉴权，供手机一键导入）
/// - WS   /v1/ws            鉴权后的实时推送通道（支持 ping/pong 心跳）
class LocalServerService {
  LocalServerService({
    required SettingsRepository settings,
    required DeviceRepository devices,
    required MessageRepository messages,
    required SyncCursorRepository cursors,
    ConversationRepository? conversations,
    ApiConfigRepository? apiConfigs,
    Future<String?> Function(String refKey)? readApiKey,
    void Function(ChatMessage message)? onMessagePersisted,
    void Function(int clientCount)? onWsClientsChanged,
  })  : _settings = settings,
        _devices = devices,
        _messages = messages,
        _cursors = cursors,
        _conversations = conversations,
        _apiConfigs = apiConfigs,
        _readApiKey = readApiKey,
        _onMessagePersisted = onMessagePersisted,
        _onWsClientsChanged = onWsClientsChanged;

  final SettingsRepository _settings;
  final DeviceRepository _devices;
  final MessageRepository _messages;
  final SyncCursorRepository _cursors;
  final ConversationRepository? _conversations;
  final ApiConfigRepository? _apiConfigs;
  final Future<String?> Function(String refKey)? _readApiKey;
  final void Function(ChatMessage message)? _onMessagePersisted;
  final void Function(int clientCount)? _onWsClientsChanged;

  HttpServer? _httpServer;
  RawDatagramSocket? _discoverySocket;
  final _wsClients = <WebSocket>{};
  final _pairGuard = PairGuard();
  bool _stopping = false;
  Timer? _finalizeTimer;
  Timer? _notifyFinalizeTimer;

  /// 防重入：正在启动过程中再次调用 start() 时复用同一 Future，
  /// 避免并发启动对同一 (0.0.0.0, port) 重复 bind 触发
  /// SocketException: shared flag to bind() needs to be 'true'。
  Future<void>? _startFuture;

  /// 电脑端（权威源）设备 id；首次调用时生成并持久化。
  Future<String> getOrCreateServerDeviceId() async {
    final existing = await _settings.getValue(AppConstants.settingServerDeviceId);
    if (existing != null && existing.isNotEmpty) return existing;
    final id = const Uuid().v4();
    await _settings.setValue(AppConstants.settingServerDeviceId, id);
    return id;
  }

  /// 生成/重新生成一次性 6 位配对码（同时清空防猜状态）。
  Future<String> ensurePairCode() async {
    final code = PairGuard.generateCode();
    await _settings.setValue(AppConstants.settingServerPairCode, code);
    await _settings.setValue(AppConstants.settingServerPairFailCount, '0');
    await _settings.setValue(AppConstants.settingServerPairLockUntil, '0');
    _pairGuard.reset();
    return code;
  }

  Future<String?> getPairCode() =>
      _settings.getValue(AppConstants.settingServerPairCode);

  Future<Map<String, Object?>> pairInfo() async {
    final code = await getPairCode();
    final failCount =
        await _settings.getInt(AppConstants.settingServerPairFailCount, 0);
    final lockUntil =
        await _settings.getInt(AppConstants.settingServerPairLockUntil, 0);
    final guard = PairGuard(failCount: failCount, lockUntil: lockUntil);
    final locked = guard.isLocked;
    return {
      'server_device_id': await getOrCreateServerDeviceId(),
      'pair_code_set': code != null && code.isNotEmpty,
      'pair_locked': locked,
      'pair_remaining_lock_ms': locked ? guard.remainingLockMs : 0,
      'paired_devices': (await _devices.listTrusted()).length,
    };
  }

  /// 端口探测：从 [startPort] 开始尝试绑定，找到空闲端口返回。
  Future<int> probePort({
    int startPort = AppConstants.defaultServerPort,
    int maxAttempts = AppConstants.maxPortProbeAttempts,
  }) async {
    for (var i = 0; i < maxAttempts; i++) {
      final port = startPort + i;
      final ok = await _isPortAvailable(port);
      if (ok) return port;
    }
    throw StateError('端口 $startPort~${startPort + maxAttempts - 1} 均被占用，无法启动本地服务器。');
  }

  Future<bool> _isPortAvailable(int port) async {
    ServerSocket? socket;
    try {
      socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      return true;
    } on SocketException {
      return false;
    } finally {
      await socket?.close();
    }
  }

  /// 获取本机局域网 IPv4 地址列表（用于展示，供客户端连接）。
  Future<List<String>> getLanIpv4Addresses() async {
    final result = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLinkLocal: false,
      );
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          final ip = addr.address;
          if (ip == '127.0.0.1' || ip.startsWith('169.254.')) continue;
          result.add(ip);
        }
      }
    } on SocketException {
      // 某些平台无权限枚举网卡时返回空列表，调用方需提示用户。
    }
    return result.toSet().toList();
  }

  bool get isRunning => _httpServer != null;

  int get port => _httpServer?.port ?? 0;

  int get connectedClientCount => _wsClients.length;

  /// 启动服务器（HTTP + WebSocket 同一端口）。
  ///
  /// 幂等：已运行或正在启动中时直接复用，不重复 bind；
  /// 从根源避免「应用启动自动拉起」与「页面手动启动」并发时
  /// 对同一 (0.0.0.0, 8787) 重复监听触发 SocketException。
  Future<void> start({int port = AppConstants.defaultServerPort}) {
    if (isRunning) return Future<void>.value();
    return _startFuture ??= _doStart(port).whenComplete(() => _startFuture = null);
  }

  Future<void> _doStart(int port) async {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    if (_stopping) {
      // start 与 stop 并发：本次 bind 期间已被要求停止，直接关闭避免悬挂服务器。
      await server.close(force: true);
      return;
    }
    _httpServer = server;
    _stopping = false;
    server.listen(_onRequest);
    await getOrCreateServerDeviceId();
    unawaited(_startDiscoveryResponder());
    // 同步周期兜底：电脑端新消息落库后由本定时器固化 server_id 并广播，
    // 保证不依赖 UI 操作也能被手机端增量拉取 / 实时推送。
    _finalizeTimer?.cancel();
    _finalizeTimer = Timer.periodic(
      const Duration(seconds: AppConstants.serverFinalizeIntervalSeconds),
      (_) async {
        try {
          await finalizeLocalMessages();
        } catch (_) {
          // 单次固化失败不影响服务器运行，下个周期重试
        }
      },
    );
  }

  Future<void> _startDiscoveryResponder() async {
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        talkroomDiscoveryPort,
        reuseAddress: true,
      );
      _discoverySocket = sock;
      sock.listen((event) async {
        if (event != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null) return;
        try {
          final text = utf8.decode(dg.data).trim();
          if (text != talkroomDiscoverProbe) return;
          final reply = jsonEncode({
            'service': 'llm_chat_local_server',
            'protocol_version': 2,
            'port': port,
            'server_device_id': await getOrCreateServerDeviceId(),
          });
          sock.send(utf8.encode(reply), dg.address, dg.port);
        } catch (_) {
          // 忽略异常探测包
        }
      });
    } catch (_) {
      // UDP 发现端口被占用或沙箱禁止时不影响 HTTP/WS 服务运行
    }
  }

  Future<void> stop() async {
    _stopping = true;
    _finalizeTimer?.cancel();
    _finalizeTimer = null;
    _notifyFinalizeTimer?.cancel();
    _notifyFinalizeTimer = null;
    _discoverySocket?.close();
    _discoverySocket = null;
    for (final ws in List<WebSocket>.from(_wsClients)) {
      await ws.close(WebSocketStatus.normalClosure);
    }
    _wsClients.clear();
    await _httpServer?.close(force: true);
    _httpServer = null;
  }

  Future<void> _onRequest(HttpRequest req) async {
    // WebSocket 通道先行接管（v2：强制校验 device_id + device_token）
    if (req.uri.path == '/v1/ws' && req.method == 'GET') {
      final deviceId = req.uri.queryParameters['device_id'] ??
          req.headers.value('x-device-id');
      final token = req.uri.queryParameters['device_token'] ??
          req.headers.value('x-device-token');
      final device = await _authenticateCredentials(deviceId, token);
      if (device == null) {
        req.response.statusCode = HttpStatus.unauthorized;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': 'unauthorized', 'message': 'WebSocket 未授权，请重新配对'}));
        await req.response.close();
        return;
      }
      await _devices.touch(device.deviceId, DateTime.now().millisecondsSinceEpoch);
      try {
        final ws = await WebSocketTransformer.upgrade(req);
        _registerWs(ws);
      } catch (_) {
        // 升级失败直接关闭即可
      }
      return;
    }

    final headers = <String, String>{};
    req.headers.forEach((k, v) => headers[k] = v.join(','));

    try {
      // shelf 的 Request 要求绝对 URI，而 dart:io HttpRequest.uri 是相对路径
      // （如 /health），需基于 Host 头拼成绝对地址，否则所有请求都会抛
      // "Invalid argument (requestedUri): must be an absolute URL"。
      final rawHost = req.headers.value(HttpHeaders.hostHeader) ?? 'localhost';
      final absoluteUri = Uri.parse('http://$rawHost${req.uri}');
      final shelfReq = Request(
        req.method,
        absoluteUri,
        body: req,
        headers: headers,
      );
      final res = await _handler(shelfReq);
      req.response.statusCode = res.statusCode;
      res.headers.forEach((k, v) {
        req.response.headers.set(k, v);
      });
      req.response.write(await res.readAsString());
      await req.response.close();
    } catch (e) {
      if (!_stopping) {
        req.response.statusCode = HttpStatus.internalServerError;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({'error': 'internal_error', 'detail': '$e'}));
        await req.response.close();
      }
    }
  }

  late final _handler = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(_router.call);

  late final Router _router = Router()
    ..get('/health', _healthHandler)
    ..get('/v1/info', _infoHandler)
    ..post('/v1/pair', _pairHandler)
    ..post('/v1/conversations', _conversationsHandler)
    ..post('/v1/sync', _syncHandler)
    ..post('/v1/messages', _messagesHandler)
    ..post('/v1/config/export', _configExportHandler);

  Response _healthHandler(Request request) {
    return Response.ok(
      '{"status":"ok","service":"llm_chat_local_server"}',
      headers: {'content-type': 'application/json'},
    );
  }

  Future<Response> _infoHandler(Request request) async {
    final info = await pairInfo();
    final ips = await getLanIpv4Addresses();
    return _jsonResponse({
      'status': 'ok',
      'service': 'llm_chat_local_server',
      'protocol_version': 2,
      'connected_clients': _wsClients.length,
      'lan_ips': ips,
      ...info,
    });
  }

  // ---- 配对 ----

  Future<Response> _pairHandler(Request request) async {
    final body = await _readJson(request);
    if (body == null) return _error('bad_request', 'JSON 解析失败', 400);

    final code = await getPairCode();
    final failCount = await _settings.getInt(AppConstants.settingServerPairFailCount, 0);
    final lockUntil = await _settings.getInt(AppConstants.settingServerPairLockUntil, 0);
    final guard = PairGuard(failCount: failCount, lockUntil: lockUntil);
    final result = guard.check(expectedCode: code, input: body['pair_code'] as String? ?? '');
    // 持久化防猜状态
    await _settings.setValue(AppConstants.settingServerPairFailCount, '${guard.failCount}');
    await _settings.setValue(AppConstants.settingServerPairLockUntil, '${guard.lockUntil}');

    if (result == PairCheckResult.locked) {
      return _error('pair_locked', '尝试次数过多，配对码已锁定，请 10 分钟后重试或重新生成配对码。', 429);
    }
    if (result != PairCheckResult.ok) {
      final remaining = guard.isLocked
          ? guard.remainingLockMs
          : AppConstants.pairMaxFailures - guard.failCount;
      return _error('pair_invalid', '配对码错误，剩余 $remaining 次机会。', 401);
    }

    // 配对成功：一次性配对码即失效
    await _settings.setValue(AppConstants.settingServerPairCode, '');

    final deviceName = (body['device_name'] as String? ?? '手机').trim();
    final deviceType = body['device_type'] as String? ?? 'client';
    final now = DateTime.now().millisecondsSinceEpoch;
    final device = SyncDevice(
      deviceId: const Uuid().v4(),
      deviceName: deviceName.isEmpty ? '手机' : deviceName,
      deviceType: deviceType == 'server' ? 'server' : 'client',
      token: const Uuid().v4().replaceAll('-', ''),
      isTrusted: true,
      lastSeenAt: now,
      createdAt: now,
    );
    await _devices.insert(device);
    return _jsonResponse({
      'ok': true,
      'device_id': device.deviceId,
      'device_token': device.token,
      'server_device_id': await getOrCreateServerDeviceId(),
    });
  }

  // ---- 会话元数据同步（v2：sync_uuid） ----

  Future<Response> _conversationsHandler(Request request) async {
    final body = await _readJson(request);
    if (body == null) return _error('bad_request', 'JSON 解析失败', 400);
    final device = await _authenticate(body);
    if (device == null) return _error('unauthorized', '设备未授权，请重新配对。', 401);
    await _devices.touch(device.deviceId, DateTime.now().millisecondsSinceEpoch);

    final convRepo = _conversations;
    if (convRepo == null) {
      return _jsonResponse({'ok': true, 'conversations': const [], 'server_time': DateTime.now().millisecondsSinceEpoch});
    }

    final rawList = body['conversations'];
    if (rawList is List) {
      for (final item in rawList) {
        if (item is! Map) continue;
        final incoming = conversationFromSyncJson(item.cast<String, Object?>());
        final uuid = incoming.syncUuid;
        if (uuid == null || uuid.isEmpty) continue;
        final existing = await convRepo.findBySyncUuid(uuid);
        if (existing == null) {
          final id = await convRepo.insert(incoming);
          final saved = await convRepo.getById(id);
          if (saved != null) await broadcastConversation(saved);
        } else if (incoming.updatedAt > existing.updatedAt) {
          final merged = existing.copyWith(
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
          );
          await convRepo.update(merged);
          await broadcastConversation(merged);
        }
      }
    }

    final since = (body['since'] as num?)?.toInt() ?? 0;
    final updated = await convRepo.listUpdatedAfter(since);
    final out = <Map<String, Object?>>[];
    for (final c in updated) {
      final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
          ? c.syncUuid!
          : (c.id != null ? await convRepo.ensureSyncUuid(c.id!) : '');
      if (uuid.isEmpty) continue;
      out.add(conversationToSyncJson(c.copyWith(syncUuid: uuid)));
    }
    return _jsonResponse({
      'ok': true,
      'conversations': out,
      'server_time': DateTime.now().millisecondsSinceEpoch,
    });
  }

  // ---- API 配置导出（需已配对鉴权） ----

  Future<Response> _configExportHandler(Request request) async {
    final body = await _readJson(request);
    if (body == null) return _error('bad_request', 'JSON 解析失败', 400);
    final device = await _authenticate(body);
    if (device == null) return _error('unauthorized', '设备未授权，请重新配对。', 401);
    await _devices.touch(device.deviceId, DateTime.now().millisecondsSinceEpoch);

    final repo = _apiConfigs;
    if (repo == null) {
      return _jsonResponse({'ok': true, 'configs': const []});
    }
    final all = await repo.getAll();
    final out = <Map<String, Object?>>[];
    for (final cfg in all.where((e) => e.enabled)) {
      String? apiKey;
      if (_readApiKey != null && cfg.apiKeyRef.isNotEmpty) {
        apiKey = await _readApiKey(cfg.apiKeyRef);
      }
      out.add({
        'name': cfg.name,
        'base_url': cfg.baseUrl,
        'model_ids': cfg.modelIds,
        'enabled': cfg.enabled,
        'favorite': cfg.favorite,
        'api_key': apiKey ?? '',
      });
    }
    return _jsonResponse({
      'ok': true,
      'configs': out,
      'server_time': DateTime.now().millisecondsSinceEpoch,
    });
  }

  // ---- 同步 ----

  Future<Response> _syncHandler(Request request) async {
    final body = await _readJson(request);
    if (body == null) return _error('bad_request', 'JSON 解析失败', 400);
    final device = await _authenticate(body);
    if (device == null) return _error('unauthorized', '设备未授权，请重新配对。', 401);
    await _devices.touch(device.deviceId, DateTime.now().millisecondsSinceEpoch);

    final convRepo = _conversations;
    final convUuidById = <int, String>{};
    final convIdByUuid = <String, int>{};
    final conversationsOut = <Map<String, Object?>>[];
    if (convRepo != null) {
      final allConvs = await convRepo.getAll();
      final convSince = (body['conversations_since'] as num?)?.toInt();
      for (final c in allConvs) {
        if (c.id == null) continue;
        final uuid = (c.syncUuid != null && c.syncUuid!.isNotEmpty)
            ? c.syncUuid!
            : await convRepo.ensureSyncUuid(c.id!);
        convUuidById[c.id!] = uuid;
        convIdByUuid[uuid] = c.id!;
        if (convSince != null && c.updatedAt > convSince) {
          conversationsOut.add(conversationToSyncJson(c.copyWith(syncUuid: uuid)));
        }
      }
    }

    final cursors = <int, int>{};
    final rawCursors = body['cursors'];
    if (rawCursors is Map) {
      rawCursors.forEach((k, v) {
        final convId = int.tryParse('$k');
        final cursor = int.tryParse('$v');
        if (convId != null && cursor != null) cursors[convId] = cursor;
      });
    }
    final rawUuidCursors = body['cursors_by_uuid'];
    if (rawUuidCursors is Map && convRepo != null) {
      rawUuidCursors.forEach((k, v) {
        final uuid = '$k';
        final cursor = int.tryParse('$v');
        final convId = convIdByUuid[uuid];
        if (convId != null && cursor != null) {
          cursors[convId] = cursor;
        }
      });
    }

    final messagesOut = <Map<String, Object?>>[];
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final entry in cursors.entries) {
      final after = entry.value;
      final batch = await _messages.listByServerIdAfter(
        conversationId: entry.key,
        afterServerId: after,
        limit: AppConstants.syncBatchLimit,
      );
      var lastServerId = after;
      for (final m in batch) {
        messagesOut.add(toSyncJson(
          m,
          conversationSyncUuid: convUuidById[m.conversationId],
        ));
        if ((m.serverId ?? 0) > lastServerId) lastServerId = m.serverId ?? 0;
      }
      await _cursors.setCursor(SyncCursor(
        deviceId: device.deviceId,
        conversationId: entry.key,
        lastSyncedMsgId: lastServerId,
        updatedAt: now,
      ));
    }

    return _jsonResponse({
      'ok': true,
      'conversations': conversationsOut,
      'messages': messagesOut,
      'server_time': now,
    });
  }

  // ---- 手机端批量上传 ----

  Future<Response> _messagesHandler(Request request) async {
    final body = await _readJson(request);
    if (body == null) return _error('bad_request', 'JSON 解析失败', 400);
    final device = await _authenticate(body);
    if (device == null) return _error('unauthorized', '设备未授权，请重新配对。', 401);
    await _devices.touch(device.deviceId, DateTime.now().millisecondsSinceEpoch);

    final raw = body['messages'];
    if (raw is! List) return _error('bad_request', 'messages 必须为数组', 400);

    // 先做幂等过滤：同设备同客户端时间戳的已存在消息跳过
    final incoming = <ChatMessage>[];
    final incomingConvUuid = <int, String>{};
    final convRepo = _conversations;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final item in raw) {
      if (item is! Map) continue;
      final casted = item.cast<String, Object?>();
      var m = fromSyncJson(casted);
      if (m.createdAt <= 0) continue;
      final dup = await _messages.existsByDeviceAndClientTs(device.deviceId, m.createdAt);
      if (dup) continue;
      final convUuid = casted['conversation_sync_uuid'] as String?;
      if (convUuid != null && convUuid.isNotEmpty && convRepo != null) {
        final conv = await convRepo.findBySyncUuid(convUuid);
        if (conv?.id != null) {
          m = m.copyWith(conversationId: conv!.id!);
          incomingConvUuid[m.createdAt] = convUuid;
        }
      }
      // 服务端统一使用白名单设备的 device_id，避免伪造
      incoming.add(m.copyWith(deviceId: device.deviceId, updatedAt: now));
    }

    if (incoming.isEmpty) {
      return _jsonResponse({'ok': true, 'accepted': 0, 'assigned': const []});
    }

    // 冲突裁决：时间戳升序；相同时电脑(server)优先（手机端全为 client，按 deviceId 稳定排序）
    final ordered = SyncConflict.sortForServerInsert(
      incoming,
      clientTsOf: (m) => m.createdAt,
      deviceIdOf: (m) => m.deviceId ?? '',
      deviceTypeOf: (m) => 'client',
    );

    final inserted = await _messages.insertWithServerIds(ordered);
    final assigned = inserted
        .map((m) => {
              'client_ts': m.createdAt,
              'server_id': m.serverId,
              if (incomingConvUuid[m.createdAt] != null)
                'conversation_sync_uuid': incomingConvUuid[m.createdAt],
            })
        .toList();

    for (final m in inserted) {
      _onMessagePersisted?.call(m);
      final uuid = incomingConvUuid[m.createdAt] ??
          (convRepo != null ? await _safeEnsureUuid(convRepo, m.conversationId) : null);
      await _broadcast({
        'type': 'message',
        'message': toSyncJson(m, conversationSyncUuid: uuid),
      });
    }

    return _jsonResponse({
      'ok': true,
      'accepted': inserted.length,
      'assigned': assigned,
    });
  }

  // ---- 电脑端本地消息：分配 server_id 供增量同步 ----

  /// 为电脑端本地产生的待同步消息分配 server_id（权威库落库）。
  /// 调用时机：电脑端新消息落库后 / 同步周期内兜底调用。
  Future<List<ChatMessage>> finalizeLocalMessages() async {
    final finalized = await _messages.finalizeLocalMessages();
    final convRepo = _conversations;
    for (final m in finalized) {
      _onMessagePersisted?.call(m);
      final uuid = convRepo != null
          ? await _safeEnsureUuid(convRepo, m.conversationId)
          : null;
      await _broadcast({
        'type': 'message',
        'message': toSyncJson(m, conversationSyncUuid: uuid),
      });
    }
    return finalized;
  }

  /// 主动向所有在线客户端推送消息（主动消息完成后可调用）。
  Future<void> broadcastNewMessage(ChatMessage message) async {
    final convRepo = _conversations;
    final uuid = convRepo != null
        ? await _safeEnsureUuid(convRepo, message.conversationId)
        : null;
    await _broadcast({
      'type': 'message',
      'message': toSyncJson(message, conversationSyncUuid: uuid),
    });
  }

  /// 事件驱动：电脑端新消息落库后立即安排固化 server_id 并广播（防抖 200ms），
  /// 取代原本干等 30 秒周期定时器，将双端延迟压到亚秒级。
  void notifyLocalMessageReady() {
    if (!isRunning || _stopping) return;
    _notifyFinalizeTimer?.cancel();
    _notifyFinalizeTimer = Timer(const Duration(milliseconds: 200), () {
      unawaited(finalizeLocalMessages().catchError((_) => <ChatMessage>[]));
    });
  }

  /// 事件驱动：电脑端会话新增/重命名/置顶/归档/软删除后立即广播给在线手机端。
  Future<void> broadcastConversation(Conversation conversation) async {
    if (!isRunning || _wsClients.isEmpty) return;
    final convRepo = _conversations;
    final uuid = (conversation.syncUuid != null && conversation.syncUuid!.isNotEmpty)
        ? conversation.syncUuid!
        : (convRepo != null && conversation.id != null
            ? await _safeEnsureUuid(convRepo, conversation.id!)
            : null);
    if (uuid == null || uuid.isEmpty) return;
    await _broadcast({
      'type': 'conversation',
      'conversation': conversationToSyncJson(conversation.copyWith(syncUuid: uuid)),
    });
  }

  Future<String?> _safeEnsureUuid(
    ConversationRepository repo,
    int conversationId,
  ) async {
    try {
      return await repo.ensureSyncUuid(conversationId);
    } catch (_) {
      return null;
    }
  }

  // ---- WebSocket ----

  void _registerWs(WebSocket ws) {
    _wsClients.add(ws);
    _onWsClientsChanged?.call(_wsClients.length);
    ws.listen(
      (raw) {
        if (raw is String) {
          try {
            final data = jsonDecode(raw);
            if (data is Map && data['type'] == 'ping') {
              ws.add(jsonEncode({
                'type': 'pong',
                'server_time': DateTime.now().millisecondsSinceEpoch,
              }));
            }
          } catch (_) {
            // 忽略非法帧
          }
        }
      },
      onDone: () {
        _wsClients.remove(ws);
        _onWsClientsChanged?.call(_wsClients.length);
      },
      onError: (_) {
        _wsClients.remove(ws);
        _onWsClientsChanged?.call(_wsClients.length);
      },
      cancelOnError: true,
    );
  }

  Future<void> _broadcast(Map<String, Object?> payload) async {
    final text = jsonEncode(payload);
    var changed = false;
    for (final ws in List<WebSocket>.from(_wsClients)) {
      if (ws.readyState == WebSocket.open) {
        ws.add(text);
      } else {
        _wsClients.remove(ws);
        changed = true;
      }
    }
    if (changed) {
      _onWsClientsChanged?.call(_wsClients.length);
    }
  }

  // ---- 辅助 ----

  Future<Map<String, dynamic>?> _readJson(Request request) async {
    try {
      final text = await request.readAsString();
      if (text.isEmpty) return {};
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<SyncDevice?> _authenticate(Map<String, dynamic> body) {
    final deviceId = body['device_id'] as String?;
    final token = body['device_token'] as String?;
    return _authenticateCredentials(deviceId, token);
  }

  Future<SyncDevice?> _authenticateCredentials(
    String? deviceId,
    String? token,
  ) async {
    if (deviceId == null ||
        deviceId.isEmpty ||
        token == null ||
        token.isEmpty) {
      return null;
    }
    final device = await _devices.findByDeviceId(deviceId);
    if (device == null || !device.isTrusted || device.token != token) return null;
    return device;
  }

  Response _jsonResponse(Map<String, Object?> data) {
    return Response.ok(
      jsonEncode(data),
      headers: {'content-type': 'application/json'},
    );
  }

  Response _error(String code, String message, int status) {
    return Response(
      status,
      body: jsonEncode({'error': code, 'message': message}),
      headers: {'content-type': 'application/json'},
    );
  }
}
