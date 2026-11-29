import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/application/providers/ui_state_provider.dart';
import 'package:llm_chat_app/core/accessibility.dart';
import 'package:llm_chat_app/core/glass.dart';
import 'package:llm_chat_app/presentation/desktop/desktop_glass.dart';

/// Talkroom macOS 重构 P2 原生玻璃材质回归测试。
///
/// 覆盖：原生材质标识解析、系统「降低透明度」回退、通道读取失败回退，
/// 以及玻璃区域底（[DesktopGlassSurface]）在材质可用/不可用时分别输出
/// 透明与纯色，并对 provider 变化实时响应。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P2 原生材质类型解析', () {
    test('原生标识映射到 DesktopGlassKind，未知值一律回退 none', () {
      expect(AppGlass.parseKind('liquid'), DesktopGlassKind.liquid);
      expect(AppGlass.parseKind('vibrancy'), DesktopGlassKind.vibrancy);
      expect(AppGlass.parseKind('none'), DesktopGlassKind.none);
      expect(AppGlass.parseKind(''), DesktopGlassKind.none);
      expect(AppGlass.parseKind(null), DesktopGlassKind.none);
      expect(AppGlass.parseKind('unknown'), DesktopGlassKind.none);
    });

    test('系统「降低透明度」时材质强制回退纯色（辅助功能优先）', () {
      addTearDown(() {
        AppAccessibility.reduceTransparency = false;
        AppGlass.kind = DesktopGlassKind.none;
      });

      AppAccessibility.reduceTransparency = false;
      AppGlass.kind = DesktopGlassKind.liquid;
      expect(AppGlass.effectiveKind, DesktopGlassKind.liquid);

      AppAccessibility.reduceTransparency = true;
      expect(
        AppGlass.effectiveKind,
        DesktopGlassKind.none,
        reason: '系统要求降低透明度时不得再依赖玻璃材质',
      );

      // 无材质时无论辅助功能如何都保持 none。
      AppAccessibility.reduceTransparency = false;
      AppGlass.kind = DesktopGlassKind.none;
      expect(AppGlass.effectiveKind, DesktopGlassKind.none);
    });

    test('读取原生通道：注入成功得到对应材质，通道异常回退 none', () async {
      // 测试环境 defaultTargetPlatform 默认非 macOS，需显式置为 macOS
      // 才会真正走原生通道（非 macOS 直接跳过、保持 none）。
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() {
        messenger.setMockMethodCallHandler(AppGlass.channel, null);
        AppGlass.resetForTesting();
        debugDefaultTargetPlatformOverride = null;
      });

      messenger.setMockMethodCallHandler(AppGlass.channel, (call) async {
        expect(call.method, 'getBackdrop');
        return <Object?, Object?>{'kind': 'liquid'};
      });
      AppGlass.resetForTesting();
      await AppGlass.load();
      expect(AppGlass.kind, DesktopGlassKind.liquid);

      messenger.setMockMethodCallHandler(AppGlass.channel, (call) async {
        return <Object?, Object?>{'kind': 'vibrancy'};
      });
      AppGlass.resetForTesting();
      await AppGlass.load();
      expect(AppGlass.kind, DesktopGlassKind.vibrancy);

      messenger.setMockMethodCallHandler(AppGlass.channel, (call) async {
        throw PlatformException(code: 'unavailable');
      });
      AppGlass.resetForTesting();
      await AppGlass.load();
      expect(
        AppGlass.kind,
        DesktopGlassKind.none,
        reason: '通道异常必须静默回退纯色，不能抛给界面',
      );

      // 幂等：重复 load 不再触发通道。
      messenger.setMockMethodCallHandler(AppGlass.channel, (call) async {
        fail('材质只应在启动时读取一次');
      });
      await AppGlass.load();
      expect(AppGlass.kind, DesktopGlassKind.none);
    });
  });

  group('P2 玻璃区域底', () {
    const fallback = Color(0xFF123456);

    Future<void> pumpSurface(WidgetTester tester, DesktopGlassKind kind) {
      return tester.pumpWidget(ProviderScope(
        overrides: [
          desktopGlassKindProvider.overrideWith((ref) => kind),
        ],
        child: MaterialApp(
          home: const DesktopGlassSurface(
            fallbackColor: fallback,
            child: SizedBox(width: 10, height: 10),
          ),
        ),
      ));
    }

    Color surfaceColor(WidgetTester tester) {
      final box = tester.widget<DecoratedBox>(
        find
            .descendant(
              of: find.byType(DesktopGlassSurface),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      return (box.decoration as BoxDecoration).color!;
    }

    testWidgets('玻璃可用时完全透明，让窗口底层原生材质透出', (tester) async {
      await pumpSurface(tester, DesktopGlassKind.liquid);
      expect(surfaceColor(tester), Colors.transparent);

      await pumpSurface(tester, DesktopGlassKind.vibrancy);
      expect(surfaceColor(tester), Colors.transparent);
    });

    testWidgets('玻璃不可用时回退纯色（与 P1-A 视觉一致）', (tester) async {
      await pumpSurface(tester, DesktopGlassKind.none);
      expect(surfaceColor(tester), fallback);
    });

    testWidgets('材质状态变化时实时切换透明/纯色', (tester) async {
      await pumpSurface(tester, DesktopGlassKind.none);
      expect(surfaceColor(tester), fallback);

      final container = ProviderScope.containerOf(
        tester.element(find.byType(DesktopGlassSurface)),
      );
      container.read(desktopGlassKindProvider.notifier).state =
          DesktopGlassKind.liquid;
      await tester.pump();
      expect(surfaceColor(tester), Colors.transparent);

      container.read(desktopGlassKindProvider.notifier).state =
          DesktopGlassKind.none;
      await tester.pump();
      expect(surfaceColor(tester), fallback);
    });
  });
}
