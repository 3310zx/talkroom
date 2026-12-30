import 'dart:convert';

import 'package:dio/dio.dart';

/// HTTP / Streamable-HTTP MCP 服务器配置。
class McpServerConfig {
  const McpServerConfig({
    required this.id,
    required this.name,
    required this.url,
    this.bearerToken = '',
    this.enabled = true,
  });

  final String id;
  final String name;
  final String url;
  final String bearerToken;
  final bool enabled;

  McpServerConfig copyWith({
    String? id,
    String? name,
    String? url,
    String? bearerToken,
    bool? enabled,
  }) {
    return McpServerConfig(
      id: id ?? this.id,
      name: name ?? this.name,
      url: url ?? this.url,
      bearerToken: bearerToken ?? this.bearerToken,
      enabled: enabled ?? this.enabled,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'url': url,
        'bearer_token': bearerToken,
        'enabled': enabled,
      };

  factory McpServerConfig.fromJson(Map<String, Object?> map) {
    return McpServerConfig(
      id: map['id'] as String? ?? '',
      name: map['name'] as String? ?? 'MCP 服务',
      url: map['url'] as String? ?? '',
      bearerToken: map['bearer_token'] as String? ?? '',
      enabled: map['enabled'] != false,
    );
  }

  static List<McpServerConfig> decodeList(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((e) => McpServerConfig.fromJson(e.cast<String, Object?>()))
          .where((e) => e.url.trim().isNotEmpty)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static String encodeList(List<McpServerConfig> list) {
    return jsonEncode(list.map((e) => e.toJson()).toList());
  }
}

/// 单个可调用工具定义（兼容内置工具与 MCP 工具）。
class McpToolDefinition {
  const McpToolDefinition({
    required this.serverId,
    required this.serverName,
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String serverId;
  final String serverName;
  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  /// 转换为 OpenAI `tools` 参数元素。
  Map<String, dynamic> toOpenAiToolJson() => {
        'type': 'function',
        'function': {
          'name': name,
          'description': description,
          'parameters': inputSchema,
        },
      };
}

/// 纯 Dart Streamable HTTP / JSON-RPC 2.0 MCP 客户端 + 内置网页抓取工具。
///
/// 零新增原生依赖，在 macOS App Sandbox 与 Android 均可直接运行。
class McpHttpClient {
  McpHttpClient({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 30),
            ));

  final Dio _dio;
  int _rpcSeq = 1;

  /// 内置网页抓取工具定义。
  static const McpToolDefinition builtinWebFetchTool = McpToolDefinition(
    serverId: '_builtin',
    serverName: '内置工具',
    name: 'fetch_webpage',
    description: '读取指定公开网页 URL 的正文纯文本内容，用于联网查阅资料或总结链接。',
    inputSchema: {
      'type': 'object',
      'properties': {
        'url': {
          'type': 'string',
          'description': '完整的 http:// 或 https:// 网页地址',
        },
      },
      'required': ['url'],
    },
  );

  /// 内置记忆保存工具（类似 GPT 官端 Saved Memories / bio）。
  static const McpToolDefinition builtinSaveMemoryTool = McpToolDefinition(
    serverId: '_builtin',
    serverName: '内置记忆',
    name: 'save_memory',
    description:
        '当用户透露长期有效的偏好、身份、写作风格、常用技术栈、重要人际/项目设定，'
        '或明确要求记住某事时，将其浓缩为一条简短事实保存到跨会话全局记忆库。'
        '不要保存临时性问答或敏感密钥。',
    inputSchema: {
      'type': 'object',
      'properties': {
        'content': {
          'type': 'string',
          'description': '简明客观的一句话长期记忆（建议不超过 120 字）',
        },
      },
      'required': ['content'],
    },
  );

  /// 内置记忆遗忘工具。
  static const McpToolDefinition builtinDeleteMemoryTool = McpToolDefinition(
    serverId: '_builtin',
    serverName: '内置记忆',
    name: 'delete_memory',
    description: '当用户要求忘掉或纠正某条已保存的长期记忆时，按关键词删除匹配的全局记忆。',
    inputSchema: {
      'type': 'object',
      'properties': {
        'keyword': {
          'type': 'string',
          'description': '要删除记忆中的关键词',
        },
      },
      'required': ['keyword'],
    },
  );

  /// 内置历史聊天检索工具（复用本地 SQLite FTS5 全文检索）。
  static const McpToolDefinition builtinSearchChatHistoryTool =
      McpToolDefinition(
    serverId: '_builtin',
    serverName: '内置记忆',
    name: 'search_chat_history',
    description: '在用户的历史会话记录中按关键词检索过往讨论片段，用于回忆以前聊过的话题或设定。',
    inputSchema: {
      'type': 'object',
      'properties': {
        'query': {
          'type': 'string',
          'description': '检索关键词（简短精确的词组效果最好）',
        },
      },
      'required': ['query'],
    },
  );

  /// 列出单个 MCP 服务器提供的工具列表。
  Future<List<McpToolDefinition>> listTools(McpServerConfig server) async {
    final result = await _rpcCall(server, 'tools/list', const {});
    final raw = result['tools'];
    if (raw is! List) return const [];
    final out = <McpToolDefinition>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final name = item['name'] as String? ?? '';
      if (name.isEmpty) continue;
      final desc = item['description'] as String? ?? '';
      final schema = item['inputSchema'] is Map
          ? (item['inputSchema'] as Map).cast<String, dynamic>()
          : <String, dynamic>{'type': 'object', 'properties': {}};
      out.add(McpToolDefinition(
        serverId: server.id,
        serverName: server.name,
        name: name,
        description: desc,
        inputSchema: schema,
      ));
    }
    return out;
  }

  /// 调用 MCP 工具并返回文本化结果。
  Future<String> callTool(
    McpServerConfig server, {
    required String name,
    required Map<String, dynamic> arguments,
  }) async {
    final result = await _rpcCall(server, 'tools/call', {
      'name': name,
      'arguments': arguments,
    });
    final content = result['content'];
    if (content is List) {
      final parts = <String>[];
      for (final item in content) {
        if (item is Map && item['text'] is String) {
          parts.add(item['text'] as String);
        } else {
          parts.add(jsonEncode(item));
        }
      }
      return parts.join('\n').trim();
    }
    return jsonEncode(result);
  }

  /// 执行内置网页抓取工具，提取纯文本（上限 8000 字符）。
  Future<String> fetchWebpage(String url) async {
    final trimmed = url.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      return '错误：仅支持 http:// 或 https:// 网址';
    }
    try {
      final resp = await _dio.get<String>(
        trimmed,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': 'Talkroom/1.2 (+https://github.com/3310zx/talkroom)',
          },
        ),
      );
      final raw = resp.data ?? '';
      final cleaned = raw
          .replaceAll(RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'<[^>]+>'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (cleaned.isEmpty) return '页面内容为空（可能需要浏览器 JS 渲染）';
      return cleaned.length > 8000
          ? '${cleaned.substring(0, 8000)}\n…（内容已截断）'
          : cleaned;
    } catch (e) {
      return '抓取网页失败：$e';
    }
  }

  Future<Map<String, dynamic>> _rpcCall(
    McpServerConfig server,
    String method,
    Map<String, dynamic> params,
  ) async {
    final id = _rpcSeq++;
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
      if (server.bearerToken.trim().isNotEmpty)
        'Authorization': 'Bearer ${server.bearerToken.trim()}',
    };
    final resp = await _dio.post<String>(
      server.url.trim(),
      data: jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
      options: Options(
        responseType: ResponseType.plain,
        headers: headers,
      ),
    );
    final raw = (resp.data ?? '').trim();
    if (raw.isEmpty) {
      throw StateError('MCP 服务器返回空响应');
    }
    // 兼容 Streamable HTTP 返回的 `data: {...}` SSE 格式
    String jsonText = raw;
    if (!raw.startsWith('{')) {
      final lines = const LineSplitter().convert(raw);
      for (final line in lines.reversed) {
        final t = line.trim();
        if (t.startsWith('data:')) {
          final candidate = t.substring(5).trim();
          if (candidate.startsWith('{')) {
            jsonText = candidate;
            break;
          }
        }
      }
    }
    final decoded = jsonDecode(jsonText);
    if (decoded is! Map<String, dynamic>) {
      throw StateError('MCP 响应非 JSON 对象');
    }
    if (decoded['error'] != null) {
      throw StateError('MCP 错误：${decoded['error']}');
    }
    final res = decoded['result'];
    return res is Map<String, dynamic> ? res : <String, dynamic>{};
  }
}
