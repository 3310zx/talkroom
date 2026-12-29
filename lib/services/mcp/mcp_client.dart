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
