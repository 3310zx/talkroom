import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/application/providers/active_task_scheduler_provider.dart';
import 'package:llm_chat_app/application/providers/database_provider.dart';
import 'package:llm_chat_app/application/providers/local_notifications_provider.dart';
import 'package:llm_chat_app/application/providers/ui_state_provider.dart';
import 'package:llm_chat_app/core/theme.dart';
import 'package:llm_chat_app/data/database/app_database.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_chat_actions.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_shell.dart';
import 'package:llm_chat_app/presentation/home_page.dart';
import 'package:llm_chat_app/presentation/menu_commands.dart';
import 'package:llm_chat_app/services/active_task_scheduler.dart';
import 'package:llm_chat_app/services/llm_client.dart';
import 'package:llm_chat_app/services/local_notifications_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 测试专用调度器：start() 不启动周期 Timer，避免测试结束时残留 Timer。
class _NoopActiveTaskScheduler extends ActiveTaskScheduler {
  _NoopActiveTaskScheduler(AppDatabase db)
      : super(
          activeTaskRepository: db.activeTaskRepository,
          apiConfigRepository: db.apiConfigRepository,
          conversationRepository: db.conversationRepository,
          messageRepository: db.messageRepository,
          memoryRepository: db.memoryRepository,
          settingsRepository: db.settingsRepository,
          notifications: LocalNotificationsService(),
          llmClient: LlmClient(),
          onTasksChanged: () async {},
          onConversationsChanged: () async {},
        );

  @override
  void start() {
    // 测试中不启动周期调度。
  }
}

/// Talkroom macOS 重构 P3 回归测试。
///
/// 覆盖：标题栏工具栏承载会话参数 / 导出 / 压缩上下文 / 详情四个动作、
/// 详情面板开关、侧栏折叠状态落盘（模拟重启后恢复）、菜单命令转发。
void main() {
  group('P3 macOS 标题栏工具栏与持久化', () {
    late AppDatabase appDb;
    late Directory tmpDir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tmpDir = Directory.systemTemp.createTempSync('llm_chat_desktop_p3');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async {
          if (call.method == 'getApplicationSupportDirectory') {
            return tmpDir.path;
          }
          return null;
        },
      );
      appDb = AppDatabase.instance;
      await appDb.open();
    });

    tearDownAll(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      );
      try {
        await appDb.db.close();
      } catch (_) {}
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
      // 还原平台覆盖，避免影响其它测试文件。
      debugDefaultTargetPlatformOverride = null;
    });

    setUp(() async {
      // 每个用例从「展开」开始，避免上一个用例落盘值影响初始态。
      await appDb.settingsRepository
          .remove(DesktopSidebarCollapsedNotifier.storageKey);
    });

    Future<void> pumpHome(WidgetTester tester,
        {Size size = const Size(1400, 900)}) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(appDb),
            localNotificationsServiceProvider
                .overrideWithValue(LocalNotificationsService()),
            activeTaskSchedulerProvider
                .overrideWithValue(_NoopActiveTaskScheduler(appDb)),
          ],
          child: const MaterialApp(home: HomePage()),
        ),
      );
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> disposeHome(WidgetTester tester) async {
      final element = tester.element(find.byType(HomePage));
      ProviderScope.containerOf(element)
          .read(activeTaskSchedulerProvider)
          .stop();
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    }

    testWidgets('标题栏工具栏承载会话动作与详情开关，未选中会话时动作禁用', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpHome(tester);

      expect(find.byKey(DesktopShell.titleBarKey), findsOneWidget);

      if (md1Enabled) {
        final overflow = find.byTooltip('更多操作');
        expect(overflow, findsOneWidget);
        await tester.tap(overflow);
        await tester.pumpAndSettle();
        expect(find.text(DesktopShortcuts.conversationParamsHint), findsOneWidget);
        expect(find.text(DesktopShortcuts.exportConversationHint), findsOneWidget);
        expect(find.text(DesktopShortcuts.compressContextHint), findsOneWidget);
        expect(find.text('展开详情面板（⌘I）'), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
      } else {
        // 原生毛玻璃顶栏：四个动作直接平铺在标题栏右侧，未选中会话时会话动作禁用。
        final titleBar = find.byKey(DesktopShell.titleBarKey);
        final paramsBtn = find.descendant(
          of: titleBar,
          matching: find.byWidgetPredicate(
            (w) =>
                w is IconButton &&
                w.tooltip == DesktopShortcuts.conversationParamsHint,
          ),
        );
        expect(paramsBtn, findsOneWidget);
        expect(find.byTooltip(DesktopShortcuts.exportConversationHint), findsOneWidget);
        expect(find.byTooltip(DesktopShortcuts.compressContextHint), findsOneWidget);
        expect(find.byTooltip('展开详情面板（⌘I）'), findsOneWidget);
        expect(tester.widget<IconButton>(paramsBtn).onPressed, isNull);
      }

      // 回归校验：macOS 空态区域必须撑满宽度（不因 Stack 收缩压成竖排文字）。
      final emptyText = find.textContaining('选择会话开始聊天');
      expect(emptyText, findsOneWidget);
      expect(tester.getSize(emptyText).width, greaterThan(120));

      debugDefaultTargetPlatformOverride = null;
      await disposeHome(tester);
    });

    testWidgets('详情开关在标题栏点击与 ⌘I 菜单命令下均生效', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpHome(tester);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopShell)),
      );
      expect(container.read(detailPanelVisibleProvider), isFalse);
      expect(find.byKey(DesktopShell.detailPanelKey), findsNothing);

      if (md1Enabled) {
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('展开详情面板（⌘I）'));
        await tester.pumpAndSettle();
      } else {
        await tester.tap(find.byTooltip('展开详情面板（⌘I）'));
        await tester.pumpAndSettle();
      }
      expect(container.read(detailPanelVisibleProvider), isTrue);
      expect(find.byKey(DesktopShell.detailPanelKey), findsOneWidget);

      if (md1Enabled) {
        await tester.tap(find.byTooltip('更多操作'));
        await tester.pumpAndSettle();
        expect(find.text('收起详情面板（⌘I）'), findsOneWidget);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
      } else {
        expect(
          find.descendant(
            of: find.byKey(DesktopShell.titleBarKey),
            matching: find.byTooltip('收起详情面板（⌘I）'),
          ),
          findsOneWidget,
        );
      }

      // 菜单栏命令（⌘I 快捷键同样走该命令）反向切换。
      MenuCommandBus.fire(MenuAction.toggleDetailPanel);
      await tester.pump();
      expect(container.read(detailPanelVisibleProvider), isFalse);
      expect(find.byKey(DesktopShell.detailPanelKey), findsNothing);

      debugDefaultTargetPlatformOverride = null;
      await disposeHome(tester);
    });

    test('折叠状态落盘到 settings 表，重启后新实例恢复折叠', () async {
      final first = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(appDb)],
      );
      // 先读一次触发 Notifier 构建，再等待设置表异步恢复（初始应为展开）。
      expect(first.read(desktopSidebarCollapsedProvider), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(first.read(desktopSidebarCollapsedProvider), isFalse);

      await first
          .read(desktopSidebarCollapsedProvider.notifier)
          .setCollapsed(true);
      expect(first.read(desktopSidebarCollapsedProvider), isTrue);
      expect(
        await appDb.settingsRepository
            .getValue(DesktopSidebarCollapsedNotifier.storageKey),
        '1',
      );
      first.dispose();

      // 模拟重启：全新容器从设置表恢复折叠态。
      final restarted = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(appDb)],
      );
      addTearDown(restarted.dispose);
      // 先读一次触发构建，再等待从设置表恢复折叠态。
      restarted.read(desktopSidebarCollapsedProvider);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(restarted.read(desktopSidebarCollapsedProvider), isTrue);

      // 复位，避免影响其它用例。
      await restarted
          .read(desktopSidebarCollapsedProvider.notifier)
          .setCollapsed(false);
      expect(
        await appDb.settingsRepository
            .getValue(DesktopSidebarCollapsedNotifier.storageKey),
        '0',
      );
    });
  });
}
