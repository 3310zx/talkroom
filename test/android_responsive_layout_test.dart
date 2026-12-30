import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/application/providers/active_task_scheduler_provider.dart';
import 'package:llm_chat_app/application/providers/database_provider.dart';
import 'package:llm_chat_app/application/providers/local_notifications_provider.dart';
import 'package:llm_chat_app/data/database/app_database.dart';
import 'package:llm_chat_app/presentation/chat/chat_detail_panel.dart';
import 'package:llm_chat_app/presentation/chat/chat_page.dart';
import 'package:llm_chat_app/presentation/chat/chat_session_drawer.dart';
import 'package:llm_chat_app/presentation/home_page.dart';
import 'package:llm_chat_app/presentation/session_list/session_list_page.dart';
import 'package:llm_chat_app/services/active_task_scheduler.dart';
import 'package:llm_chat_app/services/llm_client.dart';
import 'package:llm_chat_app/services/local_notifications_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
  void start() {}
}

void main() {
  group('Android 横竖屏与平板自适应布局', () {
    late AppDatabase appDb;
    late Directory tmpDir;

    setUpAll(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tmpDir = Directory.systemTemp.createTempSync('llm_chat_android_layout');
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
      debugDefaultTargetPlatformOverride = null;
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
    });

    Future<void> pumpAtSize(WidgetTester tester, Size size) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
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
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> disposeHome(WidgetTester tester) async {
      final element = tester.element(find.byType(HomePage));
      ProviderScope.containerOf(element)
          .read(activeTaskSchedulerProvider)
          .stop();
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 31));
      debugDefaultTargetPlatformOverride = null;
    }

    testWidgets('手机竖屏 412x915：底部 NavigationBar + ChatPage 避让重复底边距',
        (tester) async {
      await pumpAtSize(tester, const Size(412, 915));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationRail), findsNothing);
      final chat = tester.widget<ChatPage>(find.byType(ChatPage));
      expect(chat.bottomNavPresent, isTrue);
      await disposeHome(tester);
    });

    testWidgets('手机横屏 915x412：左侧紧凑 NavigationRail，不硬塞双栏', (tester) async {
      await pumpAtSize(tester, const Size(915, 412));
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(SessionListPage), findsNothing);
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.extended, isFalse);
      await disposeHome(tester);
    });

    testWidgets('折叠屏/中等竖屏 700x900：左侧 NavigationRail + 单栏', (tester) async {
      await pumpAtSize(tester, const Size(700, 900));
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byType(SessionListPage), findsNothing);
      await disposeHome(tester);
    });

    testWidgets('平板横屏 1200x800：默认两栏且 NavigationRail 保持紧凑态，可按需展开详情面板',
        (tester) async {
      await pumpAtSize(tester, const Size(1200, 800));
      expect(find.byType(NavigationRail), findsOneWidget);
      expect(find.byType(SessionListPage), findsOneWidget);
      expect(find.byType(ChatPage), findsOneWidget);
      expect(find.byType(ChatDetailPanel), findsNothing);
      final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
      expect(rail.extended, isFalse);

      await tester.tap(find.byTooltip('详情面板'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChatDetailPanel), findsOneWidget);

      await tester.tap(find.byTooltip('收起详情面板'));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ChatDetailPanel), findsNothing);
      await disposeHome(tester);
    });

    testWidgets('宽横屏下 ChatSessionDrawer 宽度上限钳制在 360dp', (tester) async {
      tester.view.physicalSize = const Size(800, 412);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(appDb)],
          child: const MaterialApp(
            home: Scaffold(body: ChatSessionDrawer()),
          ),
        ),
      );
      await tester.pump();
      expect(tester.getSize(find.byType(Drawer)).width, 360.0);
    });
  });
}
