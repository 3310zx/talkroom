import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:llm_chat_app/main.dart' as app;

/// 抽屉历史会话列表惯性滚动性能取证（只测量，不改业务代码）。
///
/// 运行：flutter drive --profile -d <device-id> \
///   --driver=test_driver/integration_test.dart \
///   --target=integration_test/drawer_scroll_perf_test.dart
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('抽屉会话列表：拖动 vs 惯性 帧耗时取证', (tester) async {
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

    // 刷新率：Pixel 系列常为 120Hz，帧预算按实际刷新率计算。
    final view = SchedulerBinding.instance.platformDispatcher.implicitView;
    final refreshRate = view?.display.refreshRate ?? 0;

    app.main();
    await tester.pump();
    await _realWait(tester, 2);

    // 等待主界面就绪（profile 版冷启动较慢，DB 加载完成才有 AppBar 入口）
    var menu = find.byIcon(Icons.menu);
    for (var i = 0; i < 100 && menu.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    if (menu.evaluate().isEmpty) {
      final texts = find
          .byType(Text)
          .evaluate()
          .take(12)
          .map((e) => (e.widget as Text).data ?? '')
          .where((t) => t.isNotEmpty)
          .toList();
      // ignore: avoid_print
      print('PERF_DIAG_NO_MENU scaffolds=${find.byType(Scaffold).evaluate().length} '
          'drawers=${find.byType(Drawer).evaluate().length} texts=$texts');
    }

    // ---- 阶段 1：静止基线 ----
    current = 'idle';
    await _realWait(tester, 1);

    // ---- 阶段 2：打开抽屉动画 ----
    expect(menu, findsWidgets, reason: '未找到 AppBar 抽屉入口图标（界面未就绪）');
    current = 'drawer_open';
    await tester.tap(menu.first);
    await _settle(tester, frames: 60);

    final drawerList = find.descendant(
      of: find.byType(Drawer),
      matching: find.byType(ListView),
    );
    expect(drawerList, findsOneWidget, reason: '抽屉内未找到会话 ListView');
    final itemCount = find
        .descendant(of: find.byType(Drawer), matching: find.byType(ListTile))
        .evaluate()
        .length;
    // ignore: avoid_print
    print('PERF_ITEM_COUNT=$itemCount');

    // ---- 阶段 3：慢速拖动（不触发惯性）----
    current = 'drag_slow';
    final center = tester.getCenter(drawerList);
    final g1 = await tester.startGesture(center);
    for (var i = 0; i < 10; i++) {
      await g1.moveBy(const Offset(0, -40));
      await tester.pump(const Duration(milliseconds: 40));
    }
    await g1.up();
    await _settle(tester, frames: 30);
    await _drain(tester);

    // 回到顶部，保证两轮 fling 起点一致
    await _scrollToTop(tester, drawerList);

    // ---- 阶段 4：第一次快速 fling（含冷缓存影响）----
    current = 'fling_fast_1';
    await tester.fling(drawerList, const Offset(0, -420), 5000);
    await _settle(tester, frames: 120);
    await _drain(tester);

    await _scrollToTop(tester, drawerList);

    // ---- 阶段 5：第二次快速 fling（热缓存对照）----
    current = 'fling_fast_2';
    await tester.fling(drawerList, const Offset(0, -420), 5000);
    await _settle(tester, frames: 120);
    await _drain(tester);
    await _drain(tester);
    current = null;

    final report = <String, dynamic>{
      'refresh_rate_hz': refreshRate,
      'frame_budget_ms_60hz': 16.67,
      'frame_budget_ms_actual': refreshRate > 0 ? 1000.0 / refreshRate : 16.67,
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

/// 真实等待（live binding 下 pump 会推进真实时间）。
Future<void> _realWait(WidgetTester tester, double seconds) async {
  final end = DateTime.now().add(
    Duration(milliseconds: (seconds * 1000).round()),
  );
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// 连续 pump 指定帧数，让惯性滚动自然走完。
Future<void> _settle(WidgetTester tester, {required int frames}) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// 等待 FrameTiming 回调批量回传后再清零，保证阶段边界。
Future<void> _drain(WidgetTester tester) async {
  await _realWait(tester, 1.2);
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
      'items=${report['visible_item_count']}');
  for (final s in report['stages'] as List<dynamic>) {
    final m = s as Map<String, dynamic>;
    sb.writeln('[${m['stage']}] frames=${m['frames']} '
        'ui(avg/p50/p95/max)=${m['ui_avg']}/${m['ui_p50']}/${m['ui_p95']}/${m['ui_max']} '
        'raster(avg/p50/p95/max)=${m['raster_avg']}/${m['raster_p50']}/${m['raster_p95']}/${m['raster_max']} '
        'overBudget(ui/raster)=${m['ui_over_budget_actual']}/${m['raster_over_budget_actual']}');
  }
  return sb.toString();
}
