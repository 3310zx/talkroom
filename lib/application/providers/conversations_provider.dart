import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils.dart';
import '../../domain/models/conversation.dart';
import '../../domain/repositories/conversation_repository.dart';
import 'database_provider.dart';
import 'local_server_provider.dart';
import 'memories_provider.dart';
import 'sync_provider.dart';
import 'cloud_sync_provider.dart';

/// 会话列表状态（PRD 2.2：conversationsProvider）。
final StateNotifierProvider<ConversationsNotifier, List<Conversation>>
    conversationsProvider =
    StateNotifierProvider<ConversationsNotifier, List<Conversation>>(
  (ref) => ConversationsNotifier(
    ref.watch(appDatabaseProvider).conversationRepository,
    onConversationDeleted: (id) async {
      try {
        await ref.read(appDatabaseProvider).memoryRepository.deleteByConversation(id);
        ref.invalidate(allMemoriesProvider);
      } catch (_) {}
    },
    onConversationChanged: (conversation) {
      final server = ref.read(localServerServiceProvider);
      if (server.isRunning && conversation != null) {
        unawaited(server.broadcastConversation(conversation));
      }
      ref.read(syncEngineProvider).triggerSoon();
      ref.read(cloudSyncServiceProvider).triggerSoon();
    },
  ),
);

class ConversationsNotifier extends StateNotifier<List<Conversation>> {
  ConversationsNotifier(
    this._repository, {
    void Function(Conversation? conversation)? onConversationChanged,
    Future<void> Function(int id)? onConversationDeleted,
  })  : _onConversationChanged = onConversationChanged,
        _onConversationDeleted = onConversationDeleted,
        super(const []);

  final ConversationRepository _repository;
  final void Function(Conversation? conversation)? _onConversationChanged;
  final Future<void> Function(int id)? _onConversationDeleted;

  /// 公开只读快照（H1：页面 dispose 后通过缓存的 Notifier 读取当前状态，
  /// 避免直接访问受保护的 state 成员）。
  List<Conversation> get snapshot => state;

  Future<void> load() async {
    final rows = await _repository.getAll();
    // v1.2.20：惰性清洗存量脏数据 —— 历史版本导入/生成时可能写入以换行
    // 或不可见字符开头/包含的 title、last_message，渲染层直接展示会出现
    // 「标题空白、摘要只剩日期」。这里统一清洗后展示，并将变化写回 DB
    // （直接写仓储避免再次触发 load 造成递归；失败不影响本次展示）。
    var needWriteBack = false;
    final cleaned = <Conversation>[];
    for (final c in rows) {
      final title = cleanConversationText(c.title);
      final summary = cleanConversationText(c.lastMessage);
      final newTitle = title.isEmpty ? '未命名会话' : title;
      if (newTitle != c.title || summary != c.lastMessage) {
        needWriteBack = true;
        cleaned.add(c.copyWith(title: newTitle, lastMessage: summary));
      } else {
        cleaned.add(c);
      }
    }
    if (needWriteBack) {
      for (final c in cleaned) {
        try {
          await _repository.update(c);
        } catch (_) {
          // 写回失败不影响内存态展示。
        }
      }
    }
    state = cleaned;
  }

  Future<int> create({String title = '新会话'}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final id = await _repository.insert(
      Conversation(title: title, updatedAt: now, createdAt: now),
    );
    await load();
    final created = await _repository.getById(id);
    _onConversationChanged?.call(created);
    return id;
  }

  Future<void> update(Conversation conversation) async {
    await _repository.update(conversation);
    await load();
    _onConversationChanged?.call(conversation);
  }

  Future<void> delete(int id) async {
    final existing = await _repository.getById(id);
    if (existing != null) {
      final now = DateTime.now().millisecondsSinceEpoch;
      final deleted = existing.copyWith(deletedAt: now, updatedAt: now);
      await _repository.update(deleted);
      await _onConversationDeleted?.call(id);
      await load();
      _onConversationChanged?.call(deleted);
    } else {
      await _repository.delete(id);
      await _onConversationDeleted?.call(id);
      await load();
    }
  }

  /// 仅更新上下文压缩摘要三列（v1.2.25 / P1-02）。
  ///
  /// 不整行覆盖会话：DB 只写三列，内存态也只替换这三列，
  /// 避免把压缩期间并发修改的标题 / 最后消息 / 温度回退成旧值。
  /// [summary] 为 null 时表示清除摘要（同时清空游标与时间）。
  Future<void> updateContextSummary(
      int id, String? summary, int? uptoId, int? updatedAt) async {
    await _repository.updateContextSummary(id, summary, uptoId, updatedAt);
    final clearing = summary == null || summary.isEmpty;
    state = [
      for (final c in state)
        if (c.id == id)
          c.copyWith(
            contextSummary: clearing ? null : summary,
            contextSummaryUptoId: clearing ? null : uptoId,
            contextSummaryUpdatedAt: clearing ? null : updatedAt,
            clearContextSummary: clearing,
          )
        else
          c,
    ];
  }

  Future<void> togglePinned(Conversation conversation) async {
    await update(conversation.copyWith(pinned: !conversation.pinned));
  }

  /// 归档 / 恢复会话（R10：归档会话移入归档列表，可从归档恢复）。
  Future<void> toggleArchive(Conversation conversation) async {
    await update(conversation.copyWith(archived: !conversation.archived));
  }

  /// 重命名会话标题（R10）。
  Future<void> rename(Conversation conversation, String newTitle) async {
    final title = newTitle.trim();
    if (title.isEmpty) return;
    await update(conversation.copyWith(title: title));
  }

  /// 设置会话默认 System Prompt 模板（R13；templateId 为 null 表示跟随全局设置）。
  Future<void> setPromptTemplate(Conversation conversation, int? templateId) async {
    await update(conversation.copyWith(promptTemplateId: templateId));
  }
}
