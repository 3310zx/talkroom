import 'package:uuid/uuid.dart';

import '../../domain/models/conversation.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../database/app_database.dart';

/// 会话仓储的 SQLite 实现。
class ConversationRepositoryImpl implements ConversationRepository {
  ConversationRepositoryImpl(this._appDatabase);

  final AppDatabase _appDatabase;

  @override
  Future<List<Conversation>> getAll() async {
    final rows = await _appDatabase.db.query(
      'conversations',
      where: 'deleted_at IS NULL OR deleted_at = 0',
      orderBy: 'pinned DESC, updated_at DESC',
    );
    return rows.map(Conversation.fromMap).toList();
  }

  @override
  Future<Conversation?> getById(int id) async {
    final rows = await _appDatabase.db.query(
      'conversations',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Conversation.fromMap(rows.first);
  }

  @override
  Future<Conversation?> findBySyncUuid(String syncUuid) async {
    final rows = await _appDatabase.db.query(
      'conversations',
      where: 'sync_uuid = ?',
      whereArgs: [syncUuid],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return Conversation.fromMap(rows.first);
  }

  @override
  Future<List<Conversation>> listUpdatedAfter(
    int updatedAtMs, {
    int limit = 200,
  }) async {
    final rows = await _appDatabase.db.query(
      'conversations',
      where: 'updated_at > ?',
      whereArgs: [updatedAtMs],
      orderBy: 'updated_at ASC, id ASC',
      limit: limit,
    );
    return rows.map(Conversation.fromMap).toList();
  }

  @override
  Future<String> ensureSyncUuid(int id) async {
    final existing = await getById(id);
    if (existing?.syncUuid != null && existing!.syncUuid!.isNotEmpty) {
      return existing.syncUuid!;
    }
    final uuid = const Uuid().v4();
    await _appDatabase.db.update(
      'conversations',
      {'sync_uuid': uuid},
      where: 'id = ?',
      whereArgs: [id],
    );
    return uuid;
  }

  @override
  Future<int> insert(Conversation conversation) async {
    final map = conversation.toMap()..remove('id');
    final uuid = map['sync_uuid'] as String?;
    if (uuid == null || uuid.isEmpty) {
      map['sync_uuid'] = const Uuid().v4();
    }
    return _appDatabase.db.insert('conversations', map);
  }

  @override
  Future<void> update(Conversation conversation) async {
    await _appDatabase.db.update(
      'conversations',
      conversation.toMap(),
      where: 'id = ?',
      whereArgs: [conversation.id],
    );
  }

  @override
  Future<void> updateContextSummary(
      int id, String? summary, int? uptoId, int? updatedAt) async {
    // v1.2.25（P1-02）：只写摘要三列，绝不整行覆盖，
    // 避免把压缩期间并发修改的 title / lastMessage / updatedAt 回退。
    await _appDatabase.db.update(
      'conversations',
      {
        'context_summary': summary,
        'context_summary_upto_id': uptoId,
        'context_summary_updated_at': updatedAt,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  @override
  Future<void> delete(int id) async {
    await _appDatabase.db.transaction((txn) async {
      await txn.delete('messages', where: 'conversation_id = ?', whereArgs: [id]);
      final memTable = await txn.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'memories'",
      );
      if (memTable.isNotEmpty) {
        await txn.delete('memories', where: 'conversation_id = ?', whereArgs: [id]);
      }
      await txn.delete('conversations', where: 'id = ?', whereArgs: [id]);
    });
  }
}
