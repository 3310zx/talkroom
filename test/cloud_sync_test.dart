import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/data/database/app_database.dart';
import 'package:llm_chat_app/domain/models/conversation.dart';
import 'package:llm_chat_app/domain/models/message.dart';
import 'package:llm_chat_app/services/sync/cloud_sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('CloudSyncService 与模拟 Cloudflare Worker 端到端双向增量同步', () async {
    sqfliteFfiInit();
    final rawDb = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false, version: 15),
    );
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

    final appDb = AppDatabase.forTesting(rawDb);
    final tokens = <String, String>{};
    final serverConvs = <String, Map<String, Object?>>{};
    final serverMsgs = <Map<String, Object?>>[];
    const expectedToken = 'secret-cf-token';

    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/health' && req.method == 'GET') {
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'status': 'ok',
          'service': 'talkroom_cloud_sync',
          'protocol_version': 1,
        }));
        await req.response.close();
        return;
      }
      if (req.uri.path == '/v1/cloud/sync' && req.method == 'POST') {
        final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
        if (auth != 'Bearer $expectedToken') {
          req.response.statusCode = HttpStatus.unauthorized;
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({'error': 'unauthorized', 'message': '令牌无效'}));
          await req.response.close();
          return;
        }
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        final convs = (body['conversations'] as List? ?? const []).cast<Map>();
        for (final c in convs) {
          final uuid = c['sync_uuid'] as String;
          serverConvs[uuid] = c.cast<String, Object?>();
        }
        final msgs = (body['messages'] as List? ?? const []).cast<Map>();
        for (final m in msgs) {
          serverMsgs.add({
            ...m.cast<String, Object?>(),
            'server_id': serverMsgs.length + 1,
          });
        }
        // 模拟云端已有另一台设备的会话与消息
        serverConvs.putIfAbsent(
          'remote-conv-uuid',
          () => {
            'sync_uuid': 'remote-conv-uuid',
            'title': '手机端云会话',
            'pinned': false,
            'archived': false,
            'last_message': 'hi from cloud',
            'created_at': 500,
            'updated_at': 600,
          },
        );
        if (!serverMsgs.any((e) => e['device_id'] == 'other-phone')) {
          serverMsgs.add({
            'server_id': serverMsgs.length + 1,
            'conversation_sync_uuid': 'remote-conv-uuid',
            'device_id': 'other-phone',
            'role': 'user',
            'content': 'hello cloud',
            'content_type': 'text',
            'status': 'done',
            'created_at': 550,
            'updated_at': 550,
          });
        }
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode({
          'ok': true,
          'conversations': serverConvs.values.toList(),
          'messages': serverMsgs,
          'server_time': DateTime.now().millisecondsSinceEpoch,
        }));
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    try {
      final baseUrl = 'http://127.0.0.1:${server.port}';
      final service = CloudSyncService(
        settings: appDb.settingsRepository,
        conversations: appDb.conversationRepository,
        messages: appDb.messageRepository,
        readToken: (k) async => tokens[k],
        writeToken: (k, v) async => tokens[k] = v,
      );

      // 1. /health 探测
      final (healthOk, _) = await service.testConnection(url: baseUrl);
      expect(healthOk, isTrue);

      // 2. 错误令牌应返回 401
      await service.saveConfig(enabled: true, url: baseUrl, token: 'wrong-token');
      final (badOk, _) = await service.syncOnce(force: true);
      expect(badOk, isFalse);

      // 3. 写入本地会话与消息并同步
      final localConvId = await appDb.conversationRepository.insert(
        const Conversation(
          syncUuid: 'local-conv-uuid',
          title: '电脑端本地会话',
          updatedAt: 200,
          createdAt: 100,
        ),
      );
      await appDb.messageRepository.insert(
        ChatMessage(
          conversationId: localConvId,
          role: 'user',
          content: '本地消息',
          createdAt: 150,
        ),
      );

      await service.saveConfig(enabled: true, url: baseUrl, token: expectedToken);
      final (ok, _) = await service.syncOnce(force: true);
      expect(ok, isTrue);

      // 本地消息与会话已推送到 Worker
      expect(serverConvs.containsKey('local-conv-uuid'), isTrue);
      expect(serverMsgs.any((m) => m['content'] == '本地消息'), isTrue);

      // 远端会话与消息已合并到本地
      final remoteConv =
          await appDb.conversationRepository.findBySyncUuid('remote-conv-uuid');
      expect(remoteConv, isNotNull);
      expect(remoteConv!.title, '手机端云会话');
      final remoteMsgs =
          await appDb.messageRepository.listByConversation(remoteConv.id!);
      expect(remoteMsgs, hasLength(1));
      expect(remoteMsgs.first.content, 'hello cloud');

      // 4. 重复同步幂等（不重复插入）
      final (ok2, _) = await service.syncOnce(force: true);
      expect(ok2, isTrue);
      final remoteMsgsAfter =
          await appDb.messageRepository.listByConversation(remoteConv.id!);
      expect(remoteMsgsAfter, hasLength(1));

      service.dispose();
    } finally {
      await server.close(force: true);
      await rawDb.close();
    }
  });
}
