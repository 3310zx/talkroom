import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/core/model_capabilities.dart';
import 'package:llm_chat_app/presentation/api_config/model_picker_sheet.dart';
import 'package:llm_chat_app/services/llm_client.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) =>
      _handler(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  setUp(ModelCapabilities.clearCacheForTest);

  group('ModelCapabilities 解析与推断', () {
    test('fromApiJson 解析上下文长度、视觉、生图/视频与思考强度字段', () {
      final visionReasoning = ModelCapabilities.fromApiJson({
        'id': 'google/gemini-2.5-pro',
        'context_length': 1048576,
        'architecture': {
          'input_modalities': ['text', 'image', 'video'],
          'output_modalities': ['text'],
        },
        'supported_parameters': ['temperature', 'reasoning_effort'],
      })!;
      expect(visionReasoning.contextLabel, '1M');
      expect(visionReasoning.supportsVision, isTrue);
      expect(visionReasoning.supportsReasoningEffort, isTrue);
      expect(visionReasoning.supportsImageGen, isFalse);

      final imgGen = ModelCapabilities.fromApiJson({
        'id': 'Kwai-Kolors/Kolors',
        'sub_type': 'text-to-image',
      })!;
      expect(imgGen.supportsImageGen, isTrue);
      expect(imgGen.supportsVision, isFalse);

      final videoGen = ModelCapabilities.fromApiJson({
        'id': 'Wan-AI/Wan2.1-T2V-14B',
        'type': 'text-to-video',
      })!;
      expect(videoGen.supportsVideoGen, isTrue);
    });

    test('inferFromId 在纯 id 场景下准确推断主流模型规格', () {
      final qwenVl = ModelCapabilities.inferFromId('Qwen/Qwen2.5-VL-72B-Instruct');
      expect(qwenVl.contextLabel, '128K');
      expect(qwenVl.supportsVision, isTrue);

      final r1 = ModelCapabilities.inferFromId('deepseek-ai/DeepSeek-R1');
      expect(r1.contextLabel, '128K');
      expect(r1.supportsReasoningEffort, isTrue);

      final o3 = ModelCapabilities.inferFromId('o3-mini');
      expect(o3.contextLabel, '200K');
      expect(o3.supportsReasoningEffort, isTrue);
      expect(o3.supportsVision, isFalse);
    });
  });

  group('showSearchableModelPicker 搜索与按需勾选', () {
    testWidgets('支持搜索过滤、能力筛选并仅返回用户勾选的模型', (tester) async {
      final models = [
        ModelCapabilities.inferFromId('deepseek-chat'),
        ModelCapabilities.inferFromId('Qwen/Qwen2.5-VL-72B-Instruct'),
        ModelCapabilities.inferFromId('black-forest-labs/FLUX.1-schnell'),
        ModelCapabilities.inferFromId('deepseek-ai/DeepSeek-R1'),
      ];
      List<String>? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await showSearchableModelPicker(
                    context: ctx,
                    providerName: 'SiliconFlow',
                    fetchedModels: models,
                    currentSelectedIds: const ['deepseek-chat'],
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(find.text('选择要添加的模型'), findsOneWidget);
      expect(find.textContaining('共检测到 4 个模型，已选 1 个'), findsOneWidget);

      // 搜索过滤 "VL"
      await tester.enterText(find.byType(TextField), 'VL');
      await tester.pump();
      expect(find.text('Qwen/Qwen2.5-VL-72B-Instruct'), findsOneWidget);
      expect(find.text('black-forest-labs/FLUX.1-schnell'), findsNothing);
      expect(find.text('视觉'), findsOneWidget);

      // 勾选 Qwen2.5-VL
      await tester.tap(find.text('Qwen/Qwen2.5-VL-72B-Instruct'));
      await tester.pump();
      expect(find.text('确定（已选 2 个）'), findsOneWidget);

      await tester.tap(find.text('确定（已选 2 个）'));
      await tester.pumpAndSettle();

      expect(result, ['deepseek-chat', 'Qwen/Qwen2.5-VL-72B-Instruct']);
    });
  });

  group('LlmClient 思考强度参数与 400 自动降级', () {
    test('传递 reasoningEffort=high，且遇到不支持的 400 网关时自动剥离重试成功',
        () async {
      final payloads = <Map<String, dynamic>>[];
      var callCount = 0;
      final dio = Dio();
      dio.httpClientAdapter = _FakeAdapter((options) async {
        callCount++;
        final data = Map<String, dynamic>.from(options.data as Map);
        payloads.add(data);
        if (callCount == 1) {
          // 模拟不支持 reasoning_effort 的严格网关返回 400
          return ResponseBody.fromString(
            jsonEncode({
              'error': {'message': 'Unknown parameter: reasoning_effort'}
            }),
            400,
            headers: {
              Headers.contentTypeHeader: [Headers.jsonContentType],
            },
          );
        }
        const sse =
            'data: {"choices":[{"delta":{"reasoning":"先思考","content":"你好"}}]}\n\n'
            'data: [DONE]\n\n';
        return ResponseBody.fromBytes(
          utf8.encode(sse),
          200,
          headers: {
            Headers.contentTypeHeader: ['text/event-stream'],
          },
        );
      });

      final client = LlmClient(dio: dio);
      final chunks = <String>[];
      final res = await client.chatStream(
        baseUrl: 'https://api.example.com/v1',
        apiKey: 'sk-test',
        model: 'o3-mini',
        messages: const [
          {'role': 'user', 'content': 'hi'}
        ],
        reasoningEffort: ReasoningEffortLevel.high,
        onDelta: chunks.add,
      );

      expect(callCount, 2);
      expect(payloads[0]['reasoning_effort'], 'high');
      expect(payloads[1].containsKey('reasoning_effort'), isFalse);
      expect(res.content, '你好');
      expect(res.reasoningContent, '先思考');
    });
  });
}
