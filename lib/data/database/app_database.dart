import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../domain/repositories/active_task_repository.dart';
import '../../domain/repositories/api_config_repository.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../../domain/repositories/device_repository.dart';
import '../../domain/repositories/message_repository.dart';
import '../../domain/repositories/memory_repository.dart';
import '../../domain/repositories/prompt_template_repository.dart';
import '../../domain/repositories/settings_repository.dart';
import '../../domain/repositories/sync_cursor_repository.dart';
import '../repositories/active_task_repository_impl.dart';
import '../repositories/api_config_repository_impl.dart';
import '../repositories/conversation_repository_impl.dart';
import '../repositories/device_repository_impl.dart';
import '../repositories/message_repository_impl.dart';
import '../repositories/memory_repository_impl.dart';
import '../repositories/prompt_template_repository_impl.dart';
import '../repositories/settings_repository_impl.dart';
import '../repositories/sync_cursor_repository_impl.dart';
import 'db_path_io.dart' if (dart.library.html) 'db_path_web.dart' as db_path;

/// SQLite 数据库单例：负责打开、建表、迁移，并暴露各仓储实现。
///
/// Web 端：databaseFactory 由 main 注入 sqflite_common_ffi_web（IndexedDB），
/// 数据库路径退化为 IndexedDB 库名，见 db_path_web.dart。
///
/// 建表 SQL 对齐 PRD 第 6.1.2 节（M0 范围六张表；局域网同步表见 TODO）。
class AppDatabase {
  AppDatabase._();

  static final AppDatabase instance = AppDatabase._();

  /// 测试入口：对已打开的数据库执行从 oldVersion 到 newVersion 的完整迁移链，
  /// 便于在测试中模拟老库升级（onUpgrade 逻辑本身为私有，避免误调用）。
  static Future<void> runMigrations(
      Database db, int oldVersion, int newVersion) async {
    await AppDatabase._()._onUpgrade(db, oldVersion, newVersion);
  }

  Database? _db;

  Future<Database> open() async {
    if (_db != null) return _db!;

    // IO：应用支持目录下 SQLite 文件；Web：IndexedDB 库名。
    final path = await db_path.resolveDatabasePath();

    _db = await openDatabase(
      path,
      version: 17,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
    return _db!;
  }

  Database get db {
    final database = _db;
    if (database == null) {
      throw StateError('AppDatabase.open() 尚未调用，请先初始化数据库。');
    }
    return database;
  }

  /// 测试专用：以外部 Database（如 ffi 内存库）构造实例，绕过单例与真实路径。
  @visibleForTesting
  static AppDatabase forTesting(Database db) {
    final instance = AppDatabase._();
    instance._db = db;
    return instance;
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE api_configs (
        id          INTEGER PRIMARY KEY AUTOINCREMENT,
        name        TEXT NOT NULL,
        base_url    TEXT NOT NULL,
        api_key_ref TEXT NOT NULL,
        model_ids   TEXT NOT NULL,
        enabled     INTEGER NOT NULL DEFAULT 1,
        favorite    INTEGER NOT NULL DEFAULT 0,
        created_at  INTEGER NOT NULL,
        updated_at  INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_api_configs_enabled ON api_configs(enabled)');

    await db.execute('''
      CREATE TABLE conversations (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        title         TEXT NOT NULL DEFAULT '新会话',
        api_config_id INTEGER,
        model_id      TEXT,
        system_prompt TEXT,
        temperature   REAL,
        max_tokens    INTEGER,
        top_p         REAL,
        frequency_penalty REAL,
        presence_penalty  REAL,
        pinned        INTEGER NOT NULL DEFAULT 0,
        archived      INTEGER NOT NULL DEFAULT 0,
        prompt_template_id INTEGER,
        context_summary   TEXT,
        context_summary_upto_id INTEGER,
        context_summary_updated_at INTEGER,
        sync_uuid     TEXT,
        deleted_at    INTEGER,
        last_message  TEXT,
        updated_at    INTEGER NOT NULL,
        created_at    INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_conversations_updated ON conversations(updated_at DESC)');
    await db.execute('CREATE UNIQUE INDEX IF NOT EXISTS idx_conversations_sync_uuid ON conversations(sync_uuid)');

    await db.execute('''
      CREATE TABLE messages (
        id                  INTEGER PRIMARY KEY AUTOINCREMENT,
        conversation_id     INTEGER NOT NULL,
        role                TEXT NOT NULL,
        content             TEXT NOT NULL,
        content_type        TEXT NOT NULL DEFAULT 'text',
        status              TEXT NOT NULL DEFAULT 'done',
        model_id            TEXT,
        prompt_tokens       INTEGER,
        completion_tokens   INTEGER,
        error_message       TEXT,
        created_at          INTEGER NOT NULL,
        attachments         TEXT,
        reasoning_content   TEXT,
        reasoning_duration_ms INTEGER,
        reasoning_tokens    INTEGER,
        cached_tokens       INTEGER,
        duration_ms         INTEGER
      )
    ''');
    await db.execute('CREATE INDEX idx_messages_conv ON messages(conversation_id, created_at)');

    await db.execute('''
      CREATE TABLE cache_hits (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        model_id          TEXT,
        cached_tokens     INTEGER NOT NULL DEFAULT 0,
        prompt_tokens     INTEGER,
        completion_tokens INTEGER,
        created_at        INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_cache_hits_created ON cache_hits(created_at DESC)');

    await db.execute('''
      CREATE TABLE active_tasks (
        id                     INTEGER PRIMARY KEY AUTOINCREMENT,
        task_name              TEXT NOT NULL,
        task_type              TEXT NOT NULL,
        schedule_data          TEXT NOT NULL,
        prompt                 TEXT NOT NULL,
        api_config_id          INTEGER NOT NULL,
        model_id               TEXT NOT NULL,
        target_conversation_id INTEGER,
        delivery               TEXT NOT NULL DEFAULT 'both',
        quiet_start            TEXT,
        quiet_end              TEXT,
        enabled                INTEGER NOT NULL DEFAULT 1,
        next_run_at            INTEGER,
        last_run_at            INTEGER,
        last_status            TEXT,
        created_at             INTEGER NOT NULL
      )
    ''');
    await db.execute('CREATE INDEX idx_active_tasks_next ON active_tasks(enabled, next_run_at)');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS execution_logs (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id    INTEGER NOT NULL,
        run_at     INTEGER NOT NULL,
        status     TEXT NOT NULL,
        summary    TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_execution_logs_task ON execution_logs(task_id, run_at DESC)');

    await db.execute('''
      CREATE TABLE settings (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE prompt_templates (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        name       TEXT NOT NULL,
        content    TEXT NOT NULL,
        builtin    INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL
      )
    ''');

    // 外置记忆库（PRD 记忆库；version 12 起建表，旧库通过 onUpgrade 迁移）：
    await _createMemoriesTable(db);

    // 局域网同步（PRD 第 7 章 7.4；version 2 起建表，旧库通过 onUpgrade 迁移）：
    await _createSyncTables(db);

    // 全文检索 FTS5 索引（version 16；不支持 trigram 的环境自动降级为 LIKE）
    await _createMessagesFts(db);
  }

  /// 记忆库表（version 12 建表，version 17 起 conversation_id 可空表示全局记忆）。
  Future<void> _createMemoriesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS memories (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        conversation_id   INTEGER,
        content           TEXT NOT NULL,
        kind              TEXT NOT NULL DEFAULT 'manual',
        source_message_id INTEGER,
        pinned            INTEGER NOT NULL DEFAULT 0,
        created_at        INTEGER NOT NULL,
        updated_at        INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_memories_conv
      ON memories(conversation_id, updated_at DESC)
    ''');
  }

  Future<void> _createSyncTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS devices (
        id           INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id    TEXT NOT NULL UNIQUE,
        device_name  TEXT NOT NULL,
        device_type  TEXT NOT NULL DEFAULT 'client',
        token        TEXT,
        pair_code    TEXT,
        is_trusted   INTEGER NOT NULL DEFAULT 0,
        fail_count   INTEGER NOT NULL DEFAULT 0,
        lock_until   INTEGER NOT NULL DEFAULT 0,
        last_seen_at INTEGER NOT NULL DEFAULT 0,
        created_at   INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS sync_cursors (
        id                  INTEGER PRIMARY KEY AUTOINCREMENT,
        device_id           TEXT NOT NULL,
        conversation_id     INTEGER NOT NULL,
        last_synced_msg_id  INTEGER NOT NULL DEFAULT 0,
        updated_at          INTEGER NOT NULL,
        UNIQUE(device_id, conversation_id)
      )
    ''');
    await db.execute('CREATE INDEX IF NOT EXISTS idx_sync_cursors_device ON sync_cursors(device_id)');
    // messages 追加同步字段（幂等：列不存在才添加）
    final messageCols = await db.rawQuery('PRAGMA table_info(messages)');
    final existing = messageCols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('device_id')) {
      await db.execute('ALTER TABLE messages ADD COLUMN device_id TEXT');
    }
    if (!existing.contains('server_id')) {
      await db.execute('ALTER TABLE messages ADD COLUMN server_id INTEGER');
    }
    if (!existing.contains('updated_at')) {
      await db.execute('ALTER TABLE messages ADD COLUMN updated_at INTEGER');
    }
    await db.execute('CREATE INDEX IF NOT EXISTS idx_messages_server ON messages(server_id)');
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    // version 1 -> 2：局域网同步表与字段（PRD 7.4）
    if (oldVersion < 2) {
      await _createSyncTables(db);
    }
    // version 2 -> 3：静默时段字段 + delivery 枚举收敛（PRD 5.1 / 5.2）
    if (oldVersion < 3) {
      await _migrateActiveTasksV3(db);
    }
    // version 3 -> 4：思维链字段 + 缓存命中字段与 cache_hits 表
    if (oldVersion < 4) {
      await _migrateMessagesV4(db);
    }
    // version 5 -> 6：消息附件（R9 多模态图片/文件）
    if (oldVersion < 6) {
      await _migrateMessagesV6(db);
    }
    // version 6 -> 7：会话级惩罚参数（R14）+ 主动任务执行日志（R16）
    if (oldVersion < 7) {
      await _migrateV7(db);
    }
    // version 8 -> 9：conversations 幂等补齐归档列（archived 等）
    // 旧库升级时曾因缺少该列报 no such column: archived，须将版本抬到 9
    // 才能让已处于 version 8 的库再次触发迁移。
    if (oldVersion < 9) {
      await _migrateV9(db);
    }
    // version 9 -> 10：api_configs 增加收藏列（R22 模型收藏，收藏项置顶）
    if (oldVersion < 10) {
      await _migrateV10(db);
    }
    // version 10 -> 11：messages 增加 duration_ms 列（性能图表耗时统计）
    if (oldVersion < 11) {
      await _migrateV11(db);
    }
    // version 11 -> 12：外置记忆库 memories 表（手动收藏 + 自动整理）
    if (oldVersion < 12) {
      await _migrateV12(db);
    }
    // version 12 -> 13：conversations 增加上下文压缩摘要三列
    if (oldVersion < 13) {
      await _migrateV13(db);
    }
    // version 13 -> 14：conversations 增加跨端同步唯一标识 sync_uuid
    if (oldVersion < 14) {
      await _migrateV14(db);
    }
    // version 14 -> 15：conversations 增加软删除时间戳 deleted_at（同步传播删除）
    if (oldVersion < 15) {
      await _migrateV15(db);
    }
    // version 15 -> 16：messages_fts 全文索引（FTS5 trigram，降级安全）
    if (oldVersion < 16) {
      await _createMessagesFts(db);
    }
    // version 16 -> 17：memories.conversation_id 改为可空以支持跨会话全局记忆
    if (oldVersion < 17) {
      await _migrateV17(db);
    }
  }

  /// version 16 -> 17 迁移：重建 `memories` 表使 `conversation_id` 允许为 NULL
  /// （NULL 表示全局记忆），幂等保留全部既有记录与索引。
  Future<void> _migrateV17(Database db) async {
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'memories'");
    if (tables.isEmpty) {
      await _createMemoriesTable(db);
      return;
    }
    final cols = await db.rawQuery('PRAGMA table_info(memories)');
    final convCol = cols.where((c) => c['name'] == 'conversation_id');
    if (convCol.isEmpty || (convCol.first['notnull'] as int? ?? 0) == 0) {
      return; // 已可空，幂等跳过
    }
    await db.execute('''
      CREATE TABLE memories_v17 (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        conversation_id   INTEGER,
        content           TEXT NOT NULL,
        kind              TEXT NOT NULL DEFAULT 'manual',
        source_message_id INTEGER,
        pinned            INTEGER NOT NULL DEFAULT 0,
        created_at        INTEGER NOT NULL,
        updated_at        INTEGER NOT NULL
      )
    ''');
    await db.execute('''
      INSERT INTO memories_v17
        (id, conversation_id, content, kind, source_message_id, pinned, created_at, updated_at)
      SELECT id, conversation_id, content, kind, source_message_id, pinned, created_at, updated_at
      FROM memories
    ''');
    await db.execute('DROP TABLE memories');
    await db.execute('ALTER TABLE memories_v17 RENAME TO memories');
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_memories_conv
      ON memories(conversation_id, updated_at DESC)
    ''');
  }

  /// 创建 messages_fts 全文索引与增量维护触发器；若平台 SQLite 未编译 FTS5
  /// 或 trigram 分词器，静默跳过，查询层自动回退到 LIKE。
  Future<void> _createMessagesFts(Database db) async {
    try {
      final tables = await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'messages'");
      if (tables.isEmpty) return;
      await db.execute('''
        CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts
        USING fts5(content, content='messages', content_rowid='id', tokenize='trigram')
      ''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS messages_fts_ai AFTER INSERT ON messages BEGIN
          INSERT INTO messages_fts(rowid, content) VALUES (new.id, new.content);
        END
      ''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS messages_fts_ad AFTER DELETE ON messages BEGIN
          INSERT INTO messages_fts(messages_fts, rowid, content) VALUES ('delete', old.id, old.content);
        END
      ''');
      await db.execute('''
        CREATE TRIGGER IF NOT EXISTS messages_fts_au AFTER UPDATE ON messages BEGIN
          INSERT INTO messages_fts(messages_fts, rowid, content) VALUES ('delete', old.id, old.content);
          INSERT INTO messages_fts(rowid, content) VALUES (new.id, new.content);
        END
      ''');
      await db.execute(
          "INSERT INTO messages_fts(messages_fts) VALUES ('rebuild')");
    } catch (_) {
      // 不支持 FTS5 trigram 时静默降级
    }
  }

  /// version 14 -> 15 迁移：`conversations` 幂等补齐 `deleted_at` 列。
  Future<void> _migrateV15(Database db) async {
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversations'");
    if (tables.isEmpty) return;
    final cols = await db.rawQuery('PRAGMA table_info(conversations)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('deleted_at')) {
      await db.execute('ALTER TABLE conversations ADD COLUMN deleted_at INTEGER');
    }
  }

  /// version 13 -> 14 迁移：`conversations` 幂等补齐 `sync_uuid` 列与唯一索引，
  /// 并为历史会话回填 UUID，避免局域网双端同步时自增 id 撞号。
  Future<void> _migrateV14(Database db) async {
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversations'");
    if (tables.isEmpty) return;
    final cols = await db.rawQuery('PRAGMA table_info(conversations)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('sync_uuid')) {
      await db.execute('ALTER TABLE conversations ADD COLUMN sync_uuid TEXT');
    }
    final rows = await db.query(
      'conversations',
      columns: ['id'],
      where: "sync_uuid IS NULL OR sync_uuid = ''",
    );
    const uuidGen = Uuid();
    for (final row in rows) {
      await db.update(
        'conversations',
        {'sync_uuid': uuidGen.v4()},
        where: 'id = ?',
        whereArgs: [row['id']],
      );
    }
    await db.execute(
        'CREATE UNIQUE INDEX IF NOT EXISTS idx_conversations_sync_uuid ON conversations(sync_uuid)');
  }

  /// version 12 -> 13 迁移：`conversations` 幂等补齐上下文压缩摘要列
  /// （context_summary / context_summary_upto_id / context_summary_updated_at）。
  /// 对齐 _onCreate 中 version 13 的完整 schema；老会话三列为 NULL，
  /// 视为「尚未压缩」，请求组装时正常走全量历史。
  Future<void> _migrateV13(Database db) async {
    // 表不存在时（异常残缺库 / 迁移链单元测试的最小库）直接跳过，
    // 由 _onCreate 或后续建表负责完整 schema，避免 ALTER 抛错中断迁移链。
    final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'conversations'");
    if (tables.isEmpty) return;
    final cols = await db.rawQuery('PRAGMA table_info(conversations)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('context_summary')) {
      await db.execute('ALTER TABLE conversations ADD COLUMN context_summary TEXT');
    }
    if (!existing.contains('context_summary_upto_id')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN context_summary_upto_id INTEGER');
    }
    if (!existing.contains('context_summary_updated_at')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN context_summary_updated_at INTEGER');
    }
  }

  /// version 11 -> 12 迁移：新建 `memories` 记忆库表。
  /// 对齐 _onCreate 中 version 12 的完整 schema（幂等建表 + 索引）。
  Future<void> _migrateV12(Database db) async {
    await _createMemoriesTable(db);
  }

  /// version 10 -> 11 迁移：`messages` 幂等补齐 `duration_ms` 列。
  /// 对齐 _onCreate 中 version 11 的完整 schema（性能图表按消息耗时聚合，
  /// 老库升级缺失该列会抛 no such column: duration_ms）。
  Future<void> _migrateV11(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(messages)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('duration_ms')) {
      await db.execute('ALTER TABLE messages ADD COLUMN duration_ms INTEGER');
    }
  }

  /// version 9 -> 10 迁移：`api_configs` 幂等补齐收藏列（R22）。
  /// 收藏项在配置列表顶部展示（favorite DESC），便于快速切换。
  Future<void> _migrateV10(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(api_configs)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('favorite')) {
      await db.execute(
          'ALTER TABLE api_configs ADD COLUMN favorite INTEGER NOT NULL DEFAULT 0');
    }
  }

  /// version 8 -> 9 迁移：`conversations` 幂等补齐缺失列。
  /// 对齐 _onCreate 中 version 9 的完整 schema：
  /// - `archived`（会话归档，NOT NULL DEFAULT 0）
  /// - `prompt_template_id`（提示词模板）
  /// - `frequency_penalty` / `presence_penalty`（R14，v7 已加，此处幂等兜底）
  Future<void> _migrateV9(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(conversations)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('archived')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN archived INTEGER NOT NULL DEFAULT 0');
    }
    if (!existing.contains('prompt_template_id')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN prompt_template_id INTEGER');
    }
    if (!existing.contains('frequency_penalty')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN frequency_penalty REAL');
    }
    if (!existing.contains('presence_penalty')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN presence_penalty REAL');
    }
  }

  /// version 6 -> 7 迁移（R14 / R16）：
  /// - `conversations` 追加 `frequency_penalty` / `presence_penalty` 列
  ///   （会话级覆盖全局默认，NULL 表示跟随全局设置）；
  /// - 新建 `execution_logs` 表（主动消息任务执行日志，PRD 5.5）。
  Future<void> _migrateV7(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(conversations)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('frequency_penalty')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN frequency_penalty REAL');
    }
    if (!existing.contains('presence_penalty')) {
      await db.execute(
          'ALTER TABLE conversations ADD COLUMN presence_penalty REAL');
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS execution_logs (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        task_id    INTEGER NOT NULL,
        run_at     INTEGER NOT NULL,
        status     TEXT NOT NULL,
        summary    TEXT NOT NULL,
        created_at INTEGER NOT NULL
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_execution_logs_task ON execution_logs(task_id, run_at DESC)');
  }

  /// version 5 -> 6 迁移：`messages` 追加 `attachments` TEXT 列
  /// （R9 消息附件 JSON：type/name/mime/size/data_base64/text_preview）。
  Future<void> _migrateMessagesV6(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(messages)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('attachments')) {
      await db.execute('ALTER TABLE messages ADD COLUMN attachments TEXT');
    }
  }

  /// version 3 -> 4 迁移：
  /// - `messages` 追加 `reasoning_content` / `reasoning_duration_ms` /
  ///   `reasoning_tokens` / `cached_tokens` 四列（幂等，旧数据为 NULL，
  ///   模型层 fromMap 归一化兼容）；
  /// - 新建 `cache_hits` 表（设置页「命中缓存」列表 / 清空用）。
  Future<void> _migrateMessagesV4(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(messages)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('reasoning_content')) {
      await db.execute('ALTER TABLE messages ADD COLUMN reasoning_content TEXT');
    }
    if (!existing.contains('reasoning_duration_ms')) {
      await db.execute(
          'ALTER TABLE messages ADD COLUMN reasoning_duration_ms INTEGER');
    }
    if (!existing.contains('reasoning_tokens')) {
      await db.execute(
          'ALTER TABLE messages ADD COLUMN reasoning_tokens INTEGER');
    }
    if (!existing.contains('cached_tokens')) {
      await db.execute('ALTER TABLE messages ADD COLUMN cached_tokens INTEGER');
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS cache_hits (
        id                INTEGER PRIMARY KEY AUTOINCREMENT,
        model_id          TEXT,
        cached_tokens     INTEGER NOT NULL DEFAULT 0,
        prompt_tokens     INTEGER,
        completion_tokens INTEGER,
        created_at        INTEGER NOT NULL
      )
    ''');
    await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_cache_hits_created ON cache_hits(created_at DESC)');
  }

  /// version 2 -> 3 迁移：
  /// - `active_tasks` 追加 `quiet_start` / `quiet_end`（HH:mm，可空）；
  /// - 旧枚举 `app_internal` 统一改写为 `chat`（delivery 枚举收敛为
  ///   chat / notification / both，默认 both）。
  Future<void> _migrateActiveTasksV3(Database db) async {
    final cols = await db.rawQuery('PRAGMA table_info(active_tasks)');
    final existing = cols.map((c) => c['name'] as String).toSet();
    if (!existing.contains('quiet_start')) {
      await db.execute('ALTER TABLE active_tasks ADD COLUMN quiet_start TEXT');
    }
    if (!existing.contains('quiet_end')) {
      await db.execute('ALTER TABLE active_tasks ADD COLUMN quiet_end TEXT');
    }
    await db.execute(
      "UPDATE active_tasks SET delivery = 'chat' WHERE delivery = 'app_internal'",
    );
  }

  // ---- 仓储实例 ----
  late final ActiveTaskRepository activeTaskRepository = ActiveTaskRepositoryImpl(this);
  late final ApiConfigRepository apiConfigRepository = ApiConfigRepositoryImpl(this);
  late final ConversationRepository conversationRepository = ConversationRepositoryImpl(this);
  late final MessageRepository messageRepository = MessageRepositoryImpl(this);
  late final MemoryRepository memoryRepository = MemoryRepositoryImpl(this);
  late final PromptTemplateRepository promptTemplateRepository = PromptTemplateRepositoryImpl(this);
  late final SettingsRepository settingsRepository = SettingsRepositoryImpl(this);
  late final DeviceRepository deviceRepository = DeviceRepositoryImpl(this);
  late final SyncCursorRepository syncCursorRepository = SyncCursorRepositoryImpl(this);
}
