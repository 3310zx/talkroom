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
import 'package:llm_chat_app/data/database/app_database.dart';
import 'package:llm_chat_app/domain/models/conversation.dart';
import 'package:llm_chat_app/presentation/chat/chat_page.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_glass.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_sidebar.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_shell.dart';
import 'package:llm_chat_app/presentation/home_page.dart';
import 'package:llm_chat_app/presentation/session_list/session_list_page.dart';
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

/// Talkroom macOS 重构 P1-A 回归测试。
///
/// 覆盖：侧栏时间分组纯逻辑、macOS 桌面外壳两栏形态（含 ChatPage 内嵌
/// 模式不再渲染 AppBar / Drawer）、侧栏折叠后内容区占满窗口、
/// 以及「非 macOS 仍走原 840dp 平板分支」的隔离性。
void main() {
  group('P1-A 侧栏时间分组', () {
    int ms(DateTime time) => time.millisecondsSinceEpoch;

    test('按置顶/今天/昨天/最近 7 天/最近 30 天/更早分组，归档会话不入侧栏', () {
      final now = DateTime(2026, 11, 26, 10);
      final conversations = <Conversation>[
        // 置顶：即便很旧也进「置顶」组。
        Conversation(
          id: 1,
          title: '置顶会话',
          pinned: true,
          updatedAt: ms(now.subtract(const Duration(days: 120))),
          createdAt: ms(now.subtract(const Duration(days: 120))),
        ),
        Conversation(
          id: 2,
          title: '今天会话',
          updatedAt: ms(now.subtract(const Duration(minutes: 30))),
          createdAt: ms(now.subtract(const Duration(minutes: 30))),
        ),
        Conversation(
          id: 3,
          title: '昨天会话',
          updatedAt: ms(now.subtract(const Duration(days: 1))),
          createdAt: ms(now.subtract(const Duration(days: 1))),
        ),
        Conversation(
          id: 4,
          title: '三天前会话',
          updatedAt: ms(now.subtract(const Duration(days: 3))),
          createdAt: ms(now.subtract(const Duration(days: 3))),
        ),
        Conversation(
          id: 5,
          title: '二十天前会话',
          updatedAt: ms(now.subtract(const Duration(days: 20))),
          createdAt: ms(now.subtract(const Duration(days: 20))),
        ),
        Conversation(
          id: 6,
          title: '很久以前会话',
          updatedAt: ms(now.subtract(const Duration(days: 200))),
          createdAt: ms(now.subtract(const Duration(days: 200))),
        ),
        // 归档会话：侧栏不展示。
        Conversation(
          id: 7,
          title: '归档会话',
          archived: true,
          updatedAt: ms(now),
          createdAt: ms(now),
        ),
      ];

      final groups = groupConversationsByTime(conversations, now: now);

      expect(
        groups.map((g) => g.label).toList(),
        <String>['置顶', '今天', '昨天', '最近 7 天', '最近 30 天', '更早'],
      );
      expect(
        groups.expand((g) => g.conversations).map((c) => c.id).toList(),
        <int?>[1, 2, 3, 4, 5, 6],
      );
    });

    test('空列表返回空分组；组内按 updatedAt 倒序', () {
      expect(
        groupConversationsByTime(const <Conversation>[], now: DateTime.now()),
        isEmpty,
      );

      final now = DateTime(2026, 11, 26, 10);
      final groups = groupConversationsByTime(
        <Conversation>[
          Conversation(
            id: 1,
            updatedAt: now.millisecondsSinceEpoch - 1000,
            createdAt: now.millisecondsSinceEpoch - 1000,
          ),
          Conversation(
            id: 2,
            updatedAt: now.millisecondsSinceEpoch,
            createdAt: now.millisecondsSinceEpoch,
          ),
        ],
        now: now,
      );
      expect(groups.single.label, '今天');
      expect(
          groups.single.conversations.map((c) => c.id).toList(), <int?>[2, 1]);
    });
  });

  group('P1-A macOS 桌面外壳', () {
    late AppDatabase appDb;
    late Directory tmpDir;

    setUpAll(() async {
      // 必须在真实异步环境（非 testWidgets 的 FakeAsync）中打开 FFI 数据库。
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tmpDir = Directory.systemTemp.createTempSync('llm_chat_desktop_test');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
        if (call.method == 'getApplicationSupportDirectory') {
          return tmpDir.path;
        }
        return null;
      });
      appDb = AppDatabase.instance;
      await appDb.open();
    });

    tearDownAll(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
              const MethodChannel('plugins.flutter.io/path_provider'), null);
      try {
        await appDb.db.close();
      } catch (_) {}
      try {
        tmpDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    /// 建立真实 HomePage 树（含 FFI 数据库与通知服务 override）。
    Future<void> pumpHome(
      WidgetTester tester, {
      Size size = const Size(1400, 900),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(appDb),
          localNotificationsServiceProvider
              .overrideWithValue(LocalNotificationsService()),
          activeTaskSchedulerProvider
              .overrideWithValue(_NoopActiveTaskScheduler(appDb)),
        ],
        child: const MaterialApp(home: HomePage()),
      ));
      // 等待启动链（配置/会话/设置/主动消息加载）完成并落定一帧。
      await tester.pump(const Duration(milliseconds: 400));
    }

    /// 停止主动消息调度器并卸载树（避免残留周期 Timer）。
    Future<void> disposeHome(WidgetTester tester) async {
      final element = tester.element(find.byType(HomePage));
      ProviderScope.containerOf(element)
          .read(activeTaskSchedulerProvider)
          .stop();
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
    }

    testWidgets('macOS 1400dp：进入桌面外壳，左侧 280dp 侧栏 + 右侧内容区两栏', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpHome(tester);

      // 桌面外壳接管：不再出现平板端的 rail / 底部导航。
      expect(find.byType(DesktopShell), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(SessionListPage), findsNothing);

      // 两栏结构：侧栏 280dp，内容区嵌入聊天页。
      expect(find.byType(DesktopSidebar), findsOneWidget);
      expect(
        tester.getSize(find.byType(DesktopSidebar)).width,
        DesktopSidebar.width,
      );

      final chatPage = tester.widget<ChatPage>(find.byType(ChatPage));
      expect(chatPage.embedded, isTrue,
          reason: '桌面外壳内嵌的聊天页必须走 embedded 模式（由 shell 承担标题栏）');

      // 内嵌聊天页不再渲染自己的 AppBar 与移动端会话抽屉。
      expect(
        find.descendant(
          of: find.byType(ChatPage),
          matching: find.byType(AppBar),
        ),
        findsNothing,
      );
      expect(find.byType(Drawer), findsNothing);
      // shell 自带标题栏（含侧栏折叠按钮）。
      expect(find.byKey(DesktopShell.titleBarKey), findsOneWidget);
      expect(find.byTooltip('隐藏侧栏（⌘⌃S）'), findsOneWidget);

      // P2：侧栏 + 工具栏两处玻璃材质区域均已接管（默认无材质时回退纯色）。
      expect(find.byType(DesktopGlassSurface), findsNWidgets(2));

      debugDefaultTargetPlatformOverride = null;
      await disposeHome(tester);
    });

    testWidgets('macOS 侧栏折叠后内容区占满窗口，且折叠状态被记忆', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpHome(tester);

      expect(
        tester.getSize(find.byKey(DesktopShell.contentKey)).width,
        1400 - DesktopSidebar.width - 1, // 减去侧栏与 1dp 分隔线
      );

      // 折叠：点击标题栏按钮。
      await tester.tap(find.byTooltip('隐藏侧栏（⌘⌃S）'));
      await tester.pump();

      expect(find.byType(DesktopSidebar), findsNothing);
      expect(
        tester.getSize(find.byKey(DesktopShell.contentKey)).width,
        1400,
        reason: '侧栏折叠后内容区应占满整个窗口宽度',
      );

      // 状态记忆：provider 记录折叠态，重排（改窗口宽度）后仍保持折叠。
      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopShell)),
      );
      expect(container.read(desktopSidebarCollapsedProvider), isTrue);

      tester.view.physicalSize = const Size(1200, 900);
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byType(DesktopSidebar), findsNothing);
      expect(
        tester.getSize(find.byKey(DesktopShell.contentKey)).width,
        1200,
      );

      // 展开：侧栏回来且恢复 280dp。
      await tester.tap(find.byTooltip('显示侧栏（⌘⌃S）'));
      await tester.pump();
      expect(find.byType(DesktopSidebar), findsOneWidget);
      expect(
        tester.getSize(find.byType(DesktopSidebar)).width,
        DesktopSidebar.width,
      );
      expect(container.read(desktopSidebarCollapsedProvider), isFalse);

      debugDefaultTargetPlatformOverride = null;
      await disposeHome(tester);
    });

    testWidgets('非 macOS 平台 1200dp：仍走原 840dp 宽屏分支（rail + 会话列表）',
        (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      await pumpHome(tester, size: const Size(1200, 900));

      expect(find.byType(DesktopShell), findsNothing);
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(SessionListPage), findsOneWidget);
      expect(find.byType(ChatPage), findsOneWidget);

      debugDefaultTargetPlatformOverride = null;
      await disposeHome(tester);
    });
  });
}
