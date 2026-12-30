import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../application/providers/api_configs_provider.dart';
import '../../application/providers/conversations_provider.dart';
import '../../application/providers/database_provider.dart';
import '../../application/providers/memories_provider.dart';
import '../../application/providers/messages_provider.dart';
import '../../application/providers/settings_provider.dart';
import '../../application/providers/ui_state_provider.dart';
import '../../core/android_share_service.dart';
import '../../core/constants.dart';
import '../../core/file_io.dart' as file_io;
import '../../core/macos_desktop_input.dart';
import '../../core/md1_tokens.dart';
import '../../core/model_capabilities.dart';
import '../../core/platform.dart';
import '../../core/theme.dart';
import '../../core/utils.dart';
import '../../data/secure_storage/api_key_store.dart';
import '../../domain/models/api_config.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/memory_item.dart';
import '../../domain/models/message.dart';
import '../../services/llm_client.dart';
import '../../services/mcp/mcp_client.dart';
import '../../services/context_assembler.dart';
import '../../services/context_compressor.dart';
import '../../services/conversation_exporter.dart';
import '../../services/attachment_parser.dart';
// P3：macOS 原生工具栏 / 菜单栏的会话动作由此页接管。
import '../desktop/desktop_chat_actions.dart';
import '../api_config/api_config_list_page.dart';
import '../api_config/model_picker_sheet.dart';
import '../search/global_search_page.dart';
import '../widgets/message_bubble.dart';
import 'chat_session_drawer.dart';
import 'conversation_param_page.dart';

/// 聊天页（三栏中间栏 / 移动端聊天 Tab）。
///
/// M0 对话闭环：输入发送 → 用户消息即时落库并显示 → LLM SSE 流式请求 →
/// 增量更新助手气泡 → 完成/失败/停止三态落库；顶栏展示当前 API/模型名；
/// 未配置 API 时给出引导跳设置页。
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({
    super.key,
    this.embedded = false,
    this.bottomNavPresent = false,
  });

  /// macOS 桌面端内嵌模式（P1-A 结构分离）。
  ///
  /// 为 true 时由桌面外壳（DesktopShell）承担 Scaffold 与标题栏：本页不再
  /// 渲染自己的 AppBar（标题/模型副标题/搜索/参数/导出/详情按钮）与移动端
  /// 会话抽屉，避免与 shell 标题栏重复。默认 false，平板/手机路径行为不变。
  final bool embedded;

  /// 外层是否已渲染底部 NavigationBar（竖屏手机单栏）。
  ///
  /// 为 true 时底部系统手势条已由 NavigationBar 消费，输入栏不再重复叠加
  /// `viewPadding.bottom`，避免两者之间出现多余空白。
  final bool bottomNavPresent;

  /// M3：附件大小上限（20MB），与文件选择器联动做发送前预检。
  static const int kMaxAttachmentBytes = 20 * 1024 * 1024;

  /// M3：附件大小预检。超过上限时返回错误文案（用户可见），否则返回 null。
  static String? checkAttachmentSize(int sizeBytes) {
    if (sizeBytes <= 0) return null;
    if (sizeBytes > kMaxAttachmentBytes) {
      final mb = sizeBytes / (1024 * 1024);
      return '附件 ${mb.toStringAsFixed(1)}MB 超过 20MB 上限，已拒绝发送';
    }
    return null;
  }

  /// v1.1.2：发送前模型多模态预检。
  ///
  /// 命中已知纯文本模型名单且携带附件时，返回用户可见提示（与
  /// llm_client 400 分支文案风格一致），避免「发送后等 400 才报错」；
  /// 未命中名单的模型不打扰（由发送时 400 分支兜底）。
  static const List<String> _knownTextOnlyModels = [
    'gpt-3.5',
    'text-davinci',
    'text-curie',
    'text-babbage',
    'deepseek-chat',
    'deepseek-reasoner',
    'qwen-turbo',
    'glm-4-flash',
    'glm-4-air',
    'moonshot-v1-8k',
    'moonshot-v1-32k',
    'moonshot-v1-128k',
    'kimi',
    'ernie-bot',
    'ernie-3.5',
    'ernie-4.0',
  ];

  /// 发送前模型多模态预检。无附件或模型未知/支持多模态时返回 null。
  ///
  /// v1.2.1：文件解析成功后（parseStatus == done 且含文本）不再视为
  /// 「文件输入」——解析文本以纯文本块发送，纯文本模型可正常接收；
  /// 图片与解析失败/未解析文件仍按原逻辑拦截。
  static String? checkAttachmentModelSupport(
      String model, List<MessageAttachment> attachments) {
    if (attachments.isEmpty) return null;
    final lower = model.toLowerCase();
    final isTextOnly = _knownTextOnlyModels.any((m) => lower.contains(m));
    if (!isTextOnly) return null;
    final hasImage = attachments.any((a) => a.isImage);
    if (hasImage) {
      return '当前模型不支持图片输入，请更换支持多模态的模型或移除图片后直接发送文字';
    }
    final hasFile = attachments.any((a) => !a.isImage && !a.hasParsedText);
    if (hasFile) {
      return '当前模型不支持文件输入，请更换支持文件/多模态的模型或移除文件后直接发送文字';
    }
    return null;
  }

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  static const int _historyLimit = 20;

  /// v1.2.25：压缩互斥闸门（自动 / 手动共用，解决并发双打摘要请求；
  /// 并用版本号做「清除摘要」与「压缩写回」的乐观锁）。
  final CompressionGate _compressionGate = CompressionGate();

  /// 是否有压缩正在进行（只读视图，UI 与守卫统一读取此值）。
  bool get _isCompressing => _compressionGate.isBusy;

  /// v1.2.24：自动压缩失败熔断（页面级内存状态，不落库）。
  /// 连续失败 3 次后本会话暂停自动压缩；v1.2.25 起按会话保留计数，
  /// 仅在压缩成功时清零（切换会话不再清零）。
  final AutoCompressionCircuitBreaker _compressionBreaker =
      AutoCompressionCircuitBreaker();

  final TextEditingController _inputController = TextEditingController();
  late final FocusNode _inputFocusNode = FocusNode(onKeyEvent: _handleInputKeyEvent);
  final ScrollController _scrollController = ScrollController();
  final GlobalKey<_MessageListViewState> _listViewKey =
      GlobalKey<_MessageListViewState>();
  final Map<int, GlobalKey> _messageKeys = {};
  bool _jumpingToPrevious = false;

  /// v1.2.20：消息 item 构建缓存 —— 流式增量/滚动时仅重建内容发生变化的
  /// 消息（引用 identical 判断），其余条目直接复用上次构建的 widget，
  /// 消除长会话列表每次增量对全部可见消息的重复构造与 element diff。
  /// 会话切换/消息删除导致列表缩短时按计数差异惰性清空。
  final Map<int, Widget> _messageItemCache = {};
  final Map<int, ChatMessage> _messageItemSource = {};

  /// v1.2.18：消息定位 —— 距底部超过该阈值视为「离开最新位置」，
  /// 此时显示悬浮「回到最新 / 返回上一条」按钮组。
  static const double _bottomThreshold = 120.0;

  /// 当前是否位于底部（最新消息）附近；为 false 时展示悬浮定位按钮。
  bool _nearBottom = true;

  /// 进入会话后尚未完成「初始定位到最新消息」，用于在消息加载完成后
  /// 一次性跳到底部，避免停留在列表顶部。
  bool _needsInitialScrollToLatest = true;
  CancelToken? _cancelToken;
  bool _isSending = false;
  int? _currentAssistantId;

  /// 自动滚动节流：两次自动滚动的间隔下限（L6，避免高频动画卡顿）。
  static const Duration _autoScrollThrottle = Duration(milliseconds: 120);
  DateTime _lastAutoScrollAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// 缓存 Notifier 引用，供 H1 在 dispose 后异步终态落库使用
  /// （ref 在 dispose 后不可再用）。
  MessagesNotifier? _messagesNotifier;
  ConversationsNotifier? _conversationsNotifier;

  /// R3「引用」：被引用消息的原文（输入框上方展示引用预览条，可取消）。
  String? _quoteContent;

  /// R9：已选择待发送的附件（相册图片 / 文件），展示在输入框上方可删除。
  final List<MessageAttachment> _pendingAttachments = [];

  /// R8：语音输入状态。
  final SpeechToText _speech = SpeechToText();
  bool _speechAvailable = false;
  bool _speechInitialized = false;
  bool _isListening = false;

  /// 是否已对 API 配置触发过「空态兜底加载」，防止 provider 未初始化/
  /// 加载失败时首页长期误显示「尚未添加 API 配置」。
  bool _apiEmptyLoadTriggered = false;

  @override
  void initState() {
    super.initState();
    // H1：缓存 Notifier，dispose 后异步落库不再依赖 ref/mounted。
    _messagesNotifier = ref.read(messagesProvider.notifier);
    _conversationsNotifier = ref.read(conversationsProvider.notifier);
    // R8：异步探测语音能力（设备/权限不可用时隐藏按钮，不崩溃）。
    _initSpeech();
    // v1.2.18：监听滚动位置，离底时显示「回到最新 / 返回上一条」。
    _scrollController.addListener(_onScrollChanged);
    // P3：macOS 桌面端会话参数 / 导出 / 压缩上下文由窗口标题栏与菜单栏触发，
    // 本页（embedded 模式）只负责实现与注册回调。
    if (AppPlatform.isMacOS) {
      DesktopChatActionBus.register(_handleDesktopAction);
      MacosDesktopInputService.registerDropHandler(_attachFilesFromPaths);
      DesktopPasteInterceptor.onPaste = _handleDesktopPaste;
    }
    if (AppPlatform.isAndroid) {
      AndroidShareService.registerHandler(_handleAndroidShare);
    }
  }

  @override
  void dispose() {
    // P3：注销桌面端动作回调，避免外壳在页面销毁后触发已释放的 State。
    if (AppPlatform.isMacOS) {
      DesktopChatActionBus.unregister(_handleDesktopAction);
      MacosDesktopInputService.unregisterDropHandler(_attachFilesFromPaths);
      if (identical(DesktopPasteInterceptor.onPaste, _handleDesktopPaste)) {
        DesktopPasteInterceptor.onPaste = null;
      }
    }
    if (AppPlatform.isAndroid) {
      AndroidShareService.unregisterHandler(_handleAndroidShare);
    }
    // H1：主动取消进行中的流式请求，避免 dispose 后回调触发 setState。
    _cancelToken?.cancel();
    _cancelToken = null;
    _inputFocusNode.dispose();
    _inputController.dispose();
    _scrollController.removeListener(_onScrollChanged);
    _scrollController.dispose();
    try {
      _speech.cancel();
    } catch (_) {
      // L1：语音取消不抛出未捕获异常。
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = ref.watch(selectedConversationProvider);
    // v1.2.20：顶层不再 watch messagesProvider —— 流式增量只应驱动
    // 列表子树（_MessageListView）重建，顶层 watch 会导致 AppBar / 输入栏
    // / 详情栏随每条增量整页 rebuild。此处改为 read，仅保留下方 listen
    // 用于初始定位与搜索跳转。
    final apiConfigs = ref.watch(apiConfigsProvider);
    // R12：监听到全局搜索跳转目标后滚动定位到对应消息（读取最新列表而非闭包快照）。
    ref.listen(pendingSearchMessageIdProvider, (prev, next) {
      if (next != null) {
        _scrollToMessage(ref.read(messagesProvider), next);
      }
    });
    // v1.2.18：切换会话时标记「待初始定位到最新消息」，
    // 消息列表加载完成后一次性跳到底部（新消息流式增量不再触发）。
    ref.listen(selectedConversationProvider, (prev, next) {
      if (next?.id != prev?.id) {
        _needsInitialScrollToLatest = true;
        _nearBottom = true;
      }
    });
    // v1.2.18：进入会话后消息列表首次加载完成 → 直接定位到最新消息。
    ref.listen(messagesProvider, (prev, next) {
      if (_needsInitialScrollToLatest && next.isNotEmpty) {
        _needsInitialScrollToLatest = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _jumpToLatest();
        });
      }
    });
    // 兜底：列表为空且 provider 从未成功加载时，主动补一次加载，
    // 避免「尚未添加 API 配置」误报（数据实际存在但 state 未就绪）。
    final apiNotifier = ref.read(apiConfigsProvider.notifier);
    if (apiConfigs.isEmpty && !apiNotifier.loaded && !_apiEmptyLoadTriggered) {
      _apiEmptyLoadTriggered = true;
      Future<void>(apiNotifier.load);
    }
    final currentApi = _resolveApiConfig(apiConfigs, selected);
    final currentModel = _resolveModel(currentApi, selected);
    // 手机窄屏才需要会话抽屉；宽屏三栏已有左侧会话列表，不重复叠加。
    // v1.2.0 H1：与 HomePage 840dp 宽屏断点保持一致，避免 840-899dp 平板竖屏
    // 同时出现左侧会话列表与聊天页内会话抽屉的双入口。
    final screenSize = MediaQuery.sizeOf(context);
    // 手机横屏（高度 < 500dp）即便宽度 >= 840dp 也不走宽屏双栏，避免压缩聊天高度；
    // 会话列表仍通过抽屉呼出。
    final isShortLandscape = !widget.embedded && screenSize.height < 500;
    final isNarrow = screenSize.width < 840 || isShortLandscape;

    return Scaffold(
      // v1.2.0 M3：显式声明键盘弹起时压缩 body（resize），配合下方 viewPadding 避让逻辑。
      resizeToAvoidBottomInset: true,
      drawer: (!widget.embedded && isNarrow) ? const ChatSessionDrawer() : null,
      drawerEdgeDragWidth: (!widget.embedded && isNarrow) ? 48 : null,
      // P1-A：macOS 桌面端由 DesktopShell 承担标题栏，此处不再渲染 AppBar。
      appBar: widget.embedded
          ? null
          : AppBar(
              centerTitle: false,
              elevation: 0,
              scrolledUnderElevation: 0,
              bottom: const PreferredSize(
                preferredSize: Size.fromHeight(1),
                child: Divider(height: 1),
              ),
              toolbarHeight: isShortLandscape ? 44 : null,
              leading: isNarrow
                  ? Builder(
                      builder: (context) => IconButton(
                        icon: const Icon(Icons.menu),
                        tooltip: '会话列表',
                        onPressed: () => Scaffold.of(context).openDrawer(),
                      ),
                    )
                  : null,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    selected == null
                        ? AppConstants.appName
                        : conversationDisplayTitle(selected.title),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          color: Theme.of(context).appBarTheme.foregroundColor ??
                              Theme.of(context).colorScheme.onPrimary,
                        ),
                  ),
                  InkWell(
                    onTap: _showModelPicker,
                    borderRadius: BorderRadius.circular(4),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            _buildSubtitle(currentApi, currentModel),
                            style: TextStyle(
                              fontSize: 11,
                              color: (Theme.of(context)
                                          .appBarTheme
                                          .foregroundColor ??
                                      Theme.of(context).colorScheme.onPrimary)
                                  .withValues(alpha: 0.85),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.keyboard_arrow_down,
                          size: 14,
                          color: (Theme.of(context)
                                      .appBarTheme
                                      .foregroundColor ??
                                  Theme.of(context).colorScheme.onPrimary)
                              .withValues(alpha: 0.85),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              actions: [
                // R12：跨会话全文搜索入口（窄屏聊天页同样可用）。
                IconButton(
                  icon: const Icon(Icons.search),
                  tooltip: '搜索聊天记录',
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => const GlobalSearchPage()),
                  ),
                ),
                if (selected != null)
                  IconButton(
                    icon: const Icon(Icons.tune),
                    tooltip: '会话参数',
                    onPressed: () => _openConversationParams(selected),
                  ),
                // R11：导出当前会话（Markdown / 纯文本 / PDF）。
                if (selected != null)
                  IconButton(
                    icon: const Icon(Icons.ios_share),
                    tooltip: '导出会话',
                    onPressed: () => _exportConversation(selected),
                  ),
                // v1.2.24：上下文压缩相关操作（手动压缩 / 查看摘要 / 清除摘要）。
                if (selected != null)
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert),
                    tooltip: '更多',
                    onSelected: (value) {
                      switch (value) {
                        case 'compress':
                          _manualCompressContext(selected);
                        case 'view':
                          _showContextSummary(selected);
                        case 'clear':
                          _clearContextSummary(selected);
                      }
                    },
                    itemBuilder: (context) {
                      final hasSummary =
                          (selected.contextSummary ?? '').trim().isNotEmpty;
                      return <PopupMenuEntry<String>>[
                        const PopupMenuItem<String>(
                          value: 'compress',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.compress),
                            title: Text('压缩上下文'),
                          ),
                        ),
                        if (hasSummary)
                          const PopupMenuItem<String>(
                            value: 'view',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.notes),
                              title: Text('查看历史摘要'),
                            ),
                          ),
                        if (hasSummary)
                          const PopupMenuItem<String>(
                            value: 'clear',
                            child: ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: Icon(Icons.restore),
                              title: Text('清除历史摘要'),
                            ),
                          ),
                      ];
                    },
                  ),
                // 宽屏详情面板展开/收起（macOS >= 1000dp，平板 >= 1200dp，默认隐藏）。
                if (MediaQuery.of(context).size.width >=
                    (AppPlatform.isMacOS ? 1000 : 1200))
                  IconButton(
                    icon: Icon(
                      ref.watch(detailPanelVisibleProvider)
                          ? Icons.info
                          : Icons.info_outline,
                    ),
                    tooltip: '详情面板',
                    onPressed: () {
                      final notifier =
                          ref.read(detailPanelVisibleProvider.notifier);
                      notifier.state = !notifier.state;
                    },
                  ),
              ],
            ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // v1.2.24：有历史摘要时展示轻量提示（可点开查看摘要全文）。
          if (selected != null) _buildContextSummaryBanner(context, selected),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                Positioned.fill(
                  child: selected == null
                      ? _buildEmptyState(
                          context,
                          apiConfigs.isNotEmpty || !apiNotifier.loaded,
                        )
                      : _MessageListView(
                          key: _listViewKey,
                          scrollController: _scrollController,
                          nearBottom: _nearBottom,
                          jumpControlsBuilder: (ctx) => _buildJumpControls(ctx),
                          itemBuilder: (context, index) =>
                              _buildMessageItem(context, index),
                        ),
                ),
                if (AppPlatform.isMacOS)
                  ValueListenableBuilder<bool>(
                    valueListenable: MacosDesktopInputService.draggingNotifier,
                    builder: (context, dragging, _) {
                      if (!dragging) return const SizedBox.shrink();
                      final cs = Theme.of(context).colorScheme;
                      return Positioned.fill(
                        child: IgnorePointer(
                          child: Container(
                            margin: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: cs.primaryContainer.withValues(alpha: 0.35),
                              border: Border.all(color: cs.primary, width: 2),
                              borderRadius: BorderRadius.circular(
                                md1Enabled ? Md1Tokens.cornerRadius : 12,
                              ),
                            ),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.file_upload_outlined,
                                      size: 48, color: cs.primary),
                                  const SizedBox(height: 8),
                                  Text(
                                    '松开以添加图片或文件附件',
                                    style: TextStyle(
                                      fontSize: 15,
                                      fontWeight: FontWeight.w600,
                                      color: cs.primary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
          ),
          _buildInputBar(context),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, bool hasApi) {
    // MD1（桌面嵌入形态）：居中空态范式，主操作交给右下角 FAB，
    // 此处只保留「图标 + 一级文本 + 二级说明」三级信息。
    if (md1Enabled && widget.embedded) {
      return _buildMd1EmptyState(context, hasApi);
    }
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasApi ? Icons.forum_outlined : Icons.dns_outlined,
              size: 48,
              color: theme.colorScheme.outline,
            ),
            const SizedBox(height: 12),
            Text(
              hasApi ? '选择会话开始聊天\n也可以直接输入消息，将自动新建会话' : '尚未添加 API 配置',
              textAlign: TextAlign.center,
            ),
            if (!hasApi) ...[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _goAddApi,
                icon: const Icon(Icons.add),
                label: const Text('去添加 API'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// MD1 桌面空态：72dp 26% 灰化图标 + 一级文本 + 二级说明，水平内边距 32。
  ///
  /// 文案收敛为「一句标题 + 一句引导」，不再重复侧栏「还没有会话」的提示。
  Widget _buildMd1EmptyState(BuildContext context, bool hasApi) {
    final brightness = Theme.of(context).brightness;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Md1Tokens.emptyHorizontalPadding,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              hasApi ? Icons.forum_outlined : Icons.dns_outlined,
              size: Md1Tokens.emptyIconSize,
              color: Md1Tokens.emptyIconColor(brightness),
            ),
            const SizedBox(height: Md1Tokens.emptyIconTextGap),
            Text(
              hasApi ? '开始一段新对话' : '尚未添加 API 配置',
              textAlign: TextAlign.center,
              style: Md1Tokens.primaryTextStyle(brightness),
            ),
            const SizedBox(height: Md1Tokens.emptyTextGap),
            Text(
              hasApi ? '从左侧选择会话，或点击右下角按钮新建' : '先在设置中添加服务商，之后即可开始对话',
              textAlign: TextAlign.center,
              style: Md1Tokens.secondaryTextStyle(brightness),
            ),
            if (!hasApi) ...[
              const SizedBox(height: Md1Tokens.emptyIconTextGap),
              FilledButton.icon(
                onPressed: _goAddApi,
                icon: const Icon(Icons.add, size: 18),
                label: const Text('去添加 API'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 无 API 引导：窄屏切到设置 Tab，宽屏直接打开添加 API 页面。
  void _goAddApi() {
    final width = MediaQuery.of(context).size.width;
    if (width < 900) {
      ref.read(mobileTabProvider.notifier).state = 1;
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const ApiConfigListPage()),
      );
    }
  }

  // ---------------- v1.2.24 上下文压缩（分层 + 摘要合并） ----------------

  /// 有历史摘要或正在压缩时展示的轻量提示条（点击可查看摘要全文）。
  ///
  /// v1.2.25：条件从「摘要非空」改为「摘要非空 || 压缩中」，
  /// 解决首次手动压缩（摘要尚为空）期间完全无进度反馈的问题。
  Widget _buildContextSummaryBanner(BuildContext context, Conversation conv) {
    final summary = (conv.contextSummary ?? '').trim();
    if (summary.isEmpty && !_isCompressing) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final fg = theme.colorScheme.onSecondaryContainer;
    return Material(
      color: theme.colorScheme.secondaryContainer,
      child: InkWell(
        onTap: summary.isEmpty ? null : () => _showContextSummary(conv),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                children: [
                  Icon(Icons.compress, size: 14, color: fg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _isCompressing ? '正在压缩历史上下文…' : '历史已压缩为摘要，点击查看',
                      style: theme.textTheme.bodySmall?.copyWith(color: fg),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (_isCompressing)
                    SizedBox(
                      width: 12,
                      height: 12,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: fg,
                      ),
                    )
                  else
                    Text('查看',
                        style: theme.textTheme.labelSmall?.copyWith(color: fg)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 桌面端动作入口（macOS 窗口标题栏工具栏 / 菜单栏 → 本页实现）。
  ///
  /// P3：桌面端不再由聊天页自带 AppBar 承载这四个动作，改由外壳触发；
  /// 未选中会话时给出中文提示，不抛异常。
  void _handleDesktopAction(DesktopChatAction action) {
    if (!mounted) return;
    if (action == DesktopChatAction.focusInput) {
      _inputFocusNode.requestFocus();
      return;
    }
    final selected = ref.read(selectedConversationProvider);
    if (selected == null) {
      _showSnack('请先在左侧选择一个会话');
      return;
    }
    switch (action) {
      case DesktopChatAction.conversationParams:
        _openConversationParams(selected);
      case DesktopChatAction.exportConversation:
        _exportConversation(selected);
      case DesktopChatAction.compressContext:
        _manualCompressContext(selected);
      case DesktopChatAction.viewContextSummary:
        _showContextSummary(selected);
      case DesktopChatAction.clearContextSummary:
        _clearContextSummary(selected);
      case DesktopChatAction.focusInput:
        _inputFocusNode.requestFocus();
    }
  }

  /// 打开会话参数页并在返回后刷新选中会话（移动端 AppBar 与桌面工具栏共用）。
  Future<void> _openConversationParams(Conversation conversation) async {
    final changed = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ConversationParamPage(conversation: conversation),
      ),
    );
    if (changed != true || !mounted) return;
    final id = conversation.id;
    if (id == null) return;
    final updated =
        await ref.read(appDatabaseProvider).conversationRepository.getById(id);
    if (updated == null || !mounted) return;
    ref.read(selectedConversationProvider.notifier).state = updated;
    await ref.read(conversationsProvider.notifier).load();
  }

  /// 导出当前会话（移动端 AppBar 与桌面工具栏共用）。
  void _exportConversation(Conversation conversation) {
    final exportMessages = ref.read(messagesProvider).where((m) {
      return m.role == 'user' || m.role == 'assistant';
    }).toList();
    if (exportMessages.isEmpty) {
      _showSnack('当前会话暂无消息可导出');
      return;
    }
    ConversationExporter.exportConversation(
      context,
      conversation,
      exportMessages,
    );
  }

  /// 查看历史摘要全文。
  void _showContextSummary(Conversation conversation) {
    final summary = (conversation.contextSummary ?? '').trim();
    if (summary.isEmpty) {
      _showSnack('当前会话暂无历史摘要');
      return;
    }
    final updatedAt = conversation.contextSummaryUpdatedAt;
    final updatedText =
        updatedAt == null ? '' : '更新于 ${_formatTimestamp(updatedAt)}';
    showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: const Text('历史对话摘要'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableText(summary),
                  if (updatedText.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      updatedText,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Text(
                    '摘要仅用于请求上下文，原始消息仍完整保留在聊天记录中。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    );
  }

  /// 清除历史摘要（仅清空压缩状态，不触碰任何原始消息）。
  Future<void> _clearContextSummary(Conversation conversation) async {
    // v1.2.25（P2-06）：压缩进行中禁止清除 —— 否则压缩完成时会把摘要写回，
    // 用户看到「已清除」但摘要仍在（摘要复生）。
    if (_isCompressing) {
      _showSnack('正在压缩历史上下文，请等待完成后再清除摘要');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清除历史摘要'),
        content: const Text('清除后，本会话的较早历史将重新完整参与请求，上下文用量会上升。'
            '原始消息不受影响，仍可在聊天记录中查看。是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('清除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    // 乐观锁：递增版本号，使任何「清除前已在途」的压缩写回失效。
    _compressionGate.invalidate();
    await ref
        .read(conversationsProvider.notifier)
        .updateContextSummary(conversation.id!, null, null, null);
    if (!mounted) return;
    final latest = ref.read(conversationsProvider).firstWhere(
        (c) => c.id == conversation.id,
        orElse: () => conversation.copyWith(clearContextSummary: true));
    _syncCompressedConversation(latest);
    _showSnack('已清除历史摘要');
  }

  /// 手动压缩上下文（会话更多菜单入口）：确认 → 调用 LLM → 提示节省量。
  Future<void> _manualCompressContext(Conversation conversation) async {
    if (_isCompressing) {
      _showSnack('正在压缩中，请稍候');
      return;
    }
    if (conversation.id == null) return;
    final settings = ref.read(settingsProvider);
    final config = ContextCompressionConfig.fromSettings(settings);
    // v1.2.25（P3-07）：尾部保留预算 ≥ 触发阈值时，压缩永远切不出「更早消息」，
    // 只能空转。此处给出明确可操作提示，而不是笼统的「暂无需压缩」。
    if (config.tailKeepTokens >= config.triggerTokens) {
      _showSnack('尾部保留预算（${config.tailKeepTokens} token）已达到或超过触发阈值'
          '（${config.triggerTokens} token），压缩无法产生待压缩内容。'
          '请到设置页调小「尾部保留 token」，或调大「上下文窗口 / 触发阈值」');
      return;
    }
    final summaryUptoId = conversation.contextSummaryUptoId ?? 0;
    final unsummarized = ref
        .read(messagesProvider)
        .where((m) => m.status == 'done' && (m.id ?? 0) > summaryUptoId)
        .toList();
    if (unsummarized.isEmpty) {
      _showSnack('当前会话暂无可压缩的历史消息');
      return;
    }
    final split =
        ContextCompressor().splitForTail(unsummarized, config.tailKeepTokens);
    if (split.older.isEmpty) {
      _showSnack('历史消息仍在尾部保留预算（约 ${config.tailKeepTokens} token）内，暂无需压缩');
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('压缩上下文'),
        content:
            Text('将把较早的 ${split.older.length} 条消息（约 ${split.olderTokens} token）'
                '压缩成一段摘要，并保留最近 ${split.tail.length} 条消息不压缩。\n\n'
                '压缩不会删除任何原始消息，只在发送给模型时用摘要替代较早历史。\n'
                '若已有摘要，将与新内容合并为新摘要。是否继续？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('开始压缩'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final apiConfig =
        _resolveApiConfig(ref.read(apiConfigsProvider), conversation);
    if (apiConfig == null) {
      _showSnack('尚未配置 API，无法压缩上下文');
      return;
    }
    final apiKey = await ApiKeyStore.read(apiConfig.apiKeyRef);
    if (apiKey == null || apiKey.isEmpty) {
      _showSnack('API Key 缺失，请到设置页重新填写');
      return;
    }
    final model = _resolveModel(apiConfig, conversation);
    if (model.isEmpty) {
      _showSnack('当前 API 配置未填写模型，请到设置页补充');
      return;
    }

    final outcome = await _runCompression(
      conversation: conversation,
      config: config,
      history: unsummarized,
      baseUrl: apiConfig.baseUrl,
      apiKey: apiKey,
      model: model,
      showProgress: true,
    );
    if (!mounted) return;
    if (outcome.failed) {
      // 手动压缩失败不累加熔断计数，仅提示。
      _showSnack('压缩失败，已保留原状，请稍后重试');
      return;
    }
    final result = outcome.result;
    if (result == null) {
      _showSnack('当前会话暂无可压缩的历史消息');
      return;
    }
    // 手动压缩成功即视为恢复：清零自动压缩连续失败计数。
    _compressionBreaker.recordSuccess();
    final saved = result.savedTokens > 0 ? result.savedTokens : 0;
    // v1.2.25（P3-06）：明确标注为「估算」，并显示摘要实际长度，
    // 避免用户误以为是服务端计费节省。
    _showSnack('已压缩 ${result.compressedCount} 条消息，'
        '估算节省 $saved token（摘要 ${result.summary.length} 字，'
        '约 ${result.afterTokens} token；实际计费以服务端为准）');
  }

  /// 发送前自动压缩：估算用量达到「上下文窗口 × 触发阈值」时压缩。
  ///
  /// 返回压缩后的会话（未触发或压缩失败时返回 null，调用方保持原状）。
  /// 压缩失败一律静默降级，不阻塞用户发送，下次发送会再次尝试。
  Future<Conversation?> _maybeAutoCompressContext({
    required Conversation conversation,
    required ContextCompressionConfig config,
    required List<ChatMessage> history,
    required String? systemPrompt,
    required List<String> memoryLines,
    required String pendingText,
    required List<MessageAttachment> pendingAttachments,
    required bool appendCurrentUser,
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    if (!config.enabled || conversation.id == null || _isCompressing) {
      return null;
    }
    // v1.2.25（P3-05）：绑定当前会话，切换会话不再清零失败计数。
    _compressionBreaker.bindConversation(conversation.id);
    if (!_compressionBreaker.allowsAutoCompression) return null;
    final summaryUptoId = conversation.contextSummaryUptoId ?? 0;
    final unsummarized =
        history.where((m) => (m.id ?? 0) > summaryUptoId).toList();
    if (unsummarized.isEmpty) return null;

    // v1.2.25（P2-01 / P2-02 / P2-03 / P2-08）：估算与真实组装共用
    // [ContextAssembler] —— system 段解析结果提前复用、只统计尾部 20 条、
    // 附件解析文本与图片计入、按 token 预算统计，口径与请求完全一致。
    final estimate = ContextAssembler.assemble(
      globalPrompt:
          ref.read(settingsProvider)[AppConstants.settingGlobalPrompt],
      systemPrompt: systemPrompt,
      memoryLines: memoryLines,
      contextSummary: conversation.contextSummary,
      history: history,
      summaryUptoId: summaryUptoId,
      historyLimit: _historyLimit,
      tokenBudget: config.requestTokenBudget,
      currentUserText: pendingText,
      currentAttachments: pendingAttachments,
      appendCurrentUser: appendCurrentUser,
      buildContent: _buildMultimodalContent,
    ).estimateTokens;
    if (!config.shouldCompress(estimate)) return null;

    // v1.2.25（P2-09）：压缩已提前到占位气泡创建之前，此处显式提示进度，
    // 避免最长 90 秒内界面毫无反馈。
    if (mounted) {
      _showSnack('上下文接近上限，正在压缩历史上下文…（最长约 90 秒）');
    }

    final outcome = await _runCompression(
      conversation: conversation,
      config: config,
      history: unsummarized,
      baseUrl: baseUrl,
      apiKey: apiKey,
      model: model,
      showProgress: false,
    );
    if (outcome.failed) {
      // 仅自动压缩失败累加计数；第 3 次失败当次给出中文提示（只提示一次）。
      if (_compressionBreaker.recordFailure() && mounted) {
        _showSnack(_compressionBreaker.pauseHint);
      }
      return null;
    }
    if (outcome.result == null) return null;
    _compressionBreaker.recordSuccess();
    return outcome.conversation;
  }

  /// 执行一次压缩并持久化压缩状态。
  ///
  /// 返回三种状态：成功（[result] 非空）、无需压缩 / 压缩被互斥跳过（skipped）、
  /// 失败（[failed]）。
  ///
  /// v1.2.25 修复：
  /// - P2-05：压缩互斥由 [CompressionGate] 统一持有，自动 / 手动路径共用，
  ///   不再依赖 `showProgress` 才置位，避免两次摘要请求并发。
  /// - P1-02：写回只更新摘要三列（`updateContextSummary`），不再整行覆盖，
  ///   避免把并发修改的标题 / 最后消息 / 温度等字段回退。
  /// - P2-06：写回前用闸门版本号做乐观锁，摘要已被清除则放弃写回。
  /// - P3-03：摘要请求固定低温度，不再沿用会话高温。
  Future<_CompressionOutcome> _runCompression({
    required Conversation conversation,
    required ContextCompressionConfig config,
    required List<ChatMessage> history,
    required String baseUrl,
    required String apiKey,
    required String model,
    required bool showProgress,
  }) async {
    final conversationId = conversation.id;
    if (conversationId == null) return const _CompressionOutcome.skipped();
    // 互斥：已有压缩在途时直接跳过（不重复计费，也不算失败）。
    if (!_compressionGate.tryStart()) {
      return const _CompressionOutcome.skipped();
    }
    final startedEpoch = _compressionGate.epoch;
    if (showProgress && mounted) setState(() {});
    try {
      final result = await ContextCompressor()
          .compress(
            history: history,
            existingSummary: conversation.contextSummary,
            config: config,
            baseUrl: baseUrl,
            apiKey: apiKey,
            model: model,
          )
          .timeout(const Duration(seconds: 90));
      if (result == null) return const _CompressionOutcome.skipped();
      // 乐观锁：压缩期间摘要被清除（版本号变化）→ 丢弃本次结果。
      if (_compressionGate.isStale(startedEpoch)) {
        return const _CompressionOutcome.skipped();
      }
      final updatedAt = DateTime.now().millisecondsSinceEpoch;
      await ref.read(conversationsProvider.notifier).updateContextSummary(
          conversationId, result.summary, result.uptoMessageId, updatedAt);
      if (!mounted) {
        return _CompressionOutcome.success(
            result: result, conversation: conversation);
      }
      final latest = ref.read(conversationsProvider).firstWhere(
            (c) => c.id == conversationId,
            orElse: () => conversation.copyWith(
              contextSummary: result.summary,
              contextSummaryUptoId: result.uptoMessageId,
              contextSummaryUpdatedAt: updatedAt,
            ),
          );
      _syncCompressedConversation(latest);
      return _CompressionOutcome.success(result: result, conversation: latest);
    } catch (_) {
      // 静默失败：不修改任何状态，保留原状等待下次重试。
      return const _CompressionOutcome.failure();
    } finally {
      _compressionGate.finish();
      if (showProgress && mounted) setState(() {});
    }
  }

  /// 把压缩状态同步到会话列表与当前选中会话，返回最新的会话对象。
  Conversation _syncCompressedConversation(Conversation updated) {
    final latest = ref.read(conversationsProvider).firstWhere(
          (c) => c.id == updated.id,
          orElse: () => updated,
        );
    if (ref.read(selectedConversationProvider)?.id == updated.id) {
      ref.read(selectedConversationProvider.notifier).state = latest;
    }
    return latest;
  }

  /// 时间戳格式化（摘要更新时间展示）。
  String _formatTimestamp(int millis) {
    final dt = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} '
        '${two(dt.hour)}:${two(dt.minute)}';
  }

  ReasoningEffortLevel _resolveReasoningEffort(
    Conversation? conv,
    Map<String, String> settings,
  ) {
    if (conv?.id != null) {
      final convVal =
          settings['${AppConstants.settingReasoningEffortConvPrefix}${conv!.id}'];
      if (convVal != null && convVal.isNotEmpty) {
        return ReasoningEffortLevel.fromWire(convVal);
      }
    }
    return ReasoningEffortLevel.fromWire(
      settings[AppConstants.settingReasoningEffort],
    );
  }

  Widget _buildQuickBar(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final selected = ref.watch(selectedConversationProvider);
    final apiConfigs = ref.watch(apiConfigsProvider);
    final settings = ref.watch(settingsProvider);
    if (apiConfigs.isEmpty) return const SizedBox.shrink();
    final api = _resolveApiConfig(apiConfigs, selected);
    final model = _resolveModel(api, selected);
    final modelLabel = model.isNotEmpty
        ? model
        : (api?.name ?? '选择模型');
    final effort = _resolveReasoningEffort(selected, settings);
    final effortActive = effort != ReasoningEffortLevel.auto;

    Widget chip({
      required IconData icon,
      required String label,
      required VoidCallback onTap,
      bool highlighted = false,
    }) {
      final bg = highlighted ? cs.secondaryContainer : cs.surfaceContainerLow;
      final fg = highlighted ? cs.onSecondaryContainer : cs.onSurfaceVariant;
      final border = highlighted
          ? cs.secondary.withValues(alpha: 0.5)
          : cs.outlineVariant.withValues(alpha: 0.65);
      return Material(
        color: bg,
        shape: StadiumBorder(side: BorderSide(color: border)),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 13.5, color: fg),
                const SizedBox(width: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 168),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight:
                          highlighted ? FontWeight.w600 : FontWeight.normal,
                      color: fg,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SizedBox(
        height: 28,
        child: ListView(
          scrollDirection: Axis.horizontal,
          children: [
            // 模型全名切换 chip + 思考强度选择 chip（与顶栏零重复）
            chip(
              icon: Icons.auto_awesome_outlined,
              label: modelLabel,
              onTap: _showModelPicker,
            ),
            const SizedBox(width: 6),
            chip(
              icon: Icons.psychology_outlined,
              label: '思考：${effort.label}',
              highlighted: effortActive,
              onTap: () => _showReasoningEffortPicker(selected, model),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInputBar(BuildContext context) {
    final theme = Theme.of(context);
    final quote = _quoteContent;
    // Android 15+ edge-to-edge 下 MediaQuery.padding 为 0，SafeArea 失效；
    // 改用 viewPadding 手动避让平板底部系统导航栏，键盘弹起时不受影响。
    // v1.2.0 M3：Scaffold 已 resize 压缩 body，键盘弹起时不再叠加导航栏避让
    // （导航栏此时已被键盘覆盖），避免输入栏与键盘之间出现多余空隙。
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final isShortLandscape =
        !widget.embedded && MediaQuery.sizeOf(context).height < 500;
    final bottomInset = (viewInsetsBottom > 0 || widget.bottomNavPresent)
        ? 0.0
        : MediaQuery.viewPaddingOf(context).bottom;
    // v1.2.0 H2：输入栏与消息列表同样限宽 760dp 居中，大屏不贴边拉伸。
    // 横屏补齐左右安全区避让挖孔屏摄像头/系统手势区。
    return SafeArea(
      top: false,
      bottom: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 860),
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              isShortLandscape ? 2 : 4,
              12,
              (isShortLandscape ? 4.0 : 8.0) + bottomInset,
            ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 快捷控制条（Quick Bar）：一键切模型、调参数、压缩上下文
              if (!isShortLandscape) _buildQuickBar(context),
              // R9：待发送附件预览条（缩略图/文件卡片，可删除）。
              if (_pendingAttachments.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  padding: const EdgeInsets.all(4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SizedBox(
                    height: 56,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: _pendingAttachments.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 6),
                      itemBuilder: (context, index) {
                        final att = _pendingAttachments[index];
                        return Stack(
                          children: [
                            if (att.isImage && att.dataBase64 != null)
                              ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.memory(
                                  base64Decode(att.dataBase64!),
                                  width: 48,
                                  height: 48,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) =>
                                      const Icon(Icons.image_outlined),
                                ),
                              )
                            else
                              Container(
                                width: 48,
                                height: 48,
                                decoration: BoxDecoration(
                                  color: theme.colorScheme.surface,
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(
                                      color: theme.colorScheme.outlineVariant),
                                ),
                                // v1.2.1：文件卡显示解析状态。
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      Icons.insert_drive_file_outlined,
                                      size: 22,
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                    if (att.parseStatus != 'none')
                                      Text(
                                        att.parseStatusLabel,
                                        style: TextStyle(
                                          fontSize: 9,
                                          height: 1.2,
                                          color: att.parseStatus == 'failed'
                                              ? theme.colorScheme.error
                                              : theme
                                                  .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            Positioned(
                              top: -6,
                              right: -6,
                              child: InkWell(
                                onTap: () => setState(
                                    () => _pendingAttachments.removeAt(index)),
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(Icons.close,
                                      size: 12,
                                      // L2：颜色收敛到主题 onPrimary，移除硬编码白。
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onPrimary),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              // 引用预览条（R3）：引用内容带入输入框时展示，可一键取消。
              if (quote != null && quote.trim().isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(bottom: 4),
                  padding: const EdgeInsets.fromLTRB(10, 4, 4, 4),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.format_quote,
                        size: 16,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          _quotePreview(quote),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 16),
                        tooltip: '取消引用',
                        color: theme.colorScheme.onSurfaceVariant,
                        onPressed: () => setState(() => _quoteContent = null),
                      ),
                    ],
                  ),
                ),
              // 一体式 M3 圆角输入容器：与上方快捷条和悬浮按钮视觉统一
              Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
                  ),
                ),
                padding: const EdgeInsets.fromLTRB(4, 3, 6, 3),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // R9：附件入口（相册图片 / 文件选择器）。
                    IconButton(
                      onPressed: _showAttachmentMenu,
                      icon: const Icon(Icons.add_circle_outline, size: 22),
                      tooltip: '添加图片或文件',
                      visualDensity: VisualDensity.compact,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    Expanded(
                      child: TextField(
                        controller: _inputController,
                        focusNode: _inputFocusNode,
                        // R6 多行输入：自动增高，最大约 6 行（手机横屏收敛为 2 行，保护消息区）。
                        minLines: 1,
                        maxLines: isShortLandscape ? 2 : 6,
                        textInputAction: TextInputAction.newline,
                        onSubmitted: (_) {
                          if (!_isSending) _send();
                        },
                        decoration: InputDecoration(
                          hintText: AppPlatform.isMacOS
                              ? (ref.watch(settingsProvider)[AppConstants
                                          .settingDesktopSendShortcut] ==
                                      AppConstants.desktopSendByCmdEnter
                                  ? '输入消息…（⌘Enter 发送）'
                                  : '输入消息…（Enter 发送，⇧Enter 换行）')
                              : '输入消息…',
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          filled: false,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    // R8：语音输入按钮。设备/权限不可用时隐藏，不崩溃。
                    if (_speechAvailable)
                      IconButton(
                        onPressed:
                            _isListening ? _stopListening : _startListening,
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          _isListening ? Icons.graphic_eq : Icons.mic_none,
                          size: 21,
                          color: _isListening
                              ? theme.colorScheme.error
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                        tooltip: _isListening ? '结束语音输入' : '语音输入',
                      ),
                    const SizedBox(width: 2),
                    // R7 停止生成：生成过程中发送按钮变为「停止」按钮，可中断 SSE。
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: IconButton.filled(
                          padding: EdgeInsets.zero,
                          onPressed: _isSending ? _stop : _send,
                          icon: Icon(
                            _isSending ? Icons.stop : Icons.arrow_upward,
                            size: 20,
                          ),
                          tooltip: _isSending ? '停止生成' : '发送',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }

  /// macOS 桌面端输入框键盘快捷键处理（Enter / ⇧Enter / ⌘Enter）。
  ///
  /// 严格保护输入法候选词组合态（composing）：拼音/日文候选上屏期间的回车绝不误触发发送。
  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (!AppPlatform.isMacOS) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final composing = _inputController.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isEnter =
        key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;

    final kb = HardwareKeyboard.instance;
    final byCmdEnter = ref.read(settingsProvider)[
            AppConstants.settingDesktopSendShortcut] ==
        AppConstants.desktopSendByCmdEnter;

    if (byCmdEnter) {
      if (kb.isMetaPressed && !kb.isShiftPressed && !kb.isAltPressed) {
        if (!_isSending) _send();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    } else {
      // 默认 Enter 发送，⇧Enter / ⌥Enter / ⌃Enter 保留给多行换行。
      if (!kb.isShiftPressed &&
          !kb.isAltPressed &&
          !kb.isControlPressed &&
          !kb.isMetaPressed) {
        if (!_isSending) _send();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
  }

  /// 发送消息：自动建会话 → 用户消息落库 → 流式请求 → 三态落库。
  ///
  /// [userInstruction]：消息变体附加指令（功能一）。以独立 user 消息注入
  /// 请求，不污染落库的用户消息原文（决策 D4：变体指令不落库）。
  /// [keepOriginal]：变体保留模式（决策 D4 修正）——原用户消息与助手回复
  /// 均已存在，跳过重复落库用户消息、不再追加重复 user 段，仅注入指令
  /// 重发，新回复作为新消息追加，不污染原回复。
  Future<void> _send(
      [String? preset,
      String? userInstruction,
      bool keepOriginal = false,
      List<MessageAttachment>? presetAttachments]) async {
    final text = (preset ?? _inputController.text).trim();
    // R9：附件与文本可同时发送；两者皆空才拦截。
    final hasAttachments = _pendingAttachments.isNotEmpty;
    if (text.isEmpty && !hasAttachments || _isSending) return;
    if (preset == null) _inputController.clear();
    // v1.2.1：发送前等待仍在解析中的附件（≤3s），超时降级原样发送。
    if (preset == null && hasAttachments) {
      await _waitForPendingParsing();
    }
    // P2-10：重试 / 重新生成等历史重发可携带原用户消息附件（presetAttachments）。
    final attachments = preset == null
        ? List<MessageAttachment>.of(_pendingAttachments)
        : (presetAttachments ?? const <MessageAttachment>[]);
    // v1.1.2：发送前模型多模态预检 —— 命中已知纯文本模型且携带附件时
    // 立即提示，不清空附件、不落库，避免发送后才收到 400 报错。
    if (preset == null && attachments.isNotEmpty) {
      final previewConv = ref.read(selectedConversationProvider);
      final previewConfig =
          _resolveApiConfig(ref.read(apiConfigsProvider), previewConv);
      final previewModel = _resolveModel(previewConfig, previewConv);
      final supportError =
          ChatPage.checkAttachmentModelSupport(previewModel, attachments);
      if (supportError != null) {
        _showSnack(supportError);
        return;
      }
    }
    setState(() {
      _isSending = true;
      if (preset == null) _pendingAttachments.clear();
    });
    _currentAssistantId = null;
    _cancelToken = CancelToken();

    int? conversationId;
    try {
      final now = DateTime.now().millisecondsSinceEpoch;

      // 1) 无选中会话时自动创建会话（PRD 4.3.1 / 任务 4）。
      var conv = ref.read(selectedConversationProvider);
      if (conv == null) {
        final id = await ref.read(conversationsProvider.notifier).create();
        conv = ref.read(conversationsProvider).firstWhere((c) => c.id == id);
        ref.read(selectedConversationProvider.notifier).state = conv;
        await ref.read(messagesProvider.notifier).loadForConversation(id);
      }
      conversationId = conv.id!;

      // 2) 用户消息即时落库并显示。
      //    变体保留模式（keepOriginal）跳过：原用户消息与回复已在列表中，
      //    重复落库会制造冗余用户消息，故仅追加新的助手回复。
      //    v1.2.25（P1-01）：记录本轮 user 消息 id，组装历史时按 id 剔除，
      //    否则 messagesProvider 已含该消息，末尾又追加一次 → user 段重复注入。
      int? userMessageId;
      if (!keepOriginal) {
        userMessageId =
            await ref.read(messagesProvider.notifier).add(ChatMessage(
                  conversationId: conversationId,
                  role: 'user',
                  content: text,
                  status: 'done',
                  createdAt: now,
                  attachments: attachments,
                ));
        await _updateConversationMeta(conversationId, _summarize(text), now);
      }
      _scrollToBottom();

      // 3) 助手占位消息延后到上下文压缩之后创建（v1.2.25 / P2-09）：
      //    压缩最长 90 秒，若先建占位气泡会出现长时间空白 streaming 态，
      //    用户误以为卡死。

      // 4) 解析 API 配置与密钥。
      final config = _resolveApiConfig(ref.read(apiConfigsProvider), conv);
      if (config == null) {
        throw const LlmException(LlmErrorType.auth, '尚未配置 API，请先到设置页添加 API 配置');
      }
      final apiKey = await ApiKeyStore.read(config.apiKeyRef);
      if (apiKey == null || apiKey.isEmpty) {
        throw const LlmException(
          LlmErrorType.auth,
          'API Key 缺失或安全存储已失效，请到「设置 → API 服务」重新填写',
        );
      }
      final model = _resolveModel(config, conv);
      if (model.isEmpty) {
        throw const LlmException(LlmErrorType.model, '当前 API 配置未填写模型，请到设置页补充');
      }

      // 5) 参数来源：会话覆盖值优先，否则取 settings 表全局默认（PRD 4.5.1）。
      //    R13：会话设置了默认模板时，模板内容作为 system prompt（优先于全局设置）。
      final settings = ref.read(settingsProvider);
      final temperature = conv.temperature ??
          _doubleSetting(settings, AppConstants.settingTemperature,
              AppConstants.defaultTemperature);
      final maxTokens = conv.maxTokens ??
          _intSetting(settings, AppConstants.settingMaxTokens,
              AppConstants.defaultMaxTokens);
      final topP = conv.topP ??
          _doubleSetting(
              settings, AppConstants.settingTopP, AppConstants.defaultTopP);
      final frequencyPenalty = conv.frequencyPenalty ??
          _doubleSetting(settings, AppConstants.settingFrequencyPenalty,
              AppConstants.defaultFrequencyPenalty);
      final presencePenalty = conv.presencePenalty ??
          _doubleSetting(settings, AppConstants.settingPresencePenalty,
              AppConstants.defaultPresencePenalty);
      var systemPrompt =
          conv.systemPrompt ?? settings[AppConstants.settingSystemPrompt];
      if (conv.promptTemplateId != null) {
        final template = await ref
            .read(appDatabaseProvider)
            .promptTemplateRepository
            .getById(conv.promptTemplateId!);
        if (template != null && template.content.trim().isNotEmpty) {
          systemPrompt = template.content;
        }
      }

      // 5.5) 上下文压缩（v1.2.24 / v1.2.25）：发送前估算本次将发送的上下文
      //      用量，达到「上下文窗口 × 触发阈值」时先把更早的历史压成摘要，
      //      再按「摘要 + 尾部最近消息」组装请求（参考 deepx-code 分层方案）。
      //      压缩失败静默降级（保留原状，不影响本次发送，下次再试）。
      final compressionConfig = ContextCompressionConfig.fromSettings(settings);
      final globalMemoryEnabled =
          settings[AppConstants.settingGlobalMemoryEnabled] == '1';
      final autoMemoryToolEnabled = globalMemoryEnabled &&
          settings[AppConstants.settingAutoMemoryToolEnabled] != '0';
      final chatHistoryToolEnabled =
          settings[AppConstants.settingChatHistoryToolEnabled] == '1';
      // 记忆注入：全局记忆（开关开启时，置顶优先 + 最近，上限 20 条 / 2000 字）
      // + 当前会话记忆（上限 5 条 / 2000 字），自动去重。
      final memoryRepo = ref.read(appDatabaseProvider).memoryRepository;
      final memoryLines = <String>[];
      final seenMemoryTexts = <String>{};
      if (globalMemoryEnabled) {
        final globalMemories = await memoryRepo.listGlobal();
        var globalChars = 0;
        for (final item
            in globalMemories.take(AppConstants.globalMemoryInjectMaxCount)) {
          final line = item.content.trim();
          if (line.isEmpty || !seenMemoryTexts.add(line)) continue;
          if (globalChars + line.length >
              AppConstants.globalMemoryInjectMaxChars) {
            break;
          }
          globalChars += line.length;
          memoryLines.add('- [全局] $line');
        }
      }
      final memories = await memoryRepo.listByConversation(conversationId);
      var memoryChars = 0;
      for (final item in memories.take(AppConstants.memoryInjectMaxCount)) {
        final line = item.content.trim();
        if (line.isEmpty || !seenMemoryTexts.add(line)) continue;
        if (memoryChars + line.length > AppConstants.memoryInjectMaxChars) {
          break;
        }
        memoryChars += line.length;
        memoryLines.add('- $line');
      }
      // 历史候选：全部已完成（done）消息，剔除本轮刚落库的 user 消息（P1-01）。
      final historyMessages = ref
          .read(messagesProvider)
          .where((m) =>
              m.status == 'done' &&
              (userMessageId == null || m.id != userMessageId))
          .toList();
      final compressedConversation = await _maybeAutoCompressContext(
        conversation: conv,
        config: compressionConfig,
        history: historyMessages,
        systemPrompt: systemPrompt,
        memoryLines: memoryLines,
        pendingText: text,
        pendingAttachments: attachments,
        appendCurrentUser: !keepOriginal,
        baseUrl: config.baseUrl,
        apiKey: apiKey,
        model: model,
      );
      if (compressedConversation != null) conv = compressedConversation;

      // 5.6) 助手占位消息（streaming），流式增量更新其内容。
      //      v1.2.25（P2-09）：放在压缩之后创建，避免 90 秒空白 streaming 态。
      final assistantId =
          await ref.read(messagesProvider.notifier).add(ChatMessage(
                conversationId: conversationId,
                role: 'assistant',
                content: '',
                status: 'streaming',
                createdAt: now + 1,
              ));
      _currentAssistantId = assistantId;
      _scrollToBottom();

      // 6) 组装上下文：system prompt + 最近 N 条 done 消息 + 本次（PRD 4.4.1）。
      //    R9：含附件的用户消息按 OpenAI 多模态格式附加（image_url / file_url
      //    文本块），纯文本消息保持 string content 兼容旧模型。
      //    功能二：全局提示词（global_prompt）始终作为 system 第一段注入，
      //    不受会话 / 模板覆盖；功能三：当前会话记忆注入 system 段。
      // v1.2.25（P3-04）：组装统一走 [ContextAssembler]，与主动消息调度器
      // 共用同一实现 —— global 提示词 → system prompt → 记忆 → 摘要 →
      // 尾部历史 → 本轮消息，避免两处手写拼接漂移。
      // v1.2.25（P2-04 / P2-08）：预算按 token 计算，取「上下文窗口 × 90%」，
      // 从最新往回累加，单条超长时跳过而非终止，确保最新对话必达。
      final assembly = ContextAssembler.assemble(
        globalPrompt: settings[AppConstants.settingGlobalPrompt],
        systemPrompt: systemPrompt,
        memoryLines: memoryLines,
        contextSummary: conv.contextSummary,
        history: historyMessages,
        summaryUptoId: conv.contextSummaryUptoId ?? 0,
        historyLimit: _historyLimit,
        tokenBudget: compressionConfig.requestTokenBudget,
        currentUserText: text,
        currentAttachments: attachments,
        appendCurrentUser: !keepOriginal,
        userInstruction: userInstruction,
        buildContent: _buildMultimodalContent,
      );
      final llmMessages = assembly.messages;
      // keepOriginal（变体保留模式）：原用户消息已在 history 中（appendCurrentUser
      // 为 false），仅注入变体指令，新回复作为新消息追加。
      // 功能一：消息变体附加指令由 [ContextAssembler] 作为独立 user 段追加
      //（不落库、不篡改原文，并已计入 token 预算）。

      // 7) SSE 流式请求（支持 Tool Calling / 内置网页抓取 / 内置全局记忆 / HTTP MCP 多轮调用）。
      final mcpClient = McpHttpClient();
      final availableTools = <McpToolDefinition>[];
      final serverById = <String, McpServerConfig>{};
      if (settings[AppConstants.settingWebFetchEnabled] == '1') {
        availableTools.add(McpHttpClient.builtinWebFetchTool);
      }
      if (autoMemoryToolEnabled) {
        availableTools.add(McpHttpClient.builtinSaveMemoryTool);
        availableTools.add(McpHttpClient.builtinDeleteMemoryTool);
      }
      if (chatHistoryToolEnabled) {
        availableTools.add(McpHttpClient.builtinSearchChatHistoryTool);
      }
      final mcpServers = McpServerConfig.decodeList(
        settings[AppConstants.settingMcpServers],
      ).where((s) => s.enabled);
      for (final srv in mcpServers) {
        serverById[srv.id] = srv;
        try {
          availableTools.addAll(await mcpClient.listTools(srv));
        } catch (_) {
          // 单个 MCP 服务不可达时不阻断正常对话
        }
      }
      final toolSchemas = availableTools.isEmpty
          ? null
          : availableTools.map((t) => t.toOpenAiToolJson()).toList();
      final toolByName = {for (final t in availableTools) t.name: t};

      final loopMessages = List<Map<String, dynamic>>.from(llmMessages);
      final client = LlmClient();
      LlmStreamResult result = const LlmStreamResult(content: '');
      final combinedContent = StringBuffer();
      final extraReasoning = StringBuffer();
      const maxToolRounds = 4;

      final reasoningEffort = _resolveReasoningEffort(conv, settings);
      for (var round = 0; round <= maxToolRounds; round++) {
        final allowTools = toolSchemas != null && round < maxToolRounds;
        result = await client.chatStream(
          baseUrl: config.baseUrl,
          apiKey: apiKey,
          model: model,
          messages: loopMessages,
          reasoningEffort: reasoningEffort,
          tools: allowTools ? toolSchemas : null,
          onDelta: (delta) {
            // H1：使用 initState 缓存的 Notifier，dispose 后不依赖 ref。
            _messagesNotifier?.appendStreamingFragment(assistantId, delta);
            _scrollToBottomThrottled();
          },
          onReasoningDelta: (delta) {
            _messagesNotifier?.appendReasoningFragment(assistantId, delta);
            _scrollToBottomThrottled();
          },
          cancelToken: _cancelToken,
          temperature: temperature,
          maxTokens: maxTokens,
          topP: topP,
          frequencyPenalty: frequencyPenalty,
          presencePenalty: presencePenalty,
        );

        combinedContent.write(result.content);
        if (result.toolCalls.isEmpty || !allowTools) {
          break;
        }

        // 记录助手 tool_calls 消息并依次执行工具
        loopMessages.add({
          'role': 'assistant',
          'content': result.content.isEmpty ? null : result.content,
          'tool_calls': result.toolCalls.map((c) => c.toOpenAiJson()).toList(),
        });

        for (final call in result.toolCalls) {
          final trace = '\n[工具调用] ${call.name}\n';
          extraReasoning.write(trace);
          _messagesNotifier?.appendReasoningFragment(assistantId, trace);
          _scrollToBottomThrottled();

          String toolOutput;
          try {
            Map<String, dynamic> args = {};
            try {
              final decoded = jsonDecode(call.arguments);
              if (decoded is Map) args = decoded.cast<String, dynamic>();
            } catch (_) {}

            final def = toolByName[call.name];
            if (def == null) {
              toolOutput = '错误：未找到工具 ${call.name}';
            } else if (def.serverId == '_builtin' &&
                def.name == 'fetch_webpage') {
              toolOutput =
                  await mcpClient.fetchWebpage(args['url'] as String? ?? '');
            } else if (def.serverId == '_builtin' &&
                def.name == 'save_memory') {
              final memContent =
                  (args['content'] as String? ?? '').trim();
              if (memContent.isEmpty) {
                toolOutput = '已忽略：记忆内容为空';
              } else {
                final existingGlobal = await memoryRepo.listGlobal();
                final dup = existingGlobal
                    .any((m) => m.content.trim() == memContent);
                if (dup) {
                  toolOutput = '记忆已存在，无需重复保存';
                } else {
                  final ts = DateTime.now().millisecondsSinceEpoch;
                  final insertedId = await memoryRepo.insert(MemoryItem(
                    conversationId: null,
                    content: memContent,
                    kind: 'auto',
                    createdAt: ts,
                    updatedAt: ts,
                  ));
                  ref.invalidate(allMemoriesProvider);
                  ref.invalidate(globalMemoriesProvider);
                  toolOutput = '已保存全局记忆（id=$insertedId）：$memContent';
                  if (mounted) {
                    final preview = memContent.length > 36
                        ? '${memContent.substring(0, 36)}…'
                        : memContent;
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(
                        SnackBar(
                          content: Text('✨ 已更新记忆：$preview'),
                          duration: const Duration(seconds: 5),
                          action: SnackBarAction(
                            label: '撤销',
                            onPressed: () async {
                              await memoryRepo.delete(insertedId);
                              ref.invalidate(allMemoriesProvider);
                              ref.invalidate(globalMemoriesProvider);
                            },
                          ),
                        ),
                      );
                  }
                }
              }
            } else if (def.serverId == '_builtin' &&
                def.name == 'delete_memory') {
              final kw = (args['keyword'] as String? ?? '').trim();
              if (kw.isEmpty) {
                toolOutput = '错误：缺少 keyword 参数';
              } else {
                final deleted = await memoryRepo.deleteGlobalByKeyword(kw);
                if (deleted > 0) {
                  ref.invalidate(allMemoriesProvider);
                  ref.invalidate(globalMemoriesProvider);
                  if (mounted) {
                    _showSnack('已按要求遗忘 $deleted 条全局记忆');
                  }
                }
                toolOutput = deleted > 0
                    ? '已删除 $deleted 条包含「$kw」的全局记忆'
                    : '未找到包含「$kw」的全局记忆';
              }
            } else if (def.serverId == '_builtin' &&
                def.name == 'search_chat_history') {
              final q = (args['query'] as String? ?? '').trim();
              if (q.isEmpty) {
                toolOutput = '错误：缺少 query 参数';
              } else {
                final hits = await ref
                    .read(appDatabaseProvider)
                    .messageRepository
                    .searchMessages(q, limit: 6);
                if (hits.isEmpty) {
                  toolOutput = '未在历史聊天中找到与「$q」相关的记录';
                } else {
                  final lines = <String>[];
                  for (final h in hits) {
                    final snippet = h.message.content.trim();
                    final clipped = snippet.length > 260
                        ? '${snippet.substring(0, 260)}…'
                        : snippet;
                    lines.add(
                        '- [会话「${h.conversationTitle}」/${h.message.role}] $clipped');
                  }
                  toolOutput = '找到 ${hits.length} 条相关历史记录：\n${lines.join('\n')}';
                }
              }
            } else {
              final srv = serverById[def.serverId];
              toolOutput = srv == null
                  ? '错误：未找到对应 MCP 服务'
                  : await mcpClient.callTool(
                      srv,
                      name: call.name,
                      arguments: args,
                    );
            }
          } catch (e) {
            toolOutput = '工具执行失败：$e';
          }

          loopMessages.add({
            'role': 'tool',
            'tool_call_id': call.id,
            'name': call.name,
            'content': toolOutput,
          });
        }
      }
      final combinedReasoning = [
        if (extraReasoning.isNotEmpty) extraReasoning.toString().trim(),
        if (result.reasoningContent != null &&
            result.reasoningContent!.trim().isNotEmpty)
          result.reasoningContent!.trim(),
      ].join('\n\n');

      // 8) 完成态落库并刷新会话摘要；同时将缓存命中写入独立记录表
      // （设置页「命中缓存」数据源，与聊天历史解耦可单独清空）。
      // H1：统一走缓存 Notifier，dispose 后仍可完成终态落库。
      final messagesNotifier =
          _messagesNotifier ?? ref.read(messagesProvider.notifier);
      // v1.2.20：先把节流中的流式增量同步刷入 state，避免终态 update
      // 之后残余片段再追加到已完成消息上。
      messagesNotifier?.flushStreaming();
      await messagesNotifier!.update(ChatMessage(
        id: assistantId,
        conversationId: conversationId,
        role: 'assistant',
        content: combinedContent.toString(),
        status: 'done',
        modelId: model,
        promptTokens: result.promptTokens,
        completionTokens: result.completionTokens,
        reasoningContent:
            combinedReasoning.isEmpty ? null : combinedReasoning,
        reasoningDurationMs: result.reasoningDurationMs,
        reasoningTokens: result.reasoningTokens,
        cachedTokens: result.cachedTokens,
        durationMs: result.durationMs,
        createdAt: now + 1,
      ));
      if (result.cachedTokens != null || result.promptTokens != null) {
        await ref
            .read(appDatabaseProvider)
            .messageRepository
            .insertCacheHit(CacheHitRecord(
              modelId: model,
              cachedTokens: result.cachedTokens ?? 0,
              promptTokens: result.promptTokens,
              completionTokens: result.completionTokens,
              createdAt: DateTime.now().millisecondsSinceEpoch,
            ));
      }
      await _updateConversationMeta(
        conversationId,
        // P2-05：变体保留模式不覆盖会话标题/摘要（仅刷新 updatedAt），
        // 避免新追加的变体回复改掉原对话标题。
        keepOriginal ? null : _summarize(result.content),
        DateTime.now().millisecondsSinceEpoch,
      );
      if (!keepOriginal &&
          conv.title == AppConstants.defaultConversationTitle &&
          result.content.trim().isNotEmpty) {
        unawaited(_maybeAutoGenerateTitle(
          conversationId: conversationId,
          userText: text,
          assistantReply: result.content,
          baseUrl: config.baseUrl,
          apiKey: apiKey,
          model: model,
        ));
      }
    } on LlmException catch (e) {
      await _finishAssistant(
        status: e.isCancelled ? 'stopped' : 'error',
        errorMessage: e.message,
      );
    } catch (e) {
      await _finishAssistant(status: 'error', errorMessage: '发送失败：$e');
    } finally {
      _cancelToken = null;
      _currentAssistantId = null;
      if (mounted) setState(() => _isSending = false);
    }
  }

  /// 停止生成：取消当前 CancelToken，流式请求抛出 cancelled 后进入停止态。
  void _stop() {
    HapticFeedback.selectionClick();
    _cancelToken?.cancel();
  }

  // ── R8 语音输入 ──────────────────────────────────────────────

  /// 初始化语音识别（R8）：设备不支持或权限被拒时隐藏按钮，不崩溃。
  Future<void> _initSpeech() async {
    if (_speechInitialized) return;
    _speechInitialized = true;
    try {
      final ok = await _speech.initialize(
        onStatus: (status) {
          if (status == 'notListening' && _isListening) {
            if (mounted) setState(() => _isListening = false);
          }
        },
        onError: (error) {
          if (mounted) setState(() => _isListening = false);
        },
      );
      if (!mounted) return;
      setState(() => _speechAvailable = ok);
    } catch (_) {
      if (mounted) setState(() => _speechAvailable = false);
    }
  }

  Future<void> _startListening() async {
    if (_isListening) return;
    try {
      final ok = await _speech.listen(
        onResult: (result) {
          if (!result.finalResult) return;
          final recognized = result.recognizedWords.trim();
          if (recognized.isEmpty) return;
          final current = _inputController.text.trim();
          _inputController.text =
              current.isEmpty ? recognized : '$current $recognized';
          _inputController.selection = TextSelection.collapsed(
            offset: _inputController.text.length,
          );
        },
        listenOptions: SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          localeId: 'zh_CN',
        ),
      );
      if (!mounted) return;
      setState(() => _isListening = ok);
      if (!ok) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('语音输入不可用，请检查麦克风权限')));
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isListening = false);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('语音输入失败，请检查麦克风权限')));
      }
    }
  }

  void _stopListening() {
    _speech.stop();
    if (mounted) setState(() => _isListening = false);
  }

  // ── R9 附件上传 ──────────────────────────────────────────────

  /// 附件入口菜单：从相册选择图片 / 选择文件。
  Future<void> _showAttachmentMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从相册选择图片'),
              onTap: () => Navigator.of(sheetContext).pop('image'),
            ),
            ListTile(
              leading: const Icon(Icons.attach_file),
              title: const Text('选择文件'),
              onTap: () => Navigator.of(sheetContext).pop('file'),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'image') {
      await _pickImageFromGallery();
    } else {
      await _pickFile();
    }
  }

  /// 相册选图：读取原图并压缩为 Base64 图片附件（OpenAI image_url 兼容）。
  ///
  /// 平台化：桌面端无系统相册概念，改用 file_picker 选择本地图片文件，
  /// 并在读盘前先按路径取真实大小做上限预检，避免把超大文件整读进内存；
  /// 移动端保留 ImagePicker 相册（含压缩参数）。
  ///
  /// L5：压缩后仍校验字节上限，超过 20MB 拒绝并提示，防止超大图
  /// 以 Base64 形式膨胀请求体。
  Future<void> _pickImageFromGallery() async {
    try {
      if (AppPlatform.isDesktop) {
        final result = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: false,
        );
        if (result == null || result.files.isEmpty) return;
        final picked = result.files.single;
        final path = picked.path;
        if (path == null) {
          if (mounted) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(const SnackBar(content: Text('选择图片失败：无法读取文件路径')));
          }
          return;
        }
        final file = File(path);
        // 读盘前先按文件大小预检，避免超大文件整读进内存
        final sizeError = ChatPage.checkAttachmentSize(await file.length());
        if (sizeError != null) {
          if (mounted) {
            ScaffoldMessenger.of(context)
              ..hideCurrentSnackBar()
              ..showSnackBar(SnackBar(content: Text(sizeError)));
          }
          return;
        }
        final bytes = await file.readAsBytes();
        if (!mounted) return;
        setState(() {
          _pendingAttachments.add(MessageAttachment(
            type: 'image',
            name: picked.name,
            mimeType: 'image/${_imageExtToMime(picked.name)}',
            sizeBytes: bytes.length,
            dataBase64: base64Encode(bytes),
          ));
        });
        return;
      }
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        maxWidth: 2048,
        maxHeight: 2048,
        imageQuality: 85,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      final sizeError = ChatPage.checkAttachmentSize(bytes.length);
      if (sizeError != null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(sizeError)));
        }
        return;
      }
      if (!mounted) return;
      setState(() {
        _pendingAttachments.add(MessageAttachment(
          type: 'image',
          name: picked.name,
          mimeType: 'image/jpeg',
          sizeBytes: bytes.length,
          dataBase64: base64Encode(bytes),
        ));
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('选择图片失败：$e')));
      }
    }
  }

  /// 由文件名推断图片 MIME 子类型（桌面 file_picker 路径无统一 MIME）。
  String _imageExtToMime(String name) {
    final ext = name.contains('.') ? name.split('.').last.toLowerCase() : '';
    switch (ext) {
      case 'png':
        return 'png';
      case 'gif':
        return 'gif';
      case 'webp':
        return 'webp';
      case 'bmp':
        return 'bmp';
      case 'svg':
        return 'svg+xml';
      default:
        return 'jpeg';
    }
  }

  /// 文件选择器：读取文件为文件附件（附文本预览，便于模型理解）。
  ///
  /// M3：① 不再 `withData: true` 全量读入内存 —— 先按路径取真实大小做
  /// 20MB 预检，超限直接拒绝并提示，避免 FilePicker 大文件 OOM；
  /// ② 通过预检后才按需读取字节并生成 Base64。
  Future<void> _pickFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: false,
        // M3：不在选择阶段全量读内存，交由下方按需读取。
        // Web 无路径可读，必须由选择器携带 bytes（withData: true）。
        withData: kIsWeb,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final path = file.path;

      // M3：附件大小预检（不读入内存）。
      final int size;
      if (path != null) {
        size = await file_io.fileLength(path);
      } else {
        // 无路径平台（web 等）：fallback 到平台元数据，无则拒绝。
        size = file.size > 0 ? file.size : 0;
      }
      final sizeError = ChatPage.checkAttachmentSize(size);
      if (sizeError != null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(sizeError)));
        }
        return;
      }

      Uint8List? data;
      if (path != null) {
        data = await file_io.readFileBytes(path);
      } else {
        data = file.bytes;
      }
      if (data == null) {
        if (mounted) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(const SnackBar(content: Text('读取文件失败，请重试')));
        }
        return;
      }
      final dataBase64 = base64Encode(data);
      // 文本类文件提取前 120 字符预览；其余跳过。
      String? preview;
      final lowerName = file.name.toLowerCase();
      final isTextLike = lowerName.endsWith('.txt') ||
          lowerName.endsWith('.md') ||
          lowerName.endsWith('.json') ||
          lowerName.endsWith('.yaml') ||
          lowerName.endsWith('.yml') ||
          lowerName.endsWith('.csv') ||
          lowerName.endsWith('.log') ||
          lowerName.endsWith('.xml') ||
          lowerName.endsWith('.py') ||
          lowerName.endsWith('.dart') ||
          lowerName.endsWith('.js') ||
          lowerName.endsWith('.ts') ||
          lowerName.endsWith('.java') ||
          lowerName.endsWith('.c') ||
          lowerName.endsWith('.cpp') ||
          lowerName.endsWith('.html') ||
          lowerName.endsWith('.sql');
      if (isTextLike && size < 512 * 1024) {
        try {
          final decoded = utf8.decode(data, allowMalformed: true);
          preview = decoded.trim().replaceAll(RegExp(r'\s+'), ' ');
          if (preview.length > 120) preview = preview.substring(0, 120);
        } catch (_) {
          preview = null;
        }
      }
      if (!mounted) return;
      final attachment = MessageAttachment(
        type: 'file',
        name: file.name,
        mimeType: file.extension?.isNotEmpty == true
            ? 'application/${file.extension}'
            : 'application/octet-stream',
        sizeBytes: size,
        dataBase64: dataBase64,
        textPreview: preview,
        // v1.2.1：可解析类型在 pick 后立即异步解析，其余保持 none。
        parseStatus:
            AttachmentParser.isParsableName(file.name) ? 'parsing' : 'none',
      );
      setState(() {
        _pendingAttachments.add(attachment);
      });
      // 异步解析（compute isolate，防大文件阻塞 UI）。
      if (attachment.parseStatus == 'parsing') {
        if (path != null) {
          _parsePendingAttachment(attachment, path);
        } else {
          // Web：无路径，使用 pick 读入的字节解析。
          _parsePendingAttachmentBytes(attachment, data);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('选择文件失败：$e')));
      }
    }
  }

  /// Android「分享 → Talkroom」接收回调：文本填入输入框，图片/PDF 加入待发送附件。
  void _handleAndroidShare(AndroidSharePayload payload) {
    if (!mounted) return;
    if (payload.kind == 'text' && payload.text != null) {
      final existing = _inputController.text;
      final merged = existing.trim().isEmpty
          ? payload.text!
          : '$existing\n${payload.text!}';
      _inputController
        ..text = merged
        ..selection = TextSelection.collapsed(offset: merged.length);
      _inputFocusNode.requestFocus();
    } else if (payload.kind == 'file' && payload.path != null) {
      _attachFilesFromPaths([payload.path!]);
    }
  }

  /// macOS 桌面端 `⌘V` 粘贴拦截：优先读取剪贴板中的文件或纯截屏位图。
  Future<bool> _handleDesktopPaste() async {
    if (!mounted) return false;
    final paths = await MacosDesktopInputService.readClipboardAttachmentPaths();
    if (paths.isEmpty) return false;
    await _attachFilesFromPaths(paths);
    return true;
  }

  /// 从本地文件路径批量附加图片或文档（供 Finder 拖拽与剪贴板直粘共用）。
  Future<void> _attachFilesFromPaths(List<String> paths) async {
    if (!mounted || paths.isEmpty) return;
    int added = 0;
    for (final path in paths) {
      try {
        final name = path.split(Platform.pathSeparator).last;
        if (name.isEmpty) continue;
        final size = await file_io.fileLength(path);
        final sizeError = ChatPage.checkAttachmentSize(size);
        if (sizeError != null) {
          _showSnack(sizeError);
          continue;
        }
        final data = await file_io.readFileBytes(path);
        if (!mounted) continue;
        final ext =
            name.contains('.') ? name.split('.').last.toLowerCase() : '';
        const imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg'};
        if (imageExts.contains(ext)) {
          setState(() {
            _pendingAttachments.add(MessageAttachment(
              type: 'image',
              name: name,
              mimeType: 'image/${_imageExtToMime(name)}',
              sizeBytes: data.length,
              dataBase64: base64Encode(data),
            ));
          });
          added++;
          continue;
        }
        String? preview;
        const textExts = {
          'txt',
          'md',
          'json',
          'yaml',
          'yml',
          'csv',
          'log',
          'xml',
          'py',
          'dart',
          'js',
          'ts',
          'java',
          'c',
          'cpp',
          'html',
          'sql',
        };
        if (textExts.contains(ext) && size < 512 * 1024) {
          try {
            final decoded = utf8.decode(data, allowMalformed: true);
            preview = decoded.trim().replaceAll(RegExp(r'\s+'), ' ');
            if (preview.length > 120) preview = preview.substring(0, 120);
          } catch (_) {
            preview = null;
          }
        }
        final attachment = MessageAttachment(
          type: 'file',
          name: name,
          mimeType: ext.isNotEmpty
              ? 'application/$ext'
              : 'application/octet-stream',
          sizeBytes: size,
          dataBase64: base64Encode(data),
          textPreview: preview,
          parseStatus: AttachmentParser.isParsableName(name) ? 'parsing' : 'none',
        );
        setState(() {
          _pendingAttachments.add(attachment);
        });
        added++;
        if (attachment.parseStatus == 'parsing') {
          _parsePendingAttachment(attachment, path);
        }
      } catch (e) {
        _showSnack('添加附件失败：$e');
      }
    }
    if (added > 0 && mounted) {
      _inputFocusNode.requestFocus();
    }
  }

  /// v1.2.1：pick 后异步解析附件文本（compute isolate 防卡 UI）。
  Future<void> _parsePendingAttachment(
      MessageAttachment attachment, String path) async {
    try {
      final result =
          await AttachmentParser.parseInBackground(path, attachment.name);
      _updatePendingAttachment(
        attachment,
        parsedText: result.text,
        parsedCharCount: result.charCount,
        parseStatus: result.parseStatus,
      );
    } catch (e) {
      // compute 隔离异常（罕见）：降级为 failed，发送时原样携带文件。
      _updatePendingAttachment(attachment, parseStatus: 'failed');
    }
  }

  /// Web 版：无路径，直接以 pick 读到的字节异步解析附件文本。
  Future<void> _parsePendingAttachmentBytes(
      MessageAttachment attachment, Uint8List bytes) async {
    try {
      final result =
          await AttachmentParser.parseInBackgroundBytes(bytes, attachment.name);
      _updatePendingAttachment(
        attachment,
        parsedText: result.text,
        parsedCharCount: result.charCount,
        parseStatus: result.parseStatus,
      );
    } catch (e) {
      // compute 隔离异常（罕见）：降级为 failed，发送时原样携带文件。
      _updatePendingAttachment(attachment, parseStatus: 'failed');
    }
  }

  /// 更新待发附件列表中的附件字段（引用一致时原地替换触发重建）。
  void _updatePendingAttachment(
    MessageAttachment oldAttachment, {
    String? parsedText,
    int? parsedCharCount,
    String? parseStatus,
  }) {
    if (!mounted) return;
    final index = _pendingAttachments.indexOf(oldAttachment);
    if (index < 0) return; // 已被移除，无需更新
    setState(() {
      _pendingAttachments[index] = oldAttachment.copyWith(
        parsedText: parsedText,
        parsedCharCount: parsedCharCount,
        parseStatus: parseStatus,
      );
    });
  }

  /// v1.2.1：发送前等待仍在解析中的附件，超时（3s）则原样降级发送。
  Future<void> _waitForPendingParsing() async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (DateTime.now().isBefore(deadline)) {
      if (!_pendingAttachments.any((a) => a.parseStatus == 'parsing')) return;
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // 超时：把仍为 parsing 的附件降级为 none（发送时原样携带文件）。
    if (!mounted) return;
    setState(() {
      for (var i = 0; i < _pendingAttachments.length; i++) {
        if (_pendingAttachments[i].parseStatus == 'parsing') {
          _pendingAttachments[i] =
              _pendingAttachments[i].copyWith(parseStatus: 'none');
        }
      }
    });
  }

  /// R9：组装 OpenAI 兼容多模态 content。
  ///
  /// 无附件时返回纯文本字符串（兼容旧模型/旧消息）；有附件时返回
  /// `[{type: text}, {type: image_url}, ...]` 数组。
  dynamic _buildMultimodalContent(
      String text, List<MessageAttachment> attachments) {
    if (attachments.isEmpty) return text;
    final parts = <Map<String, dynamic>>[];
    final trimmed = text.trim();
    if (trimmed.isNotEmpty) {
      parts.add({'type': 'text', 'text': trimmed});
    }
    for (final att in attachments) {
      if (att.isImage) {
        final data = att.dataBase64;
        if (data != null && data.isNotEmpty) {
          parts.add({
            'type': 'image_url',
            'image_url': {
              'url': 'data:${att.mimeType ?? 'image/jpeg'};base64,$data'
            },
          });
        }
      } else {
        // v1.2.1：解析成功的文件改发纯文本块（节省 token），不再携带 file。
        if (att.hasParsedText) {
          final parsed = att.parsedText ?? '';
          final header = '【文件：${att.name} 已解析内容】';
          var body = parsed;
          if (att.parsedCharCount != null &&
              att.parsedCharCount! > parsed.length) {
            body =
                '$body\n[内容过长已截断：共 ${att.parsedCharCount} 字符，仅发送前 $parsed.length 字符]';
          }
          parts.add({'type': 'text', 'text': '$header\n$body'});
          continue;
        }
        // 解析失败/不支持/仍在解析超时：原样携带文件。
        final data = att.dataBase64;
        if (data != null && data.isNotEmpty) {
          // OpenAI 兼容文件引用（部分网关支持 file_url）。
          parts.add({
            'type': 'file',
            'file': {
              'file_name': att.name,
              'file_data':
                  'data:${att.mimeType ?? 'application/octet-stream'};base64,$data',
            },
          });
        }
      }
    }
    return parts;
  }

  /// 失败/停止终态落库（保留已生成内容，错误附带中文提示）。
  ///
  /// H1：不再依赖 mounted —— 用户发送中离开页面时 State 已被 dispose，
  /// 但流式请求已被取消；此时仍需把终态写入数据库，避免消息永远卡在
  /// streaming 僵尸态。UI 提示（SnackBar）仅在 State 存活时展示。
  Future<void> _finishAssistant({
    required String status,
    required String errorMessage,
  }) async {
    final id = _currentAssistantId;
    if (id == null) {
      if (mounted) {
        HapticFeedback.selectionClick();
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(errorMessage)));
      }
      return;
    }
    // H1：读取消息列表时若 State 已 dispose，改用缓存 Notifier 的当前状态兜底。
    List<ChatMessage> messages;
    if (mounted) {
      messages = ref.read(messagesProvider);
    } else {
      messages = _messagesNotifier?.snapshot ?? const [];
    }
    ChatMessage? current;
    for (final m in messages) {
      if (m.id == id) {
        current = m;
        break;
      }
    }
    if (current == null) return;
    // H1：统一用 initState 缓存的 Notifier 落库，不依赖 ref/mounted。
    final notifier = _messagesNotifier ?? ref.read(messagesProvider.notifier);
    // v1.2.20：失败/停止终态前同步刷新节流中的流式增量。
    notifier?.flushStreaming();
    await notifier!
        .update(current.copyWith(status: status, errorMessage: errorMessage));
    if (mounted && status == 'error') HapticFeedback.selectionClick();
    // P2-11：error/stopped 为终态失败，不覆盖会话摘要/标题。
    // 摘要只在成功完成（_send 第 8 步）时刷新。
  }

  /// 重试：删除失败助手消息之前最近的用户消息及其后的全部消息
  /// （含失败回复），再用原内容 + 原附件重发。
  /// P1-01：不再重复落库相同用户消息（先删后发，上下文干净）；
  /// P2-10：重发时携带原用户消息的附件，避免附件丢失。
  Future<void> _retry(ChatMessage failed) async {
    if (_isSending) {
      _showSnack('正在生成回复，请稍候…');
      return;
    }
    final msgs = ref.read(messagesProvider);
    final index = msgs.indexWhere((m) => m.id == failed.id);
    if (index < 0) return;
    for (var i = index - 1; i >= 0; i--) {
      if (msgs[i].role == 'user') {
        final userMessage = msgs[i];
        await ref.read(messagesProvider.notifier).deleteFrom(userMessage.id!);
        await _send(userMessage.content, null, false, userMessage.attachments);
        return;
      }
    }
  }

  /// R3「重新生成」：删除该助手消息及其之后的所有消息，
  /// 并用其之前最近一条用户消息重新发起请求。
  Future<void> _regenerate(ChatMessage assistantMessage) async {
    if (_isSending) {
      _showSnack('正在生成回复，请稍候…');
      return;
    }
    final msgs = ref.read(messagesProvider);
    final index = msgs.indexWhere((m) => m.id == assistantMessage.id);
    if (index < 0) return;
    ChatMessage? userMessage;
    for (var i = index - 1; i >= 0; i--) {
      if (msgs[i].role == 'user') {
        userMessage = msgs[i];
        break;
      }
    }
    if (userMessage == null) return;
    await ref.read(messagesProvider.notifier).deleteFrom(userMessage.id!);
    await _send(userMessage.content);
  }

  /// 功能一：消息变体 —— 变体指令以独立 user 消息注入请求（保留原文
  /// 落库不变，指令不落库，决策 D4）。
  /// 原回复处理（决策 D4 修正）：默认保留原助手回复文本，删除与否交由
  /// 用户选择——「保留原回复重发」不删除原消息，直接在现有上下文上注入
  /// 指令重发，新回复作为新消息追加（不污染原回复）；「删除原回复后重发」
  /// 走现有 deleteFrom（删除原 user 消息及其之后）后再重发。
  Future<void> _sendWithVariant(
      ChatMessage assistantMessage, String instruction) async {
    if (_isSending) {
      _showSnack('正在生成回复，请稍候…');
      return;
    }
    final msgs = ref.read(messagesProvider);
    final index = msgs.indexWhere((m) => m.id == assistantMessage.id);
    if (index < 0) return;
    ChatMessage? userMessage;
    for (var i = index - 1; i >= 0; i--) {
      if (msgs[i].role == 'user') {
        userMessage = msgs[i];
        break;
      }
    }
    if (userMessage == null) return;

    // P2-14：若该助手消息后面还有后续消息，说明它不是对话末尾——
    // 保留模式新回复将基于「当前最新上下文」生成并追加到末尾。
    final isLastMessage = index == msgs.length - 1;

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('变体重发'),
        content: Text(isLastMessage
            ? '如何处理原回复？'
            // P2-14：非末条助手消息的保留模式提示（删除模式同样会删掉
            // 该回复之后的后续消息，统一在此说明）。
            : '该回复之后还有其他消息。\n\n'
                '「保留原回复重发」将基于当前最新上下文生成，新回复追加在对话末尾；\n'
                '「删除原回复及其后所有消息后重发」会先删除本回复及其后的全部消息。\n\n'
                '如何处理原回复？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('keep'),
            child: const Text('保留原回复重发'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('delete'),
            child: const Text('删除原回复及其后所有消息后重发'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    if (action == 'delete') {
      // 删除模式：删除原用户消息及其之后（含原回复），再用原文重发。
      await ref.read(messagesProvider.notifier).deleteFrom(userMessage.id!);
      await _send(userMessage.content, instruction);
    } else {
      // 保留模式：不删除原消息，直接带指令重发，新回复作为新消息追加。
      await _send(userMessage.content, instruction, true);
    }
  }

  /// 功能三：将该消息内容保存为当前会话的记忆条目（kind='manual'）。
  /// 记忆独立于消息：源消息删除后记忆仍保留；不参与同步与备份。
  Future<void> _saveMessageToMemory(ChatMessage message) async {
    final conv = ref.read(selectedConversationProvider);
    final content = message.content.trim();
    if (content.isEmpty) {
      _showSnack('该消息没有可保存的内容');
      return;
    }
    if (conv == null || conv.id == null) {
      _showSnack('请先选择或创建会话');
      return;
    }
    // P2-07：手动保存去重 —— 同一会话下相同源消息或内容完全一致时
    // 跳过并提示，避免记忆库出现重复条目。
    final existing =
        await ref.read(appDatabaseProvider).memoryRepository.listByConversation(
              conv.id!,
            );
    final duplicated = existing.any((e) =>
        (e.sourceMessageId != null && e.sourceMessageId == message.id) ||
        e.content.trim() == content);
    if (duplicated) {
      _showSnack('该消息已保存到记忆库');
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await ref.read(appDatabaseProvider).memoryRepository.insert(MemoryItem(
          conversationId: conv.id!,
          content: content,
          kind: 'manual',
          sourceMessageId: message.id,
          createdAt: now,
          updatedAt: now,
        ));
    // 刷新会话详情面板中的记忆列表。
    ref.read(memoriesProvider.notifier).loadForConversation(conv.id!);
    HapticFeedback.mediumImpact();
    _showSnack('已保存到记忆库');
  }

  /// R3「编辑」（仅用户消息）：弹窗编辑原文，保存后删除该消息及之后
  /// 的所有消息，用新内容重新发送生成新回复。
  Future<void> _editMessage(ChatMessage message) async {
    if (_isSending) {
      _showSnack('正在生成回复，请稍候…');
      return;
    }
    final controller = TextEditingController(text: message.content);
    final newText = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('编辑消息'),
        content: TextField(
          controller: controller,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(
            hintText: '输入修改后的内容',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(controller.text),
            child: const Text('保存并重发'),
          ),
        ],
      ),
    );
    final trimmed = newText?.trim() ?? '';
    if (trimmed.isEmpty) return;
    await ref.read(messagesProvider.notifier).deleteFrom(message.id!);
    await _send(trimmed);
  }

  /// R3「删除」：确认后删除该条消息；若删除的是正在流式生成的
  /// 助手消息，同时中断生成。
  Future<void> _deleteMessage(ChatMessage message) async {
    if (_isSending) {
      _showSnack('正在生成回复，请稍候…');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除消息'),
        content: const Text('确定删除这条消息吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    HapticFeedback.heavyImpact();
    if (message.id != null && message.id == _currentAssistantId) {
      _stop();
    }
    await ref.read(messagesProvider.notifier).remove(message);
  }

  /// R3「引用」：将消息内容以引用块样式带入输入框（可取消）。
  void _quoteMessage(ChatMessage message) {
    setState(() => _quoteContent = message.content);
  }

  /// 引用预览：压缩空白并截断，用于输入框上方预览条。
  String _quotePreview(String content) {
    var plain = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (plain.length > 40) plain = '${plain.substring(0, 40)}…';
    return plain;
  }

  /// 首轮对话完成后后台自动生成简短会话标题（不阻塞主流程）。
  Future<void> _maybeAutoGenerateTitle({
    required int conversationId,
    required String userText,
    required String assistantReply,
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    try {
      final userSnippet = userText.trim();
      final replySnippet = assistantReply.trim();
      final promptUser = userSnippet.length > 300
          ? userSnippet.substring(0, 300)
          : userSnippet;
      final promptReply = replySnippet.length > 300
          ? replySnippet.substring(0, 300)
          : replySnippet;
      final result = await LlmClient().chatStream(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: [
          {
            'role': 'system',
            'content': '请为以下对话生成一个简短精准的中文或英文标题，4到14个字，不要包含引号、书名号或标点，仅输出标题文本。',
          },
          {
            'role': 'user',
            'content': '用户：$promptUser\n助手：$promptReply',
          },
        ],
        onDelta: (_) {},
        temperature: 0.2,
        maxTokens: 32,
      );
      var title = cleanConversationText(result.content)
          .replaceAll(RegExp(r'''^["'《「【\s]+|["'》」】\s。！？,.!?:：]+$'''), '')
          .trim();
      if (title.isEmpty) return;
      if (title.length > 24) title = title.substring(0, 24);
      final convs = _conversationsNotifier?.snapshot ?? const <Conversation>[];
      Conversation? current;
      for (final c in convs) {
        if (c.id == conversationId) {
          current = c;
          break;
        }
      }
      if (current == null ||
          current.title != AppConstants.defaultConversationTitle) {
        return;
      }
      final updated = current.copyWith(title: title);
      final convNotifier = _conversationsNotifier ??
          (mounted ? ref.read(conversationsProvider.notifier) : null);
      if (convNotifier == null) return;
      await convNotifier.update(updated);
      if (mounted &&
          ref.read(selectedConversationProvider)?.id == conversationId) {
        ref.read(selectedConversationProvider.notifier).state = updated;
      }
    } catch (_) {
      // 自动命名失败静默忽略，保留原标题
    }
  }

  /// 对话分支：从指定消息（含该消息）起分叉出一个独立新会话。
  Future<void> _forkConversationFrom(ChatMessage target) async {
    final current = ref.read(selectedConversationProvider);
    if (current == null || current.id == null) return;
    final all = ref.read(messagesProvider);
    final idx = all.indexWhere((m) => m.id == target.id);
    if (idx < 0) return;
    final slice = all
        .sublist(0, idx + 1)
        .where((m) => m.status == 'done')
        .toList();
    final now = DateTime.now().millisecondsSinceEpoch;
    final db = ref.read(appDatabaseProvider);
    final baseTitle = conversationDisplayTitle(current.title);
    final forkedTitle =
        baseTitle.endsWith('（分支）') ? baseTitle : '$baseTitle（分支）';
    final newId = await db.conversationRepository.insert(Conversation(
      title: forkedTitle,
      apiConfigId: current.apiConfigId,
      modelId: current.modelId,
      systemPrompt: current.systemPrompt,
      temperature: current.temperature,
      maxTokens: current.maxTokens,
      topP: current.topP,
      frequencyPenalty: current.frequencyPenalty,
      presencePenalty: current.presencePenalty,
      promptTemplateId: current.promptTemplateId,
      lastMessage: slice.isNotEmpty ? _summarize(slice.last.content) : '',
      updatedAt: now,
      createdAt: now,
    ));
    for (var i = 0; i < slice.length; i++) {
      final m = slice[i];
      await db.messageRepository.insert(ChatMessage(
        conversationId: newId,
        role: m.role,
        content: m.content,
        contentType: m.contentType,
        status: 'done',
        modelId: m.modelId,
        attachments: m.attachments,
        reasoningContent: m.reasoningContent,
        reasoningDurationMs: m.reasoningDurationMs,
        reasoningTokens: m.reasoningTokens,
        createdAt: now + i,
      ));
    }
    await ref.read(conversationsProvider.notifier).load();
    final created = await db.conversationRepository.getById(newId);
    if (created != null && mounted) {
      ref.read(selectedConversationProvider.notifier).state = created;
      await ref.read(messagesProvider.notifier).loadForConversation(newId);
      if (mounted) showToast(context, '已从该消息分叉为新会话');
    }
  }

  /// 刷新会话摘要与最后更新时间（会话列表自动联动）。
  ///
  /// H1：使用 initState 缓存的 Notifier（dispose 后 ref 不可用），
  /// 保证发送中离开页面时终态元数据仍能落库。
  /// P2-05：summary 可空 —— 变体保留模式传入 null，仅刷新 updatedAt，
  /// 不覆盖会话标题/摘要。
  Future<void> _updateConversationMeta(
      int convId, String? summary, int now) async {
    Conversation? conv;
    final convs = _conversationsNotifier?.snapshot ?? const <Conversation>[];
    for (final c in convs) {
      if (c.id == convId) {
        conv = c;
        break;
      }
    }
    if (conv == null) return;
    final notifier =
        _conversationsNotifier ?? ref.read(conversationsProvider.notifier);
    if (notifier == null) return;
    // P2-05：summary 为 null 时不改 lastMessage，仅更新时间戳。
    await notifier.update(conv.copyWith(
      lastMessage: summary ?? conv.lastMessage,
      updatedAt: now,
    ));
  }

  /// 当前 API 配置：会话绑定 > 首个启用 > 首个。
  ApiConfig? _resolveApiConfig(List<ApiConfig> configs, Conversation? conv) {
    if (configs.isEmpty) return null;
    if (conv != null && conv.apiConfigId != null) {
      for (final c in configs) {
        if (c.id == conv.apiConfigId) return c;
      }
    }
    for (final c in configs) {
      if (c.enabled) return c;
    }
    return configs.first;
  }

  /// 当前模型：会话绑定 > 配置第一个模型。
  String _resolveModel(ApiConfig? config, Conversation? conv) =>
      resolveModel(config, conv);

  /// 顶栏模型名点击：弹出当前服务商可用模型列表供切换。
  ///
  /// - 未配置 API：提示先添加 API 配置；
  /// - 服务商无模型：提示「请先在服务商配置中添加模型」并提供跳转；
  /// - 有模型：底部弹层选择，切换结果持久化到会话 modelId。
  Future<void> _showModelPicker() async {
    final apiConfigs = ref.read(apiConfigsProvider);
    final conv = ref.read(selectedConversationProvider);
    final api = _resolveApiConfig(apiConfigs, conv);
    if (api == null) {
      _showSnack('尚未配置 API，请先到设置页添加 API 配置');
      return;
    }
    if (api.modelIds.isEmpty) {
      _showNoModelSheet(api.name);
      return;
    }

    final currentModel = _resolveModel(api, conv);
    String searchQuery = '';
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final q = searchQuery.trim().toLowerCase();
          final filtered = q.isEmpty
              ? api.modelIds
              : api.modelIds
                  .where((m) => m.toLowerCase().contains(q))
                  .toList();
          final maxHeight =
              (MediaQuery.sizeOf(sheetContext).height * 0.72).clamp(320.0, 640.0);
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                    child: Text(
                      '更换模型',
                      style: Theme.of(sheetContext)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(
                      '${api.name} · 共 ${api.modelIds.length} 个已添加模型',
                      style: Theme.of(sheetContext).textTheme.bodySmall?.copyWith(
                          color: Theme.of(sheetContext)
                              .colorScheme
                              .onSurfaceVariant),
                    ),
                  ),
                  if (api.modelIds.length > 5)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: TextField(
                        decoration: InputDecoration(
                          prefixIcon: const Icon(Icons.search, size: 18),
                          hintText: '搜索已添加的模型…',
                          isDense: true,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onChanged: (v) => setSheetState(() => searchQuery = v),
                      ),
                    ),
                  Flexible(
                    child: filtered.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(24),
                            child: Center(
                              child: Text(
                                '没有匹配的模型',
                                style: Theme.of(sheetContext)
                                    .textTheme
                                    .bodyMedium
                                    ?.copyWith(
                                      color: Theme.of(sheetContext)
                                          .colorScheme
                                          .onSurfaceVariant,
                                    ),
                              ),
                            ),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final model = filtered[index];
                              final capInfo = ModelCapabilities.resolve(model);
                              final isCurrent = model == currentModel;
                              return ListTile(
                                title: Text(
                                  model,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontWeight: isCurrent
                                        ? FontWeight.w600
                                        : FontWeight.normal,
                                  ),
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: ModelCapabilityBadges(info: capInfo),
                                ),
                                trailing: isCurrent
                                    ? Icon(
                                        Icons.check,
                                        color: Theme.of(sheetContext)
                                            .colorScheme
                                            .primary,
                                      )
                                    : null,
                                onTap: () =>
                                    Navigator.of(sheetContext).pop(model),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    if (picked == null || picked == currentModel) return;
    await _switchModel(picked);
  }

  /// 对话页思考强度选择弹窗：支持会话级覆盖（无会话时设置全局默认），
  /// 对不支持该参数的服务商自动降级重试，不会导致请求报错。
  Future<void> _showReasoningEffortPicker(
    Conversation? conv,
    String currentModel,
  ) async {
    final settings = ref.read(settingsProvider);
    final current = _resolveReasoningEffort(conv, settings);
    final capInfo = currentModel.isEmpty
        ? null
        : ModelCapabilities.resolve(currentModel);
    final supportsEffort = capInfo?.supportsReasoningEffort ?? false;

    final picked = await showModalBottomSheet<ReasoningEffortLevel>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        final cs = theme.colorScheme;
        return SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                  child: Text(
                    '思考强度',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                  child: Text(
                    currentModel.isEmpty
                        ? '调整推理模型的思考深度'
                        : supportsEffort
                            ? '当前模型 $currentModel 支持思考强度调节'
                            : '当前模型 $currentModel 未标记支持思考强度调节（若网关不支持将自动降级）',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: supportsEffort ? cs.primary : cs.onSurfaceVariant,
                    ),
                  ),
                ),
                for (final level in ReasoningEffortLevel.values)
                  ListTile(
                    leading: Icon(
                      switch (level) {
                        ReasoningEffortLevel.auto => Icons.hdr_auto_outlined,
                        ReasoningEffortLevel.off => Icons.flash_on_outlined,
                        ReasoningEffortLevel.low => Icons.speed_outlined,
                        ReasoningEffortLevel.medium => Icons.psychology_outlined,
                        ReasoningEffortLevel.high => Icons.auto_awesome,
                      },
                      color: level == current ? cs.primary : cs.onSurfaceVariant,
                    ),
                    title: Text(
                      level.label,
                      style: TextStyle(
                        fontWeight: level == current
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                    subtitle: Text(
                      level.description,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    trailing: level == current
                        ? Icon(Icons.check, color: cs.primary)
                        : null,
                    onTap: () => Navigator.of(sheetContext).pop(level),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        );
      },
    );

    if (picked == null || picked == current) return;
    final notifier = ref.read(settingsProvider.notifier);
    if (conv?.id != null) {
      await notifier.set(
        '${AppConstants.settingReasoningEffortConvPrefix}${conv!.id}',
        picked.wireValue,
      );
    } else {
      await notifier.set(
        AppConstants.settingReasoningEffort,
        picked.wireValue,
      );
    }
  }

  /// 切换当前会话使用的模型：写回会话 modelId 并持久化。
  Future<void> _switchModel(String model) async {
    final conv = ref.read(selectedConversationProvider);
    if (conv == null) {
      _showSnack('请先发送消息创建会话，再切换模型');
      return;
    }
    final updated = conv.copyWith(modelId: model);
    ref.read(selectedConversationProvider.notifier).state = updated;
    await ref.read(conversationsProvider.notifier).update(updated);
    _showSnack('已切换到模型：$model');
  }

  /// 服务商无模型时的空态提示，并提供「去配置」跳转。
  void _showNoModelSheet(String apiName) {
    final colorScheme = Theme.of(context).colorScheme;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.model_training_outlined,
                  size: 40, color: colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              Text(
                '请先在服务商配置中添加模型',
                style: Theme.of(sheetContext)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              Text(
                '服务商「$apiName」尚未配置可用模型，添加后才能切换。',
                style: Theme.of(sheetContext)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: colorScheme.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).push(
                      MaterialPageRoute(
                          builder: (_) => const ApiConfigListPage()),
                    );
                  },
                  child: const Text('去配置'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSnack(String message) => showToast(context, message);

  String _buildSubtitle(ApiConfig? api, String model) {
    if (api == null) return '未配置 API · 请到设置页添加';
    if (model.isEmpty) return api.name;
    return '${api.name} · $model';
  }

  double _doubleSetting(
      Map<String, String> settings, String key, double fallback) {
    final v = settings[key];
    if (v == null) return fallback;
    return double.tryParse(v) ?? fallback;
  }

  int _intSetting(Map<String, String> settings, String key, int fallback) =>
      intSetting(settings, key, fallback);

  /// 会话列表摘要：去 Markdown 标记后的纯文本，截断 40 字（PRD 4.3.2）。
  String _summarize(String text) => summarize(text);

  /// v1.2.18：滚动位置监听 —— 距底部超过阈值视为「离开最新位置」，
  /// 控制悬浮「回到最新 / 返回上一条」按钮组的显示与隐藏。
  void _onScrollChanged() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    final nearBottom =
        position.maxScrollExtent - position.pixels <= _bottomThreshold;
    if (nearBottom != _nearBottom) {
      setState(() => _nearBottom = nearBottom);
    }
  }

  /// v1.2.18：直接定位到最新消息（无动画，用于进入会话初始定位）。
  void _jumpToLatest() {
    if (!mounted || !_scrollController.hasClients) return;
    _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
  }

  /// 悬浮定位按钮组 —— 紧凑竖排微胶囊靠右悬浮（不遮挡正文），
  /// 上键精准跳转至上一条发出的消息，下键平滑回滚到底部。
  Widget _buildJumpControls(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHigh.withValues(alpha: 0.94),
      elevation: 2,
      shadowColor: cs.shadow.withValues(alpha: 0.25),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildJumpIconButton(
            context,
            icon: Icons.keyboard_arrow_up,
            tooltip: '上一条发出的消息',
            onTap: _goToPreviousMessage,
          ),
          Container(
            width: 22,
            height: 1,
            color: cs.outlineVariant.withValues(alpha: 0.55),
          ),
          _buildJumpIconButton(
            context,
            icon: Icons.keyboard_arrow_down,
            tooltip: '回到最新',
            onTap: () {
              if (!_scrollController.hasClients) return;
              _scrollController.animateTo(
                _scrollController.position.maxScrollExtent,
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildJumpIconButton(
    BuildContext context, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 38,
          height: 36,
          child: Icon(icon, size: 20, color: cs.onSurfaceVariant),
        ),
      ),
    );
  }

  /// 精准跳转到上一条用户发出的消息（role == 'user'）：
  /// - 若目标气泡已挂载，直接按真实屏幕坐标计算精确偏移做单次平滑滚动（无卡顿）；
  /// - 若目标被超长回复隔开尚未挂载，按视口高度逐帧快进直至挂载后再精准对齐顶部，
  ///   彻底消除旧版 `index * 96` 粗算导致跳飞与 `ensureVisible` 动画抖动的问题。
  Future<void> _goToPreviousMessage() async {
    if (_jumpingToPrevious || !_scrollController.hasClients) return;
    final messages = ref.read(messagesProvider);
    if (messages.isEmpty) return;

    final topInfo = _topVisibleMessageInfo(messages);
    if (topInfo == null) return;

    final (topIndex, topDy, viewportTop) = topInfo;
    int targetIndex = -1;
    // 若当前视口顶部正处于一条用户消息的下半段，先对齐到该条用户消息顶部
    if (messages[topIndex].role == 'user' && topDy < viewportTop - 16.0) {
      targetIndex = topIndex;
    } else {
      for (var i = topIndex - 1; i >= 0; i--) {
        if (messages[i].role == 'user') {
          targetIndex = i;
          break;
        }
      }
    }

    if (targetIndex < 0) {
      _showSnack('已是第一条发出的消息');
      return;
    }

    final targetId = messages[targetIndex].id;
    if (targetId == null) return;

    _jumpingToPrevious = true;
    try {
      // 若目标消息位于 60 条分页窗口之外，先展开分页再定位
      final expanded = _listViewKey.currentState
              ?.ensureIndexVisible(targetIndex, messages.length) ??
          false;
      if (expanded) {
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_scrollController.hasClients) return;
      }

      // 情况 A：目标已挂载，直接按真实像素偏移单次平滑对齐
      if (_alignMountedMessage(targetId, animate: true)) {
        return;
      }

      // 情况 B：目标尚未挂载（例如隔着数千像素的长文回复），按视口高度逐帧快进直到挂载
      const maxHops = 16;
      for (var hop = 0; hop < maxHops; hop++) {
        if (!mounted || !_scrollController.hasClients) return;
        final pos = _scrollController.position;
        if (pos.pixels <= 0) break;
        final step = (pos.viewportDimension * 0.92).clamp(240.0, 1200.0);
        final next = (pos.pixels - step).clamp(0.0, pos.maxScrollExtent);
        _scrollController.jumpTo(next);
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || !_scrollController.hasClients) return;
        if (_alignMountedMessage(targetId, animate: false)) {
          return;
        }
      }
    } finally {
      _jumpingToPrevious = false;
    }
  }

  /// 将已挂载的目标消息精准对齐到视口顶部（留 8dp 呼吸间距）。
  /// 返回 true 表示目标已找到并完成定位。
  bool _alignMountedMessage(int messageId, {required bool animate}) {
    if (!_scrollController.hasClients) return false;
    final ctx = _messageKeys[messageId]?.currentContext;
    if (ctx == null) return false;
    final box = ctx.findRenderObject() as RenderBox?;
    final viewportBox = _scrollController.position.context.storageContext
        .findRenderObject() as RenderBox?;
    if (box == null || !box.attached || viewportBox == null) return false;

    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    final boxTop = box.localToGlobal(Offset.zero).dy;
    final pos = _scrollController.position;
    final targetOffset = (pos.pixels + (boxTop - viewportTop) - 8.0)
        .clamp(0.0, pos.maxScrollExtent)
        .toDouble();
    if ((targetOffset - pos.pixels).abs() < 1.0) return true;

    if (animate) {
      _scrollController.animateTo(
        targetOffset,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(targetOffset);
    }
    return true;
  }

  /// 返回当前视口顶部第一条可见消息的 `(index, topDy, viewportTop)`。
  (int, double, double)? _topVisibleMessageInfo(List<ChatMessage> messages) {
    final viewportBox = _scrollController.position.context.storageContext
        .findRenderObject() as RenderBox?;
    if (viewportBox == null) return null;
    final viewportTop = viewportBox.localToGlobal(Offset.zero).dy;
    int? best;
    double bestTop = double.infinity;
    for (var i = 0; i < messages.length; i++) {
      final id = messages[i].id;
      if (id == null) continue;
      final ctx = _messageKeys[id]?.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.attached) continue;
      final top = box.localToGlobal(Offset.zero).dy;
      final bottom = top + box.size.height;
      if (bottom > viewportTop + 1.0 && top < bestTop) {
        bestTop = top;
        best = i;
      }
    }
    if (best == null) return null;
    return (best, bestTop, viewportTop);
  }

  void _scrollToBottom() {
    if (!mounted || !_scrollController.hasClients) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  /// L6：流式高频回调场景的节流版自动滚动 —— 两次滚动间隔不低于
  /// [_autoScrollThrottle]，避免每 token 触发一次 200ms 动画导致卡顿。
  /// v1.2.18：用户离底查看历史时不强制拉回底部（IM 习惯），
  /// 由悬浮「回到最新」按钮主动回滚。
  void _scrollToBottomThrottled() {
    if (!_nearBottom) return;
    final now = DateTime.now();
    if (now.difference(_lastAutoScrollAt) < _autoScrollThrottle) return;
    _lastAutoScrollAt = now;
    _scrollToBottom();
  }

  /// R12：跨会话搜索跳转定位。先按索引估算位置滚动，待目标消息
  /// 构建后再用 GlobalKey 精确定位到可见区域中部。
  void _scrollToMessage(List<ChatMessage> messages, int messageId) {
    final index = messages.indexWhere((m) => m.id == messageId);
    if (index < 0) {
      ref.read(pendingSearchMessageIdProvider.notifier).state = null;
      return;
    }
    if (!_scrollController.hasClients) {
      ref.read(pendingSearchMessageIdProvider.notifier).state = null;
      return;
    }
    final estimated = (index * 96.0)
        .clamp(0.0, _scrollController.position.maxScrollExtent)
        .toDouble();
    _scrollController.jumpTo(estimated);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final key = _messageKeys[messageId];
      final ctx = key?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
          alignment: 0.3,
        );
      }
      ref.read(pendingSearchMessageIdProvider.notifier).state = null;
      _showSnack('已定位到搜索结果');
    });
  }

  /// v1.2.19：单条消息气泡构建 —— 从顶层 build 抽离，供 [_MessageListView]
  /// 复用；外层包 [RepaintBoundary]，列表滚动或父层重建时隔离单条气泡重绘。
  /// v1.2.20：增加 item 构建缓存 —— 消息对象引用未变（identical）时直接
  /// 返回上次构建的 widget，流式增量/滑动期间不再重复构造 MessageBubble 与
  /// Markdown 子树；仅内容/状态真正变化的条目触发重建。
  Widget _buildMessageItem(BuildContext context, int index) {
    final messages = ref.read(messagesProvider);
    final message = messages[index];
    final id = message.id;
    if (id != null) {
      final prev = _messageItemSource[id];
      final cached = _messageItemCache[id];
      if (cached != null && identical(prev, message)) {
        return cached;
      }
      // 列表缩短（删除/切换会话）导致缓存膨胀时惰性清空。
      if (_messageItemCache.length > messages.length + 8) {
        _messageItemCache.clear();
        _messageItemSource.clear();
      }
    }
    final messageKey =
        id == null ? null : _messageKeys.putIfAbsent(id, () => GlobalKey());
    final bubble = MessageBubble(
      isUser: message.role == 'user',
      content: message.content,
      status: message.status,
      errorMessage: message.errorMessage,
      onRetry: message.role == 'assistant' && message.status == 'error'
          ? () => _retry(message)
          : null,
      reasoningContent: message.reasoningContent,
      reasoningDurationMs: message.reasoningDurationMs,
      reasoningTokens: message.reasoningTokens,
      attachments: message.attachments,
      // R3 消息操作菜单回调：
      // 重新生成（仅已完成的助手消息）/ 编辑（仅用户消息）/
      // 删除 / 引用；对应菜单项在回调为 null 时自动隐藏。
      onRegenerate: message.role == 'assistant' && message.status == 'done'
          ? () => _regenerate(message)
          : null,
      // 功能一：消息变体（仅已完成助手消息）；功能三：保存到记忆库（助手消息）。
      onVariantReply: message.role == 'assistant' && message.status == 'done'
          ? (instruction) => _sendWithVariant(message, instruction)
          : null,
      onSaveToMemory: message.role == 'assistant' && message.status == 'done'
          ? () => _saveMessageToMemory(message)
          : null,
      onFork: message.status == 'done'
          ? () => _forkConversationFrom(message)
          : null,
      onEdit: message.role == 'user' ? () => _editMessage(message) : null,
      onDelete: () => _deleteMessage(message),
      onQuote: () => _quoteMessage(message),
    );
    final built = RepaintBoundary(
      child: messageKey == null
          ? bubble
          : KeyedSubtree(key: messageKey, child: bubble),
    );
    if (id != null) {
      _messageItemSource[id] = message;
      _messageItemCache[id] = built;
    }
    return built;
  }
}

/// v1.2.19：消息列表独立 Consumer 子树 —— 仅本子树 watch messagesProvider，
/// 流式输出期间列表区域随每条增量重建，AppBar / 输入栏 / 会话参数按钮等
/// 静态区域不再整页 rebuild，消除流式输出与滑动期间的高频全量重建开销。
/// v1.2.30：超长会话分页窗口渲染（默认展示最近 60 条，顶部一键加载更早消息）。
class _MessageListView extends ConsumerStatefulWidget {
  const _MessageListView({
    super.key,
    required this.scrollController,
    required this.nearBottom,
    required this.jumpControlsBuilder,
    required this.itemBuilder,
  });

  final ScrollController scrollController;
  final bool nearBottom;
  final Widget Function(BuildContext) jumpControlsBuilder;
  final Widget Function(BuildContext, int) itemBuilder;

  @override
  ConsumerState<_MessageListView> createState() => _MessageListViewState();
}

class _MessageListViewState extends ConsumerState<_MessageListView> {
  static const int _pageSize = 60;
  int _visibleLimit = _pageSize;
  int? _lastConvId;

  /// 确保 [realIndex] 处于当前分页窗口内；若触发扩容返回 true。
  bool ensureIndexVisible(int realIndex, int totalLength) {
    final needed = totalLength - realIndex + 5;
    if (needed > _visibleLimit) {
      setState(() => _visibleLimit = needed);
      return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final messages = ref.watch(messagesProvider);
    final pendingTargetId = ref.watch(pendingSearchMessageIdProvider);
    final convId = messages.isNotEmpty ? messages.first.conversationId : null;
    if (convId != _lastConvId) {
      _lastConvId = convId;
      _visibleLimit = _pageSize;
    }
    if (pendingTargetId != null) {
      final targetIdx = messages.indexWhere((m) => m.id == pendingTargetId);
      if (targetIdx >= 0) {
        final needed = messages.length - targetIdx + 5;
        if (needed > _visibleLimit) _visibleLimit = needed;
      }
    }
    final hiddenCount =
        messages.length > _visibleLimit ? messages.length - _visibleLimit : 0;
    final hasMoreHeader = hiddenCount > 0;

    return Stack(
      children: [
        Positioned.fill(
          child: messages.isEmpty
              ? const Center(child: Text('发送第一条消息开始对话'))
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: ListView.builder(
                      controller: widget.scrollController,
                      scrollCacheExtent: const ScrollCacheExtent.pixels(600),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount:
                          (messages.length - hiddenCount) + (hasMoreHeader ? 1 : 0),
                      itemBuilder: (context, viewIndex) {
                        if (hasMoreHeader && viewIndex == 0) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Center(
                              child: OutlinedButton.icon(
                                onPressed: () => setState(
                                    () => _visibleLimit += _pageSize),
                                icon: const Icon(Icons.history, size: 16),
                                label: Text('加载更早消息（还有 $hiddenCount 条）'),
                              ),
                            ),
                          );
                        }
                        final realIndex =
                            hiddenCount + viewIndex - (hasMoreHeader ? 1 : 0);
                        return widget.itemBuilder(context, realIndex);
                      },
                    ),
                  ),
                ),
        ),
        if (!widget.nearBottom && messages.isNotEmpty)
          Positioned(
            right: 12,
            bottom: 12,
            child: widget.jumpControlsBuilder(context),
          ),
      ],
    );
  }
}

/// v1.2.24：一次压缩动作的结果（压缩数据 + 持久化后的会话）。
class _CompressionOutcome {
  const _CompressionOutcome._({
    this.result,
    this.conversation,
    this.failed = false,
  });

  /// 压缩成功（摘要已写入会话）。
  const _CompressionOutcome.success({
    required ContextCompressionResult result,
    required Conversation conversation,
  }) : this._(result: result, conversation: conversation);

  /// 本次无需压缩（无待压缩消息等），不算失败。
  const _CompressionOutcome.skipped() : this._();

  /// 压缩失败（LLM 异常 / 超时 / 空摘要），用于自动压缩熔断计数。
  const _CompressionOutcome.failure() : this._(failed: true);

  final ContextCompressionResult? result;
  final Conversation? conversation;
  final bool failed;
}
