import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/services/mcp/mcp_client.dart';

void main() {
  test('McpHttpClient 支持 JSON-RPC 2.0 tools/list、tools/call、SSE 响应与网页抓取',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/mcp' && req.method == 'POST') {
        final body = jsonDecode(await utf8.decoder.bind(req).join())
            as Map<String, dynamic>;
        final method = body['method'] as String?;
        final id = body['id'];
        if (method == 'tools/list') {
          req.response.headers.contentType = ContentType.json;
          req.response.write(jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {
              'tools': [
                {
                  'name': 'get_weather',
                  'description': '查询城市天气',
                  'inputSchema': {
                    'type': 'object',
                    'properties': {
                      'city': {'type': 'string'},
                    },
                  },
                },
              ],
            },
          }));
          await req.response.close();
          return;
        }
        if (method == 'tools/call') {
          // 模拟 Streamable HTTP SSE 格式响应
          req.response.headers.contentType =
              ContentType('text', 'event-stream', charset: 'utf-8');
          req.response.write(
            'event: message\n'
            'data: ${jsonEncode({
              'jsonrpc': '2.0',
              'id': id,
              'result': {
                'content': [
                  {'type': 'text', 'text': '北京 晴 22°C'},
                ],
              },
            })}\n\n',
          );
          await req.response.close();
          return;
        }
      }
      if (req.uri.path == '/page' && req.method == 'GET') {
        req.response.headers.contentType = ContentType.html;
        req.response.write(
          '<html><head><style>body{color:red}</style></head>'
          '<body><script>alert(1)</script><h1>Hello Talkroom</h1><p>正文内容</p></body></html>',
        );
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
    });

    try {
      final client = McpHttpClient();
      final cfg = McpServerConfig(
        id: 'srv-1',
        name: '测试 MCP',
        url: 'http://127.0.0.1:${server.port}/mcp',
      );
      final tools = await client.listTools(cfg);
      expect(tools, hasLength(1));
      expect(tools.first.name, 'get_weather');
      expect(tools.first.toOpenAiToolJson()['type'], 'function');

      final out = await client.callTool(
        cfg,
        name: 'get_weather',
        arguments: {'city': '北京'},
      );
      expect(out, '北京 晴 22°C');

      final text =
          await client.fetchWebpage('http://127.0.0.1:${server.port}/page');
      expect(text, contains('Hello Talkroom'));
      expect(text, contains('正文内容'));
      expect(text, isNot(contains('alert(1)')));
      expect(text, isNot(contains('color:red')));
    } finally {
      await server.close(force: true);
    }
  });
}
