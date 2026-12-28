import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llm_chat_app/application/providers/conversations_provider.dart';
import 'package:llm_chat_app/application/providers/ui_state_provider.dart';
import 'package:llm_chat_app/core/theme.dart';
import 'package:llm_chat_app/domain/models/conversation.dart';
import 'package:llm_chat_app/domain/repositories/conversation_repository.dart';
import 'package:llm_chat_app/presentation/chat/chat_session_drawer.dart';

/// 抽屉会话列表 A/B-1 性能优化 200 条重负载滚动压测（支持 macOS / Android `--profile`）。
///
/// 运行：flutter drive --profile -d macos \
///   --driver=test_driver/integration_test.dart \
///   --target=integration_test/drawer_scroll_ab1_bench_test.dart
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('ChatSessionDrawer 200 条复杂会话 A/B-1 滚动帧耗时验证', (tester) async {
    final buckets = <String, List<FrameTiming>>{
      'idle': <FrameTiming>[],
      'drawer_open': <FrameTiming>[],
      'drag_slow': <FrameTiming>[],
      'fling_fast_1': <FrameTiming>[],
      'fling_fast_2': <FrameTiming>[],
    };
    String? current;

    binding.addTimingsCallback((List<FrameTiming> timings) {
      final name = current;
      if (name == null) return;
      buckets[name]!.addAll(timings);
    });

    final view = SchedulerBinding.instance.platformDispatcher.implicitView;
    final refreshRate = view?.display.refreshRate ?? 0;

    final now = DateTime.now().millisecondsSinceEpoch;
    final fakeConversations = List<Conversation>.generate(200, (i) {
      return Conversation(
        id: i + 1,
        title: '\n  **话题 #$i** — Markdown `代码` & 多行脏标题测试\t\u200B  ',
        lastMessage: '### 摘要 $i\n这是一段包含 **加粗**、\n换行与多段落的复杂历史消息摘要，用于测试滚动帧构建耗时。',
        pinned: i < 5,
        createdAt: now - i * 3600 * 1000,
        updatedAt: now - i * 1800 * 1000,
      );
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          conversationsProvider.overrideWith(
            (_) => _StaticConversationsNotifier(fakeConversations),
          ),
          selectedConversationProvider.overrideWith((_) => fakeConversations.first),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: Center(
            child: SizedBox(
              width: 412,
              height: 915,
              child: Scaffold(
                appBar: AppBar(title: const Text('Talkroom Bench')),
                drawer: const ChatSessionDrawer(),
                body: const Center(child: Text('Bench Host')),
              ),
            ),
          ),
        ),
      ),
    );
    await _realWait(tester, 1.0);

    // ---- 阶段 1：静止基线 ----
    current = 'idle';
    await _realWait(tester, 1.0);
    await _drain(tester);

    // ---- 阶段 2：打开抽屉动画 ----
    final menu = find.byIcon(Icons.menu);
    expect(menu, findsWidgets);
    current = 'drawer_open';
    await tester.tap(menu.first);
    await _settle(tester, frames: 60);
    await _drain(tester);

    final drawerList = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(ListView),
    );
    expect(drawerList, findsOneWidget);
    final itemCount = find
        .descendant(of: find.byType(Drawer), matching: find.byType(ListTile))
        .evaluate()
        .length;
    // ignore: avoid_print
    print('PERF_VISIBLE_ITEMS=$itemCount TOTAL_ITEMS=${fakeConversations.length}');

    // ---- 阶段 3：慢速拖动 ----
    current = 'drag_slow';
    final center = tester.getCenter(drawerList);
    final g1 = await tester.startGesture(center);
    for (var i = 0; i < 12; i++) {
      await g1.moveBy(const Offset(0, -45));
      await tester.pump(const Duration(milliseconds: 33));
    }
    await g1.up();
    await _settle(tester, frames: 30);
    await _drain(tester);

    await _scrollToTop(tester, drawerList);

    // ---- 阶段 4：第一次快速 fling ----
    current = 'fling_fast_1';
    await tester.fling(drawerList, const Offset(0, -520), 5000);
    await _settle(tester, frames: 120);
    await _drain(tester);

    await _scrollToTop(tester, drawerList);

    // ---- 阶段 5：第二次快速 fling ----
    current = 'fling_fast_2';
    await tester.fling(drawerList, const Offset(0, -520), 5000);
    await _settle(tester, frames: 120);
    await _drain(tester);
    current = null;

    final report = <String, dynamic>{
      'refresh_rate_hz': refreshRate,
      'frame_budget_ms_60hz': 16.67,
      'frame_budget_ms_actual': refreshRate > 0 ? 1000.0 / refreshRate : 16.67,
      'total_item_count': fakeConversations.length,
      'visible_item_count': itemCount,
      'stages': [
        for (final entry in buckets.entries)
          _stats(entry.key, entry.value, refreshRate),
      ],
    };

    binding.reportData = report;
    // ignore: avoid_print
    print('PERF_REPORT=${_toPretty(report)}');
  });
}

class _StaticConversationsNotifier extends ConversationsNotifier {
  _StaticConversationsNotifier(List<Conversation> initial)
      : super(_NoopConversationRepository()) {
    state = initial;
  }
}

class _NoopConversationRepository implements ConversationRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _realWait(WidgetTester tester, double seconds) async {
  final end = DateTime.now().add(
    Duration(milliseconds: (seconds * 1000).round()),
  );
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _settle(WidgetTester tester, {required int frames}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _drain(WidgetTester tester) async {
  await _realWait(tester, 0.8);
}

Future<void> _scrollToTop(WidgetTester tester, Finder list) async {
  final scrollable = find.descendant(of: list, matching: find.byType(Scrollable));
  final position = tester.state<ScrollableState>(scrollable.first).position;
  position.jumpTo(position.minScrollExtent);
  await _settle(tester, frames: 10);
  await _drain(tester);
}

Map<String, dynamic> _stats(
  String stage,
  List<FrameTiming> timings,
  double refreshRate,
) {
  double ms(Duration? d) => (d?.inMicroseconds ?? 0) / 1000.0;
  final ui = timings.map((t) => ms(t.buildDuration)).toList()..sort();
  final raster = timings.map((t) => ms(t.rasterDuration)).toList()..sort();
  final total = timings.map((t) => ms(t.totalSpan)).toList()..sort();
  final budget = refreshRate > 0 ? 1000.0 / refreshRate : 1000.0 / 60;
  const budget60 = 1000.0 / 60;

  double pct(List<double> l, double q) {
    if (l.isEmpty) return 0;
    final i = ((l.length - 1) * q).round().clamp(0, l.length - 1);
    return l[i];
  }

  int over(List<double> l, double t) => l.where((v) => v > t).length;

  return <String, dynamic>{
    'stage': stage,
    'frames': timings.length,
    'ui_avg': _f(_avg(ui)),
    'ui_p50': _f(pct(ui, .5)),
    'ui_p95': _f(pct(ui, .95)),
    'ui_max': _f(pct(ui, 1)),
    'raster_avg': _f(_avg(raster)),
    'raster_p50': _f(pct(raster, .5)),
    'raster_p95': _f(pct(raster, .95)),
    'raster_max': _f(pct(raster, 1)),
    'total_p95': _f(pct(total, .95)),
    'ui_over_budget_actual': over(ui, budget),
    'raster_over_budget_actual': over(raster, budget),
    'ui_over_16_67': over(ui, budget60),
    'raster_over_16_67': over(raster, budget60),
    'frame_budget_ms': _f(budget),
  };
}

double _avg(List<double> l) =>
    l.isEmpty ? 0 : l.reduce((a, b) => a + b) / l.length;

double _f(double v) => double.parse(v.toStringAsFixed(2));

String _toPretty(Map<String, dynamic> report) {
  final sb = StringBuffer();
  sb.writeln('refreshRate=${report['refresh_rate_hz']}Hz '
      'budget=${report['frame_budget_ms_actual']}ms '
      'total=${report['total_item_count']} '
      'visible=${report['visible_item_count']}');
  for (final s in report['stages'] as List<dynamic>) {
    final m = s as Map<String, dynamic>;
    sb.writeln('[${m['stage']}] frames=${m['frames']} '
        'ui(avg/p50/p95/max)=${m['ui_avg']}/${m['ui_p50']}/${m['ui_p95']}/${m['ui_max']} '
        'raster(avg/p50/p95/max)=${m['raster_avg']}/${m['raster_p50']}/${m['raster_p95']}/${m['raster_max']} '
        'overBudget(ui/raster)=${m['ui_over_budget_actual']}/${m['raster_over_budget_actual']}');
  }
  return sb.toString();
}
