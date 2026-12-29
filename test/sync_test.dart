import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/data/database/app_database.dart';
import 'package:llm_chat_app/domain/models/api_config.dart';
import 'package:llm_chat_app/domain/models/conversation.dart';
import 'package:llm_chat_app/domain/models/message.dart';
import 'package:llm_chat_app/services/local_server/local_server_service_io.dart';
import 'package:llm_chat_app/services/local_server/pair_guard.dart';
import 'package:llm_chat_app/services/local_server/sync_conflict.dart';
import 'package:llm_chat_app/services/sync/sync_json.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  group('PairGuard', () {
    test('generateCode 生成 6 位数字码', () {
      final code = PairGuard.generateCode();
      expect(code, hasLength(6));
      expect(RegExp(r'^\d{6}$').hasMatch(code), isTrue);
    });

    test('正确配对码通过并清空防猜状态', () {
      final guard = PairGuard(failCount: 2, lockUntil: 0);
      expect(guard.check(expectedCode: '123456', input: '123456'),
          PairCheckResult.ok);
      expect(guard.failCount, 0);
      expect(guard.isLocked, isFalse);
    });

    test('错误配对码累计失败次数', () {
      final guard = PairGuard();
      expect(guard.check(expectedCode: '123456', input: '000000'),
          PairCheckResult.invalid);
      expect(guard.failCount, 1);
    });

    test('连续错误达到阈值后锁定', () {
      var now = 1000000;
      final guard = PairGuard(
        maxFailures: 3,
        lockDurationMs: 60000,
        now: () => DateTime.fromMillisecondsSinceEpoch(now),
      );
      expect(guard.check(expectedCode: '123456', input: '111111'),
          PairCheckResult.invalid);
      expect(guard.check(expectedCode: '123456', input: '222222'),
          PairCheckResult.invalid);
      expect(guard.check(expectedCode: '123456', input: '333333'),
          PairCheckResult.invalid);
      expect(guard.isLocked, isTrue);
      expect(guard.remainingLockMs, greaterThan(0));
      // 锁定期内即使输入正确也返回 locked
      expect(guard.check(expectedCode: '123456', input: '123456'),
          PairCheckResult.locked);
    });

    test('锁定到期后自动解锁', () {
      var now = 1000000;
      final guard = PairGuard(
        maxFailures: 1,
        lockDurationMs: 60000,
        now: () => DateTime.fromMillisecondsSinceEpoch(now),
      );
      guard.check(expectedCode: '123456', input: '000000');
      expect(guard.isLocked, isTrue);
      now += 60001;
      expect(guard.isLocked, isFalse);
      expect(guard.check(expectedCode: '123456', input: '123456'),
          PairCheckResult.ok);
    });
  });

  group('SyncConflict', () {
    test('sortForServerInsert 按客户端时间戳排序', () {
      final sorted = SyncConflict.sortForServerInsert(
        ['a', 'b', 'c'],
        clientTsOf: (s) => s == 'a'
            ? 3
            : s == 'b'
                ? 1
                : 2,
        deviceIdOf: (s) => s,
        deviceTypeOf: (_) => 'client',
      );
      expect(sorted, ['b', 'c', 'a']);
    });

    test('时间戳相同则电脑端(server)优先于手机端(client)', () {
      final sorted = SyncConflict.sortForServerInsert(
        ['phone', 'pc'],
        clientTsOf: (_) => 100,
        deviceIdOf: (s) => s,
        deviceTypeOf: (s) => s == 'pc' ? 'server' : 'client',
      );
      expect(sorted, ['pc', 'phone']);
    });

    test('shouldServerWin：时间戳新的胜', () {
      expect(
        SyncConflict.shouldServerWin(
          incomingUpdatedAt: 200,
          localUpdatedAt: 100,
          incomingPriority: 1,
          localPriority: 0,
          incomingServerId: 1,
          localServerId: 1,
        ),
        isTrue,
      );
      expect(
        SyncConflict.shouldServerWin(
          incomingUpdatedAt: 100,
          localUpdatedAt: 200,
          incomingPriority: 1,
          localPriority: 0,
          incomingServerId: 1,
          localServerId: 1,
        ),
        isFalse,
      );
    });

    test('shouldServerWin：时间戳相同则设备优先级高(电脑)的胜', () {
      expect(
        SyncConflict.shouldServerWin(
          incomingUpdatedAt: 100,
          localUpdatedAt: 100,
          incomingPriority: 0,
          localPriority: 1,
          incomingServerId: 1,
          localServerId: 1,
        ),
        isTrue,
      );
    });

    test('shouldServerWin：仍相同则以 server_id 大者为准', () {
      expect(
        SyncConflict.shouldServerWin(
          incomingUpdatedAt: 100,
          localUpdatedAt: 100,
          incomingPriority: 1,
          localPriority: 1,
          incomingServerId: 5,
          localServerId: 3,
        ),
        isTrue,
      );
    });
  });

  group('SyncJson', () {
    test('ChatMessage 与同步 JSON 往返一致', () {
      final m = ChatMessage(
        id: 7,
        conversationId: 2,
        role: 'assistant',
        content: '你好',
        contentType: 'text',
        status: 'done',
        modelId: 'gpt-4o',
        promptTokens: 12,
        completionTokens: 8,
        errorMessage: null,
        createdAt: 12345,
        deviceId: 'dev-1',
        serverId: 42,
        updatedAt: 67890,
      );
      final json = toSyncJson(m);
      final back = fromSyncJson(json);
      expect(back.conversationId, 2);
      expect(back.role, 'assistant');
      expect(back.content, '你好');
      expect(back.deviceId, 'dev-1');
      expect(back.serverId, 42);
      expect(back.updatedAt, 67890);
      expect(back.createdAt, 12345);
    });

    test('缺字段时使用默认值', () {
      final back = fromSyncJson(<String, Object?>{});
      expect(back.conversationId, 0);
      expect(back.role, 'user');
      expect(back.content, '');
      expect(back.status, 'done');
      expect(back.serverId, isNull);
    });

    test('v2 消息支持 conversation_sync_uuid 与 attachments 往返', () {
      final m = ChatMessage(
        conversationId: 3,
        role: 'user',
        content: '看图',
        contentType: 'image',
        createdAt: 555,
        attachments: const [
          MessageAttachment(
            type: 'image',
            name: 'test.png',
            mimeType: 'image/png',
            dataBase64: 'YWJj',
          ),
        ],
      );
      final json = toSyncJson(m, conversationSyncUuid: 'conv-uuid-1');
      expect(json['conversation_sync_uuid'], 'conv-uuid-1');
      expect(json['attachments'], isA<List>());
      final back = fromSyncJson(json);
      expect(back.attachments, hasLength(1));
      expect(back.attachments.first.name, 'test.png');
      expect(back.attachments.first.dataBase64, 'YWJj');
    });

    test('Conversation 同步 JSON 往返一致', () {
      const c = Conversation(
        syncUuid: 'uuid-abc',
        deletedAt: 3000,
        title: '跨端会话',
        modelId: 'deepseek-chat',
        pinned: true,
        archived: false,
        lastMessage: 'hello',
        updatedAt: 2000,
        createdAt: 1000,
      );
      final back = conversationFromSyncJson(conversationToSyncJson(c));
      expect(back.syncUuid, 'uuid-abc');
      expect(back.deletedAt, 3000);
      expect(back.title, '跨端会话');
      expect(back.modelId, 'deepseek-chat');
      expect(back.pinned, isTrue);
      expect(back.archived, isFalse);
      expect(back.lastMessage, 'hello');
      expect(back.updatedAt, 2000);
      expect(back.createdAt, 1000);
    });
  });

  group('LocalServerService v2 端到端', () {
    test('WS 强制鉴权、ping/pong 心跳、会话同步与 API 配置导出', () async {
      sqfliteFfiInit();
      final rawDb = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false, version: 14),
      );
      final appDb = AppDatabase.forTesting(rawDb);
      // 直接执行建表
      await rawDb.execute('''
        CREATE TABLE api_configs (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          name TEXT NOT NULL, base_url TEXT NOT NULL, api_key_ref TEXT NOT NULL,
          model_ids TEXT NOT NULL, enabled INTEGER NOT NULL DEFAULT 1,
          favorite INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL, updated_at INTEGER NOT NULL
        )''');
      await rawDb.execute('''
        CREATE TABLE conversations (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          sync_uuid TEXT, deleted_at INTEGER, title TEXT NOT NULL DEFAULT '新会话',
          api_config_id INTEGER, model_id TEXT, system_prompt TEXT,
          temperature REAL, max_tokens INTEGER, top_p REAL,
          frequency_penalty REAL, presence_penalty REAL,
          pinned INTEGER NOT NULL DEFAULT 0, archived INTEGER NOT NULL DEFAULT 0,
          prompt_template_id INTEGER, context_summary TEXT,
          context_summary_upto_id INTEGER, context_summary_updated_at INTEGER,
          last_message TEXT, updated_at INTEGER NOT NULL, created_at INTEGER NOT NULL
        )''');
      await rawDb.execute(
          'CREATE UNIQUE INDEX idx_conversations_sync_uuid ON conversations(sync_uuid)');
      await rawDb.execute('''
        CREATE TABLE messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          conversation_id INTEGER NOT NULL, role TEXT NOT NULL, content TEXT NOT NULL,
          content_type TEXT NOT NULL DEFAULT 'text', status TEXT NOT NULL DEFAULT 'done',
          model_id TEXT, prompt_tokens INTEGER, completion_tokens INTEGER,
          error_message TEXT, created_at INTEGER NOT NULL, attachments TEXT,
          reasoning_content TEXT, reasoning_duration_ms INTEGER,
          reasoning_tokens INTEGER, cached_tokens INTEGER, duration_ms INTEGER,
          device_id TEXT, server_id INTEGER, updated_at INTEGER
        )''');
      await rawDb.execute(
          'CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
      await rawDb.execute('''
        CREATE TABLE devices (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          device_id TEXT NOT NULL UNIQUE, device_name TEXT NOT NULL,
          device_type TEXT NOT NULL DEFAULT 'client', token TEXT, pair_code TEXT,
          is_trusted INTEGER NOT NULL DEFAULT 0, fail_count INTEGER NOT NULL DEFAULT 0,
          lock_until INTEGER NOT NULL DEFAULT 0, last_seen_at INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL
        )''');
      await rawDb.execute('''
        CREATE TABLE sync_cursors (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          device_id TEXT NOT NULL, conversation_id INTEGER NOT NULL,
          last_synced_msg_id INTEGER NOT NULL DEFAULT 0, updated_at INTEGER NOT NULL,
          UNIQUE(device_id, conversation_id)
        )''');

      await appDb.apiConfigRepository.insert(ApiConfig(
        name: 'DeepSeek',
        baseUrl: 'https://api.deepseek.com/v1',
        apiKeyRef: 'ref_ds',
        modelIds: const ['deepseek-chat'],
        enabled: true,
        createdAt: 1,
        updatedAt: 1,
      ));
      await appDb.conversationRepository.insert(const Conversation(
        syncUuid: 'pc-conv-1',
        title: '电脑端会话',
        updatedAt: 100,
        createdAt: 50,
      ));

      final server = LocalServerService(
        settings: appDb.settingsRepository,
        devices: appDb.deviceRepository,
        messages: appDb.messageRepository,
        cursors: appDb.syncCursorRepository,
        conversations: appDb.conversationRepository,
        apiConfigs: appDb.apiConfigRepository,
        readApiKey: (ref) async => ref == 'ref_ds' ? 'sk-test-key' : null,
      );

      final client = HttpClient();
      try {
        final port = await server.probePort(startPort: 18787);
        await server.start(port: port);
        final code = await server.ensurePairCode();

        // 1. 未鉴权 WS 必须返回 401
        await expectLater(
          WebSocket.connect('ws://127.0.0.1:$port/v1/ws'),
          throwsA(isA<WebSocketException>()),
        );

        // 2. 配对获取 device_id + device_token
        final pairReq =
            await client.postUrl(Uri.parse('http://127.0.0.1:$port/v1/pair'));
        pairReq.headers.contentType = ContentType.json;
        pairReq.write(jsonEncode({
          'pair_code': code,
          'device_name': '测试手机',
        }));
        final pairResp = await pairReq.close();
        expect(pairResp.statusCode, 200);
        final pairData =
            jsonDecode(await pairResp.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        final deviceId = pairData['device_id'] as String;
        final token = pairData['device_token'] as String;

        // 3. 鉴权 WS 连接成功并响应 ping -> pong
        final ws = await WebSocket.connect(
          'ws://127.0.0.1:$port/v1/ws?device_id=$deviceId&device_token=$token',
        );
        expect(server.connectedClientCount, 1);
        ws.add(jsonEncode({'type': 'ping'}));
        final pongRaw = await ws.first as String;
        final pong = jsonDecode(pongRaw) as Map<String, dynamic>;
        expect(pong['type'], 'pong');
        await ws.close();

        // 4. 会话同步接口返回电脑端会话，且支持写入手机新会话
        final convReq = await client
            .postUrl(Uri.parse('http://127.0.0.1:$port/v1/conversations'));
        convReq.headers.contentType = ContentType.json;
        convReq.write(jsonEncode({
          'device_id': deviceId,
          'device_token': token,
          'since': 0,
          'conversations': [
            {
              'sync_uuid': 'phone-conv-1',
              'title': '手机端会话',
              'updated_at': 200,
              'created_at': 150,
            }
          ],
        }));
        final convResp = await convReq.close();
        expect(convResp.statusCode, 200);
        final convData =
            jsonDecode(await convResp.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        final convs = (convData['conversations'] as List).cast<Map>();
        final uuids = convs.map((e) => e['sync_uuid']).toSet();
        expect(uuids, containsAll(['pc-conv-1', 'phone-conv-1']));

        // 5. API 配置导出接口鉴权成功并返回密钥
        final cfgReq = await client
            .postUrl(Uri.parse('http://127.0.0.1:$port/v1/config/export'));
        cfgReq.headers.contentType = ContentType.json;
        cfgReq.write(jsonEncode({
          'device_id': deviceId,
          'device_token': token,
        }));
        final cfgResp = await cfgReq.close();
        expect(cfgResp.statusCode, 200);
        final cfgData =
            jsonDecode(await cfgResp.transform(utf8.decoder).join())
                as Map<String, dynamic>;
        final configs = (cfgData['configs'] as List).cast<Map>();
        expect(configs, hasLength(1));
        expect(configs.first['name'], 'DeepSeek');
        expect(configs.first['api_key'], 'sk-test-key');
      } finally {
        client.close(force: true);
        await server.stop();
        await rawDb.close();
      }
    });
  });
}
