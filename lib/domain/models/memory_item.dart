/// 记忆条目（外置记忆库，version 12 建表，version 17 起支持跨会话全局记忆）。
///
/// - 归属：`conversationId == null` 表示跨会话「全局记忆」，非空表示归属指定会话；
/// - 来源：`kind == 'manual'` 手动收藏，`kind == 'auto'` 自动整理 / AI 自动记忆；
/// - 独立于消息：`source_message_id` 仅作溯源，源消息删除后记忆仍保留；
/// - 置顶：`pinned == 1` 的记忆在注入与列表排序中优先。
class MemoryItem {
  final int? id;
  final int? conversationId;
  final String content;
  final String kind; // 'manual' | 'auto'
  final int? sourceMessageId;
  final bool pinned;
  final int createdAt; // 毫秒时间戳
  final int updatedAt; // 毫秒时间戳

  const MemoryItem({
    this.id,
    this.conversationId,
    required this.content,
    this.kind = 'manual',
    this.sourceMessageId,
    this.pinned = false,
    required this.createdAt,
    required this.updatedAt,
  });

  /// 是否为跨会话全局记忆（类似 GPT 官端 Saved Memories）。
  bool get isGlobal => conversationId == null;

  /// 中文来源标签（记忆库列表 / 详情面板展示）。
  String get kindLabel => kind == 'auto' ? '自动整理' : '手动收藏';

  MemoryItem copyWith({
    int? id,
    int? conversationId,
    bool clearConversationId = false,
    String? content,
    String? kind,
    int? sourceMessageId,
    bool? pinned,
    int? createdAt,
    int? updatedAt,
  }) {
    return MemoryItem(
      id: id ?? this.id,
      conversationId:
          clearConversationId ? null : (conversationId ?? this.conversationId),
      content: content ?? this.content,
      kind: kind ?? this.kind,
      sourceMessageId: sourceMessageId ?? this.sourceMessageId,
      pinned: pinned ?? this.pinned,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory MemoryItem.fromMap(Map<String, Object?> map) {
    return MemoryItem(
      id: map['id'] as int?,
      conversationId: map['conversation_id'] as int?,
      content: map['content'] as String,
      kind: (map['kind'] as String?) ?? 'manual',
      sourceMessageId: map['source_message_id'] as int?,
      pinned: ((map['pinned'] as int?) ?? 0) == 1,
      createdAt: map['created_at'] as int,
      updatedAt: map['updated_at'] as int,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'id': id,
      'conversation_id': conversationId,
      'content': content,
      'kind': kind,
      'source_message_id': sourceMessageId,
      'pinned': pinned ? 1 : 0,
      'created_at': createdAt,
      'updated_at': updatedAt,
    };
  }
}
