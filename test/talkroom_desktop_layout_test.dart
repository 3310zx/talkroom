import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:llm_chat_app/application/providers/ui_state_provider.dart';
import 'package:llm_chat_app/core/constants.dart';

/// Talkroom 桌面与平板布局关键逻辑：
/// - 桌面端（macOS）与平板端（Android/iOS）：详情面板均默认隐藏（两栏：会话列表+聊天区）；
/// - 点击顶栏「详情面板」按钮或 ⌘I 按需展开/收起；
/// - 产品名统一为 Talkroom。
void main() {
  test('产品名统一为 Talkroom（不再使用 LLM Chat）', () {
    expect(AppConstants.appName, 'Talkroom');
    expect(AppConstants.appName, isNot(contains('LLM Chat')));
  });

  test('桌面端与平板端详情面板均默认隐藏（两栏宽敞布局）', () {
    // macOS 桌面端：默认两栏（无详情面板），点击详情按钮才展开。
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final macContainer = ProviderContainer();
    addTearDown(macContainer.dispose);
    expect(macContainer.read(detailPanelVisibleProvider), isFalse,
        reason: 'macOS 桌面端详情面板默认隐藏，保证两栏布局');

    // 平板端（Android）：默认同样为两栏，留出宽敞核心聊天区，按需展开详情面板。
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final tabletContainer = ProviderContainer();
    addTearDown(tabletContainer.dispose);
    expect(tabletContainer.read(detailPanelVisibleProvider), isFalse,
        reason: '平板端详情面板默认隐藏，点击顶栏详情按钮按需展开');
  });
}
