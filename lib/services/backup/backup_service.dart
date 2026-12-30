import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../data/database/app_database.dart';
import '../../data/secure_storage/api_key_store.dart';
import '../../domain/models/api_config.dart';
import '../../domain/models/message.dart';
import '../../domain/repositories/active_task_repository.dart';
import '../../domain/repositories/api_config_repository.dart';
import '../../domain/repositories/conversation_repository.dart';
import '../../domain/repositories/message_repository.dart';
import '../../domain/repositories/prompt_template_repository.dart';
import '../../domain/repositories/settings_repository.dart';
import 'backup_models.dart';

/// 备份文件类型。
enum BackupFileType { talkroom, chatboxZip, unknown }

/// 单次解压/解析结果（避免先 detect 再 parse 对大 zip 解压两次）。
class BackupDetectResult {
  const BackupDetectResult({
    required this.type,
    this.talkroomData,
    this.chatboxData,
  });

  final BackupFileType type;
  final BackupData? talkroomData;
  final ChatboxZip? chatboxData;
}

/// 备份 / 导入核心服务（v1.2.14「数据备份」）。
///
/// 职责：
/// - [buildBackupJson]：从仓储收集数据生成 .talkroom-backup.json（Map）；
/// - [parseBackupJson]：解析自身备份 JSON → [BackupData]；
/// - [importBackup]：事务性写入（失败回滚、外键重映射、去重）；
/// - [parseChatboxZip] / [mapChatboxToBackup]：Chatbox 备份 zip 解析与归一化。
///
/// 安全约束（与任务指令一致）：
/// - 导出不落 API Key 真身（仅引用键），导入后手动重填；
/// - 同步凭据（sync_device_token / server_pair_code 等）排除导出与导入。
abstract final class BackupService {
  /// 导出时从 settings 剔除的键前缀（同步凭据/云同步端点/配对状态，导入后重新配置）。
  static const List<String> kExcludedSettingKeyPrefixes = [
    'sync_',
    'cloud_sync_',
    'server_pair_',
    'server_auto_',
    'server_last_',
    'reasoning_effort_conv_',
  ];

  /// 是否应剔除该 settings 键（同步凭据/状态）。
  static bool isExcludedSettingKey(String key) {
    for (final prefix in kExcludedSettingKeyPrefixes) {
      if (key.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 清理待导出/导入的 settings：
  /// - 剔除 [kExcludedSettingKeyPrefixes] 前缀键（含局域网同步与 Cloudflare 云同步）；
  /// - 对 `mcp_servers_json` 剥离明文 `bearer_token` 后保留服务配置骨架。
  static Map<String, String> sanitizeSettings(Map<String, String> settings) {
    final safe = <String, String>{};
    for (final entry in settings.entries) {
      if (isExcludedSettingKey(entry.key)) continue;
      if (entry.key == AppConstants.settingMcpServers) {
        final stripped = _stripMcpBearerTokens(entry.value);
        if (stripped != null) {
          safe[entry.key] = stripped;
        }
        continue;
      }
      safe[entry.key] = entry.value;
    }
    return safe;
  }

  /// 将 MCP 服务列表 JSON 中的 `bearer_token` 清空，避免备份泄漏明文密钥。
  static String? _stripMcpBearerTokens(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! List) return null;
      final sanitized = decoded.map((item) {
        if (item is Map) {
          final copy = Map<String, Object?>.from(item.cast<String, Object?>());
          copy['bearer_token'] = '';
          return copy;
        }
        return item;
      }).toList();
      return jsonEncode(sanitized);
    } catch (_) {
      return null;
    }
  }

  // ---------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------

  /// 从仓储收集全部可备份数据并组装为备份 JSON Map。
  ///
  /// - settings 剔除 [kExcludedSettingKeyPrefixes] 前缀键；
  /// - api_configs 仅保留配置与引用键（api_key_ref），不含密钥；
  /// - conversations 内联 messages（含图片附件 base64）；
  /// - active_tasks 原样保存（含 api_config_id 引用，导入时重映射）。
  static Future<Map<String, dynamic>> buildBackupJson({
    required SettingsRepository settingsRepository,
    required ApiConfigRepository apiConfigRepository,
    required ConversationRepository conversationRepository,
    required MessageRepository messageRepository,
    required PromptTemplateRepository promptTemplateRepository,
    required ActiveTaskRepository activeTaskRepository,
    String appVersion = AppConstants.appVersion,
  }) async {
    final settings = await settingsRepository.getAll();
    final safeSettings = sanitizeSettings(settings);

    final apiConfigs = await apiConfigRepository.getAll();
    final templates = await promptTemplateRepository.getAll();
    final conversations = await conversationRepository.getAll();
    final tasks = await activeTaskRepository.getAll();

    final backupConvos = <BackupConversation>[];
    for (final c in conversations) {
      final msgs = await messageRepository.listByConversation(c.id!);
      backupConvos.add(
        BackupConversation(
          refId: c.id,
          title: c.title,
          apiConfigRef: c.apiConfigId,
          modelId: c.modelId,
          systemPrompt: c.systemPrompt,
          temperature: c.temperature,
          maxTokens: c.maxTokens,
          topP: c.topP,
          frequencyPenalty: c.frequencyPenalty,
          presencePenalty: c.presencePenalty,
          pinned: c.pinned,
          archived: c.archived,
          promptTemplateRef: c.promptTemplateId,
          lastMessage: c.lastMessage,
          updatedAt: c.updatedAt,
          createdAt: c.createdAt,
          // v1.2.25（P2-07）：导出压缩摘要三列，避免恢复后历史全量重发。
          contextSummary: c.contextSummary,
          contextSummaryUptoId: c.contextSummaryUptoId,
          contextSummaryUpdatedAt: c.contextSummaryUpdatedAt,
          messages: msgs
              .map(
                (m) => BackupMessage(
                  refId: m.id,
                  role: m.role,
                  content: m.content,
                  contentType: m.contentType,
                  status: m.status,
                  modelId: m.modelId,
                  promptTokens: m.promptTokens,
                  completionTokens: m.completionTokens,
                  errorMessage: m.errorMessage,
                  createdAt: m.createdAt,
                  attachments: m.attachments,
                  reasoningContent: m.reasoningContent,
                  reasoningDurationMs: m.reasoningDurationMs,
                  reasoningTokens: m.reasoningTokens,
                  cachedTokens: m.cachedTokens,
                ),
              )
              .toList(),
        ),
      );
    }

    return BackupData(
      appVersion: appVersion,
      exportedAt: DateTime.now().millisecondsSinceEpoch,
      settings: safeSettings,
      apiConfigs: apiConfigs
          .map(
            (c) => BackupApiConfig(
              refId: c.id,
              name: c.name,
              baseUrl: c.baseUrl,
              apiKeyRef: c.apiKeyRef,
              modelIds: c.modelIds,
              enabled: c.enabled,
              createdAt: c.createdAt,
              updatedAt: c.updatedAt,
            ),
          )
          .toList(),
      promptTemplates: templates
          .map(
            (t) => BackupPromptTemplate(
              refId: t.id,
              name: t.name,
              content: t.content,
              builtin: t.builtin,
              createdAt: t.createdAt,
            ),
          )
          .toList(),
      conversations: backupConvos,
      activeTasks: tasks
          .map(
            (t) => BackupActiveTask(
              refId: t.id,
              taskName: t.taskName,
              taskType: t.taskType,
              scheduleData: t.scheduleData,
              prompt: t.prompt,
              apiConfigRef: t.apiConfigId,
              modelId: t.modelId,
              targetConversationRef: t.targetConversationId,
              delivery: t.delivery,
              quietStart: t.quietStart,
              quietEnd: t.quietEnd,
              enabled: t.enabled,
              nextRunAt: t.nextRunAt,
              lastRunAt: t.lastRunAt,
              lastStatus: t.lastStatus,
              createdAt: t.createdAt,
            ),
          )
          .toList(),
    ).toJson();
  }

  // ---------------------------------------------------------------
  // 解析
  // ---------------------------------------------------------------

  /// 解析自身备份 JSON；结构非法抛出 [FormatException]。
  static BackupData parseBackupJson(String jsonText) {
    final root = jsonDecode(jsonText);
    if (root is! Map<String, dynamic>) {
      throw const FormatException('备份文件不是有效的 JSON 对象');
    }
    return BackupData.fromJson(root);
  }

  /// 单次检测并解析备份字节（对大 Chatbox zip 只解压一次，适合放入 Isolate 执行）。
  static BackupDetectResult detectAndParseBackup(
    List<int> bytes, {
    String? fileName,
  }) {
    final lower = fileName?.toLowerCase() ?? '';
    if (lower.endsWith(kBackupFileSuffix)) {
      return BackupDetectResult(
        type: BackupFileType.talkroom,
        talkroomData: parseBackupJson(decodeUtf8(bytes)),
      );
    }
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      try {
        final archive = ZipDecoder().decodeBytes(bytes);
        var isChatbox = false;
        for (final f in archive.files) {
          final name = f.name;
          if (name.startsWith('sessions/') &&
              (name.endsWith('/session.json') || name.endsWith('.jsonl'))) {
            isChatbox = true;
            break;
          }
          if (name == 'manifest.json' && f.isFile) {
            try {
              final root = jsonDecode(decodeUtf8(f.content as List<int>));
              if (root is Map<String, dynamic> &&
                  root['format'] == 'chatbox-backup') {
                isChatbox = true;
                break;
              }
            } catch (_) {}
          }
        }
        if (isChatbox) {
          return BackupDetectResult(
            type: BackupFileType.chatboxZip,
            chatboxData: _parseChatboxArchive(archive),
          );
        }
      } catch (_) {
        // 解析失败按 unknown 处理
      }
      return const BackupDetectResult(type: BackupFileType.unknown);
    }
    try {
      final text = decodeUtf8(bytes);
      final root = jsonDecode(text);
      if (root is Map<String, dynamic> &&
          root['schema_version'] is int &&
          root['data'] is Map) {
        return BackupDetectResult(
          type: BackupFileType.talkroom,
          talkroomData: BackupData.fromJson(root),
        );
      }
    } catch (_) {
      // 非 JSON
    }
    return const BackupDetectResult(type: BackupFileType.unknown);
  }

  /// 检测备份文件类型。
  static BackupFileType detectBackupType(List<int> bytes, {String? fileName}) {
    final lower = fileName?.toLowerCase() ?? '';
    if (lower.endsWith(kBackupFileSuffix)) return BackupFileType.talkroom;
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      // ZIP 魔数：兼容旧版 sessions/<uuid>/session.json 与新版 v3（manifest.json / sessions/*.jsonl）
      try {
        final archive = ZipDecoder().decodeBytes(bytes);
        for (final f in archive.files) {
          final name = f.name;
          if (name.startsWith('sessions/') &&
              (name.endsWith('/session.json') || name.endsWith('.jsonl'))) {
            return BackupFileType.chatboxZip;
          }
          if (name == 'manifest.json' && f.isFile) {
            try {
              final root = jsonDecode(decodeUtf8(f.content as List<int>));
              if (root is Map<String, dynamic> &&
                  root['format'] == 'chatbox-backup') {
                return BackupFileType.chatboxZip;
              }
            } catch (_) {
              // manifest.json 解析失败继续检查其他条目
            }
          }
        }
      } catch (_) {
        // 解析失败按 unknown 处理
      }
      return BackupFileType.unknown;
    }
    // 尝试解析为自身备份 JSON
    try {
      final text = decodeUtf8(bytes);
      final root = jsonDecode(text);
      if (root is Map<String, dynamic> &&
          root['schema_version'] is int &&
          root['data'] is Map) {
        return BackupFileType.talkroom;
      }
    } catch (_) {
      // 非 JSON
    }
    return BackupFileType.unknown;
  }

  /// Chatbox 备份 zip 解析（字段级；绝不含 apiKey 真身，仅 provider 名）。
  ///
  /// 兼容：
  /// - 旧版（v1/v2）：`sessions/<uuid>/session.json`；
  /// - 新版（formatVersion 3，`layout: "rows"`）：`sessions/<uuid>.jsonl`
  ///   （按 `thread.rootMessageId -> activeChildId` 还原当前主分支线性消息）。
  static ChatboxZip parseChatboxZip(List<int> bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    return _parseChatboxArchive(archive);
  }

  static const int _maxResourceImageBytes = 5 * 1024 * 1024;
  static const int _maxResourceTextChars = 100000;

  static ChatboxZip _parseChatboxArchive(Archive archive) {
    final sessions = <ChatboxSession>[];
    final providers = <String>{};
    final modelIds = <String>{};
    final copilots = <ChatboxCopilot>[];
    final agentMemories = <ChatboxMemoryEntry>[];
    String? agentSoul;
    int? formatVersion;

    // 预索引全部条目并解析 resources.jsonl / copilots.json / session-settings.json
    final filesByName = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (file.isFile) filesByName[file.name] = file;
    }

    final resourcesById = <String, Map<String, dynamic>>{};
    final resIndexFile = filesByName['resources.jsonl'];
    if (resIndexFile != null) {
      try {
        final text = decodeUtf8(resIndexFile.content as List<int>);
        for (final rawLine in const LineSplitter().convert(text)) {
          final line = rawLine.trim();
          if (line.isEmpty) continue;
          final obj = jsonDecode(line);
          if (obj is Map<String, dynamic>) {
            final rid = _stringOrNull(obj['resourceId']);
            if (rid != null && rid.isNotEmpty) {
              resourcesById[rid] = obj;
            }
          }
        }
      } catch (_) {}
    }

    final copilotsFile = filesByName['copilots.json'];
    if (copilotsFile != null) {
      try {
        final decoded = jsonDecode(decodeUtf8(copilotsFile.content as List<int>));
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! Map<String, dynamic>) continue;
            final name = _stringOrNull(item['name'])?.trim() ?? '';
            final prompt = _stringOrNull(item['prompt'])?.trim() ?? '';
            if (name.isEmpty || prompt.isEmpty) continue;
            copilots.add(ChatboxCopilot(
              name: name,
              prompt: prompt,
              createdAt: (item['createdAt'] as num?)?.toInt() ?? 0,
            ));
          }
        }
      } catch (_) {}
    }

    final sessionSettingsFile = filesByName['session-settings.json'];
    if (sessionSettingsFile != null) {
      try {
        final decoded =
            jsonDecode(decodeUtf8(sessionSettingsFile.content as List<int>));
        if (decoded is Map<String, dynamic>) {
          final rawMemories = decoded['agent-memories'];
          if (rawMemories is List) {
            for (final item in rawMemories) {
              if (item is! Map<String, dynamic>) continue;
              final content = _stringOrNull(item['content'])?.trim() ?? '';
              if (content.isEmpty) continue;
              agentMemories.add(ChatboxMemoryEntry(
                content: content,
                createdAt: (item['createdAt'] as num?)?.toInt() ?? 0,
              ));
            }
          }
          final rawSoul = decoded['agent-soul'];
          if (rawSoul is Map<String, dynamic>) {
            final soulContent = _stringOrNull(rawSoul['content'])?.trim() ?? '';
            if (soulContent.isNotEmpty) {
              agentSoul = soulContent;
            }
          }
        }
      } catch (_) {}
    }

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = file.name;
      if (name == 'manifest.json') {
        try {
          final root = jsonDecode(decodeUtf8(file.content as List<int>));
          if (root is Map<String, dynamic>) {
            formatVersion = (root['formatVersion'] as num?)?.toInt();
          }
        } catch (_) {
          // manifest.json 解析失败不阻塞整体
        }
        continue;
      }
      if (name == 'settings.json') {
        try {
          final root = jsonDecode(decodeUtf8(file.content as List<int>));
          if (root is Map<String, dynamic>) {
            final providersMap = root['providers'];
            if (providersMap is Map<String, dynamic>) {
              // 仅取 provider 键名，绝不外露 apiKey 值
              providers.addAll(providersMap.keys);
            }
          }
        } catch (_) {
          // settings.json 解析失败不阻塞整体
        }
        continue;
      }
      if (!name.startsWith('sessions/')) continue;

      ChatboxSession? session;
      if (name.endsWith('/session.json')) {
        try {
          final root = jsonDecode(decodeUtf8(file.content as List<int>));
          if (root is Map<String, dynamic>) {
            session = _parseChatboxSession(
              root,
              resourcesById: resourcesById,
              filesByName: filesByName,
            );
          }
        } catch (_) {
          // 单个会话解析失败跳过
        }
      } else if (name.endsWith('.jsonl')) {
        try {
          final text = decodeUtf8(file.content as List<int>);
          session = _parseChatboxSessionJsonl(
            text,
            resourcesById: resourcesById,
            filesByName: filesByName,
          );
        } catch (_) {
          // 单个会话解析失败跳过
        }
      }

      if (session == null) continue;
      sessions.add(session);
      if (session.provider != null && session.provider!.isNotEmpty) {
        providers.add(session.provider!);
      }
      if (session.modelId != null && session.modelId!.isNotEmpty) {
        modelIds.add(session.modelId!);
      }
    }

    sessions.sort((a, b) {
      final aTs = a.createdMs ?? 0;
      final bTs = b.createdMs ?? 0;
      return aTs.compareTo(bTs);
    });

    return ChatboxZip(
      sessions: sessions,
      providers: providers,
      modelIds: modelIds,
      formatVersion: formatVersion,
      copilots: copilots,
      agentMemories: agentMemories,
      agentSoul: agentSoul,
    );
  }

  /// 仅当值为 [String] 时返回，否则 null（防御 Chatbox 个别字段类型异常导致
  /// `as String?` 抛 TypeError 而整条会话被跳过）。
  static String? _stringOrNull(Object? value) => value is String ? value : null;

  /// 解析 Chatbox 会话标题，规则（按优先级）：
  /// 1. `name`，trim 后非空则取之（真实备份存在 name 以 `\n` 开头的脏数据，
  ///    若未 trim，会话列表单行渲染会因首行为空而显示空白标题）；
  /// 2. `threadName`，同样 trim；
  /// 3. `topics[].title`（Chatbox 话题模式：标题可能存于当前话题而非会话名），
  ///    取首个 trim 后非空的话题标题；
  /// 4. 「未命名会话」（uuid 对用户无意义，不作为兜底标题）。
  static String _resolveChatboxTitle(Map<String, dynamic> root) {
    final name = _stringOrNull(root['name'])?.trim() ?? '';
    if (name.isNotEmpty) return name;
    final thread = _stringOrNull(root['threadName'])?.trim() ?? '';
    if (thread.isNotEmpty) return thread;
    final topics = root['topics'];
    if (topics is List) {
      for (final topic in topics) {
        if (topic is! Map<String, dynamic>) continue;
        final topicTitle = _stringOrNull(topic['title'])?.trim() ?? '';
        if (topicTitle.isNotEmpty) return topicTitle;
      }
    }
    return '未命名会话';
  }

  static ChatboxSession _parseChatboxSession(
    Map<String, dynamic> root, {
    Map<String, Map<String, dynamic>> resourcesById = const {},
    Map<String, ArchiveFile> filesByName = const {},
  }) {
    final id = _stringOrNull(root['id']) ?? '';
    final title = _resolveChatboxTitle(root);

    final settingsMap = root['settings'];
    String? provider;
    String? modelId;
    double? temperature;
    int? maxContextMessageCount;
    if (settingsMap is Map<String, dynamic>) {
      provider = settingsMap['provider'] as String?;
      modelId = settingsMap['modelId'] as String?;
      temperature = (settingsMap['temperature'] as num?)?.toDouble();
      maxContextMessageCount =
          (settingsMap['maxContextMessageCount'] as num?)?.toInt();
    }

    final messages = <ChatboxMessage>[];
    final rawMessages = root['messages'];
    if (rawMessages is List) {
      for (final raw in rawMessages) {
        if (raw is! Map<String, dynamic>) continue;
        messages.add(_parseChatboxMessage(
          raw,
          resourcesById: resourcesById,
          filesByName: filesByName,
        ));
      }
      messages.sort((a, b) => a.timestampMs.compareTo(b.timestampMs));
    }

    return ChatboxSession(
      id: id,
      title: title,
      provider: provider,
      modelId: modelId,
      temperature: temperature,
      maxContextMessageCount: maxContextMessageCount,
      messages: messages,
      archived: root['archivedAt'] != null,
      pinned: root['starred'] == true,
    );
  }

  /// 解析新版 Chatbox formatVersion 3（`layout: "rows"`）的 `sessions/<uuid>.jsonl`。
  ///
  /// 每行记录类型为 `session` / `thread` / `message`：
  /// - `message` 行结构为两层嵌套（`row.message` 为树节点，`row.message.message` 为消息体）；
  /// - 优先从当前线程 `rootMessageId` 沿 `activeChildId` 还原主分支线性历史，
  ///   避免重新生成/编辑分支导致重复消息；链路缺失时退化为按时间排序。
  static ChatboxSession? _parseChatboxSessionJsonl(
    String jsonlText, {
    Map<String, Map<String, dynamic>> resourcesById = const {},
    Map<String, ArchiveFile> filesByName = const {},
  }) {
    Map<String, dynamic>? sessionMap;
    Map<String, dynamic>? metaMap;
    final threads = <Map<String, dynamic>>[];
    final nodesById = <String, Map<String, dynamic>>{};
    final allNodes = <Map<String, dynamic>>[];

    for (final rawLine in const LineSplitter().convert(jsonlText)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;
      final rowType = decoded['type'];
      if (rowType == 'session') {
        final s = decoded['session'];
        if (s is Map<String, dynamic>) {
          sessionMap = s;
        }
        final m = decoded['meta'];
        if (m is Map<String, dynamic>) {
          metaMap = m;
        }
      } else if (rowType == 'thread') {
        final t = decoded['thread'];
        if (t is Map<String, dynamic>) {
          threads.add(t);
        }
      } else if (rowType == 'message') {
        final node = decoded['message'];
        if (node is Map<String, dynamic>) {
          allNodes.add(node);
          final msgId = _stringOrNull(node['messageId']);
          if (msgId != null && msgId.isNotEmpty) {
            nodesById[msgId] = node;
          }
        }
      }
    }

    if (sessionMap == null) return null;

    final id = _stringOrNull(sessionMap['id']) ?? '';
    final activeThreadId = _stringOrNull(sessionMap['activeThreadId']);
    Map<String, dynamic>? activeThread;
    if (activeThreadId != null) {
      for (final t in threads) {
        if (_stringOrNull(t['threadId']) == activeThreadId) {
          activeThread = t;
          break;
        }
      }
    }
    activeThread ??= threads.isEmpty ? null : threads.first;

    final titleCandidate = _resolveChatboxTitle({
      'name': sessionMap['name'],
      'threadName': activeThread?['name'],
    });

    final settingsMap = sessionMap['settings'];
    String? provider;
    String? modelId;
    double? temperature;
    int? maxContextMessageCount;
    if (settingsMap is Map<String, dynamic>) {
      provider = _stringOrNull(settingsMap['provider']);
      modelId = _stringOrNull(settingsMap['modelId']);
      temperature = (settingsMap['temperature'] as num?)?.toDouble();
      maxContextMessageCount =
          (settingsMap['maxContextMessageCount'] as num?)?.toInt();
    }

    // 还原当前活跃分支消息链（防止把被重新生成/编辑掉的旧分支混入对话）。
    final orderedNodes = <Map<String, dynamic>>[];
    final rootMessageId = _stringOrNull(activeThread?['rootMessageId']);
    if (rootMessageId != null && nodesById.containsKey(rootMessageId)) {
      final seen = <String>{};
      String? cur = rootMessageId;
      while (cur != null && cur.isNotEmpty && seen.add(cur)) {
        final node = nodesById[cur];
        if (node == null) break;
        orderedNodes.add(node);
        cur = _stringOrNull(node['activeChildId']);
      }
    } else {
      orderedNodes.addAll(allNodes);
      orderedNodes.sort((a, b) {
        final aTs = (a['createdAt'] as num?)?.toInt() ?? 0;
        final bTs = (b['createdAt'] as num?)?.toInt() ?? 0;
        return aTs.compareTo(bTs);
      });
    }

    final messages = <ChatboxMessage>[];
    for (final node in orderedNodes) {
      final inner = node['message'];
      final rawMsg = inner is Map<String, dynamic> ? inner : node;
      final fallbackTs = (node['createdAt'] as num?)?.toInt() ?? 0;
      messages.add(_parseChatboxMessage(
        rawMsg,
        fallbackTimestampMs: fallbackTs,
        resourcesById: resourcesById,
        filesByName: filesByName,
      ));
    }

    final fallbackCreatedMs = (metaMap?['createdAt'] as num?)?.toInt() ??
        (activeThread?['createdAt'] as num?)?.toInt();

    return ChatboxSession(
      id: id,
      title: titleCandidate,
      provider: provider,
      modelId: modelId,
      temperature: temperature,
      maxContextMessageCount: maxContextMessageCount,
      messages: messages,
      archived: sessionMap['archivedAt'] != null,
      pinned: sessionMap['starred'] == true,
      fallbackCreatedMs: fallbackCreatedMs,
    );
  }

  static ChatboxMessage _parseChatboxMessage(
    Map<String, dynamic> raw, {
    int fallbackTimestampMs = 0,
    Map<String, Map<String, dynamic>> resourcesById = const {},
    Map<String, ArchiveFile> filesByName = const {},
  }) {
    final role = _stringOrNull(raw['role']) ?? 'user';
    final contentParts = raw['contentParts'];
    final texts = <String>[];
    final reasoning = <String>[];
    final attachments = <MessageAttachment>[];
    var hasPartText = false;
    var imagePartCount = 0;
    if (contentParts is List) {
      for (final part in contentParts) {
        if (part is! Map<String, dynamic>) continue;
        final type = _stringOrNull(part['type']);
        final text = part['text'];
        final textStr = text is String ? text : '';
        if (type == 'reasoning') {
          if (textStr.isNotEmpty) reasoning.add(textStr);
        } else if (type == 'tool-call') {
          final result = part['result'];
          if (result is String && result.isNotEmpty) {
            texts.add('[工具结果] $result');
          } else if (result is Map || result is List) {
            texts.add('[工具结果] ${jsonEncode(result)}');
          }
        } else if (type == 'image') {
          final storageKey = _stringOrNull(part['storageKey']);
          final resolved = storageKey != null
              ? _resolveImageAttachment(storageKey, resourcesById, filesByName)
              : null;
          if (resolved != null) {
            attachments.add(resolved);
          } else {
            // 无实体二进制的图片引用计入跳过统计
            imagePartCount++;
          }
        } else {
          // 'text' / 'info' 及其它类型按正文处理
          if (textStr.isNotEmpty) {
            texts.add(textStr);
            hasPartText = true;
          }
        }
      }
    }

    // 兼容部分旧/新消息把正文或思维链放在顶层字段的情况；
    // 用 hasPartText 判断，避免仅有 tool-call 结果时吞掉顶层正文。
    if (!hasPartText) {
      final topContent = _stringOrNull(raw['content']) ?? '';
      if (topContent.isNotEmpty) {
        texts.insert(0, topContent);
      }
    }
    if (reasoning.isEmpty) {
      final topReasoning = _stringOrNull(raw['reasoningContent']) ?? '';
      if (topReasoning.isNotEmpty) reasoning.add(topReasoning);
    }

    final rawError = raw['error'];
    String? errorMessage;
    if (rawError is String && rawError.trim().isNotEmpty) {
      errorMessage = rawError.trim();
    } else if (rawError != null) {
      try {
        final encoded = jsonEncode(rawError);
        if (encoded.isNotEmpty && encoded != 'null' && encoded != '{}') {
          errorMessage = encoded;
        }
      } catch (_) {}
    }

    final files = <ChatboxFileRef>[];
    final rawFiles = raw['files'];
    if (rawFiles is List) {
      for (final f in rawFiles) {
        if (f is! Map<String, dynamic>) continue;
        final storageKey =
            _stringOrNull(f['storageKey']) ?? _stringOrNull(f['id']) ?? '';
        final fileName = _stringOrNull(f['name']) ?? '附件';
        final fileType = _stringOrNull(f['fileType']);
        final resolved = storageKey.isNotEmpty
            ? _resolveTextFileAttachment(
                storageKey,
                fileName: fileName,
                fallbackMimeType: fileType,
                resourcesById: resourcesById,
                filesByName: filesByName,
              )
            : null;
        if (resolved != null) {
          attachments.add(resolved);
        } else {
          files.add(
            ChatboxFileRef(
              id: _stringOrNull(f['id']) ?? storageKey,
              name: fileName,
              fileType: fileType,
              byteLength: (f['byteLength'] as num?)?.toInt(),
            ),
          );
        }
      }
    }

    final rawTs = (raw['timestamp'] as num?)?.toInt();
    final timestampMs = (rawTs != null && rawTs > 0) ? rawTs : fallbackTimestampMs;
    final modelId =
        _stringOrNull(raw['model']) ?? _stringOrNull(raw['modelId']);

    return ChatboxMessage(
      role: role,
      content: texts.join('\n'),
      reasoningContent: reasoning.isEmpty ? null : reasoning.join('\n'),
      timestampMs: timestampMs,
      files: files,
      attachments: attachments,
      modelId: (modelId != null && modelId.isNotEmpty) ? modelId : null,
      errorMessage: errorMessage,
      imagePartCount: imagePartCount,
    );
  }

  static MessageAttachment? _resolveImageAttachment(
    String storageKey,
    Map<String, Map<String, dynamic>> resourcesById,
    Map<String, ArchiveFile> filesByName,
  ) {
    final meta = resourcesById[storageKey];
    if (meta == null) return null;
    final path = _stringOrNull(meta['path']);
    if (path == null) return null;
    final archiveFile = filesByName[path];
    if (archiveFile == null) return null;
    final bytes = archiveFile.content as List<int>;
    if (bytes.isEmpty || bytes.length > _maxResourceImageBytes) return null;
    final mime = _stringOrNull(meta['mimeType']) ?? 'image/jpeg';
    final name = path.split('/').last;
    return MessageAttachment(
      type: 'image',
      name: name,
      mimeType: mime,
      sizeBytes: bytes.length,
      dataBase64: base64Encode(bytes),
      parseStatus: 'none',
    );
  }

  static MessageAttachment? _resolveTextFileAttachment(
    String storageKey, {
    required String fileName,
    String? fallbackMimeType,
    required Map<String, Map<String, dynamic>> resourcesById,
    required Map<String, ArchiveFile> filesByName,
  }) {
    final meta = resourcesById[storageKey];
    if (meta == null) return null;
    final contentType = _stringOrNull(meta['contentType']);
    final mime = _stringOrNull(meta['mimeType']) ?? fallbackMimeType ?? 'text/plain';
    if (contentType != 'text' && !mime.startsWith('text/')) return null;
    final path = _stringOrNull(meta['path']);
    if (path == null) return null;
    final archiveFile = filesByName[path];
    if (archiveFile == null) return null;
    final bytes = archiveFile.content as List<int>;
    if (bytes.isEmpty) return null;
    final decoded = decodeUtf8(bytes);
    final clipped = decoded.length > _maxResourceTextChars
        ? decoded.substring(0, _maxResourceTextChars)
        : decoded;
    final preview = clipped.length > 200 ? clipped.substring(0, 200) : clipped;
    return MessageAttachment(
      type: 'file',
      name: fileName,
      mimeType: mime,
      sizeBytes: bytes.length,
      textPreview: preview,
      parsedText: clipped,
      parsedCharCount: decoded.length,
      parseStatus: 'done',
    );
  }

  // ---------------------------------------------------------------
  // Chatbox → 统一备份数据映射
  // ---------------------------------------------------------------

  /// 将 [ChatboxZip] 归一化为 [BackupData]（可走统一事务导入）。
  ///
  /// 映射规则：
  /// - 会话：标题取 name/threadName；createdAt/updatedAt 由消息时间戳推断；
  /// - 消息：role 原样；contentParts 合并（text→正文、reasoning→思维链）；
  /// - 附件：Chatbox 备份仅含 storageKey 引用、无二进制 → 不生成附件，
  ///   计数与说明由调用方在导入报告中展示；
  /// - 模型：按 provider 匹配本地 api_configs（名称/基址包含关键字），
  ///   未匹配使用默认（第一个启用）配置，映射信息返回供报告使用。
  static BackupData mapChatboxToBackup(
    ChatboxZip chatbox,
    List<ApiConfig> localConfigs, {
    bool includeCopilots = true,
    bool includeAgentSoul = false,
    bool includeAgentMemories = true,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final conversations = <BackupConversation>[];
    // 防止同一备份内不同克隆会话因同名+同首条消息时间戳被去重逻辑误吞
    final usedKeys = <String>{};

    for (final s in chatbox.sessions) {
      final title = s.title.trim().isEmpty ? '未命名会话' : s.title.trim();
      var created = s.createdMs ?? now;
      final updated = s.updatedMs ?? created;
      var dedupKey = '$title|$created';
      if (usedKeys.contains(dedupKey)) {
        if (s.fallbackCreatedMs != null &&
            !usedKeys.contains('$title|${s.fallbackCreatedMs}')) {
          created = s.fallbackCreatedMs!;
          dedupKey = '$title|$created';
        }
        while (usedKeys.contains(dedupKey)) {
          created++;
          dedupKey = '$title|$created';
        }
      }
      usedKeys.add(dedupKey);

      // 提取非默认 system 提示词到会话级 systemPrompt，避免续聊时丢失角色设定
      String? systemPrompt;
      final messages = <BackupMessage>[];
      for (final m in s.messages) {
        if (m.role == 'system' && systemPrompt == null) {
          final trimmed = m.content.trim();
          if (trimmed.isNotEmpty && trimmed != 'You are a helpful assistant.') {
            systemPrompt = trimmed;
          }
        }
        final hasAnyContent = m.content.isNotEmpty ||
            (m.reasoningContent?.isNotEmpty ?? false) ||
            (m.errorMessage?.isNotEmpty ?? false) ||
            m.attachments.isNotEmpty ||
            m.files.isNotEmpty ||
            m.imagePartCount > 0;
        if (!hasAnyContent) continue;

        final hasError = m.errorMessage != null && m.errorMessage!.isNotEmpty;
        messages.add(
          BackupMessage(
            role: m.role,
            content: m.content,
            contentType: 'text',
            status: hasError ? 'error' : 'done',
            modelId: m.modelId ?? s.modelId,
            errorMessage: m.errorMessage,
            createdAt: m.timestampMs == 0 ? created : m.timestampMs,
            attachments: m.attachments,
            reasoningContent: m.reasoningContent,
          ),
        );
      }

      conversations.add(
        BackupConversation(
          title: title,
          apiConfigRef: null,
          modelId: s.modelId,
          systemPrompt: systemPrompt,
          temperature: s.temperature,
          pinned: s.pinned,
          archived: s.archived,
          lastMessage: messages.isEmpty ? '' : messages.last.content,
          updatedAt: updated,
          createdAt: created,
          messages: messages,
        ),
      );
    }

    final settings = <String, String>{};
    if (includeAgentSoul &&
        chatbox.agentSoul != null &&
        chatbox.agentSoul!.trim().isNotEmpty) {
      settings[AppConstants.settingGlobalPrompt] = chatbox.agentSoul!.trim();
    }

    final promptTemplates = includeCopilots
        ? chatbox.copilots
            .map(
              (c) => BackupPromptTemplate(
                name: c.name,
                content: c.prompt,
                builtin: false,
                createdAt: c.createdAt == 0 ? now : c.createdAt,
              ),
            )
            .toList()
        : const <BackupPromptTemplate>[];

    final globalMemories = includeAgentMemories
        ? chatbox.agentMemories
            .map(
              (m) => BackupGlobalMemory(
                content: m.content,
                pinned: false,
                createdAt: m.createdAt == 0 ? now : m.createdAt,
                updatedAt: m.createdAt == 0 ? now : m.createdAt,
              ),
            )
            .toList()
        : const <BackupGlobalMemory>[];

    return BackupData(
      appVersion: '',
      exportedAt: now,
      settings: settings,
      promptTemplates: promptTemplates,
      conversations: conversations,
      globalMemories: globalMemories,
    );
  }

  // ---------------------------------------------------------------
  // 事务导入
  // ---------------------------------------------------------------

  /// 事务性导入 [data] 到当前数据库；任一步失败自动回滚。
  ///
  /// - 外键重映射：api_config_id / prompt_template_id / target_conversation_id
  ///   按导出时的原值映射到新 id；
  /// - 去重：模型配置按 (name+base_url)、模板按 (name+content)、会话按
  ///   (title+created_at)、任务按 (task_name+prompt)；
  /// - API Key：仅导入配置与引用占位，密钥不落盘，报告提示手动重填；
  /// - 同步字段：settings 层已剔除凭据，消息层同步字段（device_id 等）
  ///   不随备份写入。
  static Future<ImportReport> importBackup(
    AppDatabase db,
    BackupData data, {
    bool isChatbox = false,
  }) async {
    final report = ImportReport(isChatbox: isChatbox);
    final conn = db.db;
    final now = DateTime.now().millisecondsSinceEpoch;

    // 现有数据（去重基准）
    final existingApis = await db.apiConfigRepository.getAll();
    final existingTemplates = await db.promptTemplateRepository.getAll();
    final existingConvos = await db.conversationRepository.getAll();
    final seenConvoKeys = <String>{
      for (final e in existingConvos) '${e.title}|${e.createdAt}',
    };
    final existingTasks = await db.activeTaskRepository.getAll();

    final apiIdMap = <int, int>{};
    final templateIdMap = <int, int>{};
    final conversationIdMap = <int, int>{};

    await conn.transaction((txn) async {
      // 1. settings：剔除凭据键并剥离 MCP bearer_token 后 upsert
      for (final entry in sanitizeSettings(data.settings).entries) {
        await txn.insert(
          'settings',
          {'key': entry.key, 'value': entry.value},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        report.settingsImported++;
      }

      // 2. api_configs：去重 + 新引用键（密钥未导入）
      for (final cfg in data.apiConfigs) {
        final dup = existingApis.any(
          (e) => e.name == cfg.name && e.baseUrl == cfg.baseUrl,
        );
        if (dup) {
          report.apiConfigsSkipped++;
          continue;
        }
        final id = await txn.insert('api_configs', {
          'name': cfg.name,
          'base_url': cfg.baseUrl,
          'api_key_ref': '', // 占位，下面回填
          'model_ids': jsonEncode(cfg.modelIds),
          'enabled': cfg.enabled ? 1 : 0,
          'created_at': cfg.createdAt == 0 ? now : cfg.createdAt,
          'updated_at': cfg.updatedAt == 0 ? now : cfg.updatedAt,
        });
        final refKey = ApiKeyStore.refKeyFor(id);
        await txn.update(
          'api_configs',
          {'api_key_ref': refKey},
          where: 'id = ?',
          whereArgs: [id],
        );
        apiIdMap[cfg.refId ?? id] = id;
        report.apiConfigsImported++;
      }

      // 3. prompt_templates：去重
      for (final t in data.promptTemplates) {
        final dup = existingTemplates.any(
          (e) => e.name == t.name && e.content == t.content,
        );
        if (dup) {
          report.promptTemplatesSkipped++;
          continue;
        }
        final id = await txn.insert('prompt_templates', {
          'name': t.name,
          'content': t.content,
          'builtin': t.builtin ? 1 : 0,
          'created_at': t.createdAt == 0 ? now : t.createdAt,
        });
        templateIdMap[t.refId ?? id] = id;
        report.promptTemplatesImported++;
      }

      // 4. conversations + messages
      for (final c in data.conversations) {
        final convCreatedAt = c.createdAt == 0 ? now : c.createdAt;
        final convoKey = '${c.title}|$convCreatedAt';
        if (seenConvoKeys.contains(convoKey)) {
          report.conversationsSkipped++;
          continue;
        }
        seenConvoKeys.add(convoKey);
        final apiConfigId = c.apiConfigRef == null
            ? null
            : apiIdMap[c.apiConfigRef];
        final templateId = c.promptTemplateRef == null
            ? null
            : templateIdMap[c.promptTemplateRef];
        final convId = await txn.insert('conversations', {
          'sync_uuid': const Uuid().v4(),
          'title': c.title,
          'api_config_id': apiConfigId,
          'model_id': c.modelId,
          'system_prompt': c.systemPrompt,
          'temperature': c.temperature,
          'max_tokens': c.maxTokens,
          'top_p': c.topP,
          'frequency_penalty': c.frequencyPenalty,
          'presence_penalty': c.presencePenalty,
          'pinned': c.pinned ? 1 : 0,
          'archived': c.archived ? 1 : 0,
          'prompt_template_id': templateId,
          'last_message': c.lastMessage,
          'updated_at': c.updatedAt == 0 ? now : c.updatedAt,
          'created_at': c.createdAt == 0 ? now : c.createdAt,
        });
        conversationIdMap[c.refId ?? convId] = convId;
        report.conversationsImported++;

        // v1.2.25（P2-07）：导入后消息 id 会重排，需按导出时的 ref_id 重映射
        // 摘要游标 context_summary_upto_id。
        int? remappedUptoId;
        for (final m in c.messages) {
          final msgMap = <String, Object?>{
            'conversation_id': convId,
            'role': m.role,
            'content': m.content,
            'content_type': m.contentType,
            'status': m.status,
            'model_id': m.modelId,
            'prompt_tokens': m.promptTokens,
            'completion_tokens': m.completionTokens,
            'error_message': m.errorMessage,
            'created_at': m.createdAt == 0 ? now : m.createdAt,
            'attachments': MessageAttachment.encodeList(m.attachments),
            'reasoning_content': m.reasoningContent,
            'reasoning_duration_ms': m.reasoningDurationMs,
            'reasoning_tokens': m.reasoningTokens,
            'cached_tokens': m.cachedTokens,
            // 同步字段不随备份写入（device_id / server_id / updated_at = NULL）
          };
          final newMsgId = await txn.insert('messages', msgMap);
          report.messagesImported++;
          report.attachmentsImported += m.attachments.length;
          final refId = m.refId;
          if (refId != null &&
              c.contextSummaryUptoId != null &&
              refId <= c.contextSummaryUptoId!) {
            remappedUptoId = newMsgId;
          }
        }

        // 摘要三列：仅在游标可解析时写入，避免游标指向不存在的消息
        // 导致历史被错误过滤；游标丢失时按「未压缩」处理（历史全量重发）。
        final summaryText = c.contextSummary;
        if (summaryText != null && summaryText.isNotEmpty) {
          if (remappedUptoId != null) {
            await txn.update(
              'conversations',
              {
                'context_summary': summaryText,
                'context_summary_upto_id': remappedUptoId,
                'context_summary_updated_at':
                    c.contextSummaryUpdatedAt ?? now,
              },
              where: 'id = ?',
              whereArgs: [convId],
            );
          } else {
            report.notes.add(
              '会话「${c.title}」的历史摘要因游标无法映射已跳过，'
              '导入后按未压缩处理。',
            );
          }
        }
      }

      // 5. active_tasks：外键映射失败降级处理
      for (final t in data.activeTasks) {
        final dup = existingTasks.any(
          (e) => e.taskName == t.taskName && e.prompt == t.prompt,
        );
        if (dup) {
          report.activeTasksSkipped++;
          continue;
        }
        final apiConfigId = t.apiConfigRef == null
            ? null
            : apiIdMap[t.apiConfigRef];
        if (apiConfigId == null) {
          report.activeTasksSkipped++;
          report.notes.add(
            '主动任务「${t.taskName}」因模型配置未导入已跳过，请先导入对应模型配置。',
          );
          continue;
        }
        var targetConvId = t.targetConversationRef == null
            ? null
            : conversationIdMap[t.targetConversationRef];
        var delivery = t.delivery;
        if (targetConvId == null && (delivery == 'chat' || delivery == 'both')) {
          // 目标会话未导入：避免写入不存在的会话，降级为仅通知
          delivery = 'notification';
          report.notes.add(
            '主动任务「${t.taskName}」的目标会话未导入，投递方式已降级为仅通知。',
          );
        }
        await txn.insert('active_tasks', {
          'task_name': t.taskName,
          'task_type': t.taskType,
          'schedule_data': t.scheduleData,
          'prompt': t.prompt,
          'api_config_id': apiConfigId,
          'model_id': t.modelId,
          'target_conversation_id': targetConvId,
          'delivery': delivery,
          'quiet_start': t.quietStart,
          'quiet_end': t.quietEnd,
          'enabled': t.enabled ? 1 : 0,
          'next_run_at': t.nextRunAt,
          'last_run_at': t.lastRunAt,
          'last_status': t.lastStatus,
          'created_at': t.createdAt == 0 ? now : t.createdAt,
        });
        report.activeTasksImported++;
      }

      // 6. global_memories（跨会话全局记忆，如 Chatbox v3 agent-memories）
      if (data.globalMemories.isNotEmpty) {
        final memTable = await txn.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'memories'",
        );
        if (memTable.isNotEmpty) {
          final existingGlobalRows = await txn.query(
            'memories',
            columns: ['content'],
            where: 'conversation_id IS NULL',
          );
          final seenMem = <String>{
            for (final r in existingGlobalRows)
              ((r['content'] as String?) ?? '').trim(),
          };
          for (final gm in data.globalMemories) {
            final text = gm.content.trim();
            if (text.isEmpty) continue;
            if (!seenMem.add(text)) {
              report.globalMemoriesSkipped++;
              continue;
            }
            final ts = gm.createdAt == 0 ? now : gm.createdAt;
            await txn.insert('memories', {
              'conversation_id': null,
              'content': text,
              'kind': 'manual',
              'source_message_id': null,
              'pinned': gm.pinned ? 1 : 0,
              'created_at': ts,
              'updated_at': gm.updatedAt == 0 ? ts : gm.updatedAt,
            });
            report.globalMemoriesImported++;
          }
        }
      }
    });

    // 事务提交成功后补充提示
    if (report.apiConfigsImported > 0) {
      report.notes.add(
        '导入的模型配置不含 API Key，请在「服务商管理」中手动重填后使用。',
      );
    }
    if (report.globalMemoriesImported > 0) {
      report.notes.add(
        '已导入 ${report.globalMemoriesImported} 条跨会话全局记忆，'
        '可在「设置 → 跨会话全局记忆」开启后自动生效。',
      );
    }
    if (isChatbox && report.conversationsImported > 0 && report.attachmentsImported == 0) {
      report.notes.add(
        'Chatbox 备份中未发现可还原的实体附件资源，已跳过无实体引用。',
      );
    }
    return report;
  }

  // ---------------------------------------------------------------
  // 工具方法
  // ---------------------------------------------------------------

  /// UTF-8 解码（容忍非法字节并去除 BOM）。
  static String decodeUtf8(List<int> bytes) {
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
      text = text.substring(1);
    }
    return text;
  }
}
