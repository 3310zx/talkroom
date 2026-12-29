import '../../domain/models/conversation.dart';
import '../../domain/models/message.dart';

/// 局域网同步消息的 JSON 序列化（PRD 第 7 章，服务端/客户端共用）。
///
/// 字段名与数据库列名一致（snake_case），时间一律毫秒时间戳。
/// v2 新增可选字段：
/// - `conversation_sync_uuid`：跨端稳定会话标识，避免本地自增 id 冲突；
/// - `attachments`：图片/文件附件 JSON 数组。
Map<String, Object?> toSyncJson(
  ChatMessage m, {
  String? conversationSyncUuid,
}) {
  return {
    'conversation_id': m.conversationId,
    if (conversationSyncUuid != null && conversationSyncUuid.isNotEmpty)
      'conversation_sync_uuid': conversationSyncUuid,
    'role': m.role,
    'content': m.content,
    'content_type': m.contentType,
    'status': m.status,
    'model_id': m.modelId,
    'prompt_tokens': m.promptTokens,
    'completion_tokens': m.completionTokens,
    'reasoning_content': m.reasoningContent,
    'reasoning_duration_ms': m.reasoningDurationMs,
    'reasoning_tokens': m.reasoningTokens,
    'cached_tokens': m.cachedTokens,
    'duration_ms': m.durationMs,
    'error_message': m.errorMessage,
    if (m.attachments.isNotEmpty)
      'attachments': m.attachments.map((a) => a.toMap()).toList(),
    'device_id': m.deviceId,
    'server_id': m.serverId,
    'created_at': m.createdAt,
    'updated_at': m.updatedAt,
  };
}

ChatMessage fromSyncJson(Map<String, Object?> map) {
  final rawAttachments = map['attachments'];
  final attachments = rawAttachments is List
      ? rawAttachments
          .whereType<Map>()
          .map((e) => MessageAttachment.fromMap(e.cast<String, Object?>()))
          .toList()
      : (rawAttachments is String
          ? MessageAttachment.decodeList(rawAttachments)
          : const <MessageAttachment>[]);
  return ChatMessage(
    conversationId: map['conversation_id'] as int? ?? 0,
    role: map['role'] as String? ?? 'user',
    content: map['content'] as String? ?? '',
    contentType: map['content_type'] as String? ?? 'text',
    status: map['status'] as String? ?? 'done',
    modelId: map['model_id'] as String?,
    promptTokens: map['prompt_tokens'] as int?,
    completionTokens: map['completion_tokens'] as int?,
    reasoningContent: map['reasoning_content'] as String?,
    reasoningDurationMs: map['reasoning_duration_ms'] as int?,
    reasoningTokens: map['reasoning_tokens'] as int?,
    cachedTokens: map['cached_tokens'] as int?,
    durationMs: map['duration_ms'] as int?,
    errorMessage: map['error_message'] as String?,
    attachments: attachments,
    deviceId: map['device_id'] as String?,
    serverId: map['server_id'] as int?,
    createdAt: map['created_at'] as int? ?? 0,
    updatedAt: map['updated_at'] as int?,
  );
}

/// 局域网同步会话元数据 JSON 序列化（v2）。
Map<String, Object?> conversationToSyncJson(Conversation c) {
  return {
    'sync_uuid': c.syncUuid,
    'deleted_at': c.deletedAt,
    'title': c.title,
    'model_id': c.modelId,
    'system_prompt': c.systemPrompt,
    'temperature': c.temperature,
    'max_tokens': c.maxTokens,
    'top_p': c.topP,
    'frequency_penalty': c.frequencyPenalty,
    'presence_penalty': c.presencePenalty,
    'pinned': c.pinned,
    'archived': c.archived,
    'last_message': c.lastMessage,
    'updated_at': c.updatedAt,
    'created_at': c.createdAt,
  };
}

Conversation conversationFromSyncJson(Map<String, Object?> map) {
  return Conversation(
    syncUuid: map['sync_uuid'] as String?,
    deletedAt: (map['deleted_at'] as num?)?.toInt(),
    title: map['title'] as String? ?? '新会话',
    modelId: map['model_id'] as String?,
    systemPrompt: map['system_prompt'] as String?,
    temperature: (map['temperature'] as num?)?.toDouble(),
    maxTokens: map['max_tokens'] as int?,
    topP: (map['top_p'] as num?)?.toDouble(),
    frequencyPenalty: (map['frequency_penalty'] as num?)?.toDouble(),
    presencePenalty: (map['presence_penalty'] as num?)?.toDouble(),
    pinned: map['pinned'] == true || map['pinned'] == 1,
    archived: map['archived'] == true || map['archived'] == 1,
    lastMessage: map['last_message'] as String? ?? '',
    updatedAt: map['updated_at'] as int? ?? 0,
    createdAt: map['created_at'] as int? ?? 0,
  );
}
