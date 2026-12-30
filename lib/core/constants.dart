/// 全局常量与默认值（对齐 PRD 附录「默认值」）。
abstract final class AppConstants {
  /// 应用名（Talkroom 品牌统一后的显示名）
  static const String appName = 'Talkroom';

  /// 当前应用版本号（与 pubspec.yaml 的 version 保持一致；检查更新时与远端 tag 比对）
  static const String appVersion = '1.2.37';

  /// 未绑定 API 配置时的会话标题
  static const String defaultConversationTitle = '新会话';

  /// 默认端口（PRD 第 7 章：局域网服务器端口 8787）
  static const int defaultServerPort = 8787;

  /// 端口探测最大尝试次数
  static const int maxPortProbeAttempts = 10;

  /// 设置项 key（对应 PRD 6.1 settings 表）
  static const String settingTemperature = 'temperature';
  static const String settingMaxTokens = 'max_tokens';
  static const String settingTopP = 'top_p';
  static const String settingFrequencyPenalty = 'frequency_penalty';
  static const String settingPresencePenalty = 'presence_penalty';
  static const String settingSystemPrompt = 'system_prompt';
  /// 全局提示词（功能二）：始终附加在所有请求的 system 第一段，不受会话/模板覆盖。
  static const String settingGlobalPrompt = 'global_prompt';
  static const String settingQuietStart = 'quiet_start';
  static const String settingQuietEnd = 'quiet_end';

  // ---- 局域网同步（PRD 第 7 章） ----
  /// 本机设备唯一标识（uuid；电脑与手机各自生成）
  static const String settingLocalDeviceId = 'sync_local_device_id';

  /// 本机设备展示名
  static const String settingLocalDeviceName = 'sync_local_device_name';

  /// 服务器端设备唯一标识（服务器在配对时下发给客户端，同时写入自身 settings）
  static const String settingServerDeviceId = 'sync_server_device_id';

  /// 是否启用同步（'1'/'0'）
  static const String settingSyncEnabled = 'sync_enabled';

  /// 服务器地址（客户端连接用）
  static const String settingSyncHost = 'sync_host';

  /// 服务器端口（客户端连接用）
  static const String settingSyncPort = 'sync_port';

  /// 备用服务器地址（如 Tailscale / ZeroTier / 反向代理域名，局域网不可达时自动切换）
  static const String settingSyncAltHost = 'sync_alt_host';

  /// 备用服务器端口（留空时沿用主端口）
  static const String settingSyncAltPort = 'sync_alt_port';

  /// 客户端配对后获得的访问令牌
  static const String settingSyncToken = 'sync_device_token';

  /// 最后成功同步时间（毫秒）
  static const String settingSyncLastSyncAt = 'sync_last_sync_at';

  /// 服务器端配对码（一次性，配对成功后清空）
  static const String settingServerPairCode = 'server_pair_code';

  /// 服务器端配对防猜：连续失败计数
  static const String settingServerPairFailCount = 'server_pair_fail_count';

  /// 服务器端配对防猜：锁定截止时间（毫秒）
  static const String settingServerPairLockUntil = 'server_pair_lock_until';

  /// 应用启动时是否自动拉起本地服务器（'1'/'0'，仅电脑端生效）
  static const String settingServerAutoStart = 'server_auto_start';

  /// 最近一次服务器使用的端口
  static const String settingServerLastPort = 'server_last_port';

  // ---- Cloudflare Worker + D1 自动云同步 ----
  static const String settingCloudSyncEnabled = 'cloud_sync_enabled';
  static const String settingCloudSyncUrl = 'cloud_sync_url';
  static const String settingCloudSyncTokenRef = 'cloud_sync_token';
  static const String settingCloudSyncLastConvAt = 'cloud_sync_last_conv_at';
  static const String settingCloudSyncLastMsgId = 'cloud_sync_last_msg_id';
  static const String settingCloudSyncLastPushAt = 'cloud_sync_last_push_at';
  static const String settingCloudSyncLastAt = 'cloud_sync_last_at';

  // ---- Tool Calling / 内置联网抓取 / MCP 插件 ----
  static const String settingWebFetchEnabled = 'tool_web_fetch_enabled';
  static const String settingMcpServers = 'mcp_servers_json';

  // ---- GPT 风格跨会话全局记忆（默认关闭，按需开启） ----
  /// 是否启用跨会话全局记忆注入（'1'/'0'，默认 '0'）
  static const String settingGlobalMemoryEnabled = 'global_memory_enabled';

  /// 是否允许 AI 在对话中自动调用 save_memory / delete_memory 工具（'1'/'0'，默认 '1'，仅全局记忆开启时生效）
  static const String settingAutoMemoryToolEnabled = 'auto_memory_tool_enabled';

  /// 是否允许 AI 通过 FTS5 检索过往聊天记录（'1'/'0'，默认 '0'）
  static const String settingChatHistoryToolEnabled =
      'chat_history_tool_enabled';

  /// 全局记忆单次注入上限（置顶优先 + 最近）
  static const int globalMemoryInjectMaxCount = 20;
  static const int globalMemoryInjectMaxChars = 2000;

  // ---- 思考强度（Reasoning Effort） ----
  /// 全局默认思考强度（'auto' | 'off' | 'low' | 'medium' | 'high'，默认 'auto'）
  static const String settingReasoningEffort = 'reasoning_effort';

  /// 会话级思考强度覆盖键前缀（`reasoning_effort_conv_<conversationId>`）
  static const String settingReasoningEffortConvPrefix =
      'reasoning_effort_conv_';

  // ---- 外观主题 ----
  /// 主题模式（'system' 跟随系统 / 'light' 浅色 / 'dark' 深色）
  static const String settingThemeMode = 'theme_mode';

  /// 主题取色源（'preset' 默认微信绿 / 'custom' 自定义取色 / 'monet' 莫奈壁纸动态）
  static const String settingThemeSeedMode = 'theme_seed_mode';

  /// 自定义取色 seed（HEX 色值字符串，如 '#FF0000'；仅在 custom 模式生效）
  static const String settingThemeCustomSeed = 'theme_custom_seed';

  // ---- 启动行为 ----
  /// 启动行为（'last' 回到退出时的对话 / 'new' 创建新对话，默认 'new'）
  static const String settingStartupBehavior = 'startup_behavior';

  /// 启动行为：回到退出时的对话
  static const String startupBehaviorLast = 'last';

  /// 启动行为：创建新对话
  static const String startupBehaviorNew = 'new';

  /// 配对码位数
  static const int pairCodeLength = 6;

  /// 配对码连续失败锁定阈值（PRD 7.5：连续错误锁定）
  static const int pairMaxFailures = 5;

  /// 锁定时长（毫秒）：10 分钟
  static const int pairLockDurationMs = 10 * 60 * 1000;

  /// 增量同步单批上限
  static const int syncBatchLimit = 500;

  /// 服务器端同步周期兜底间隔（秒）：电脑端新消息固化 + 广播
  static const int serverFinalizeIntervalSeconds = 30;

  /// 默认参数
  static const double defaultTemperature = 0.7;
  static const int defaultMaxTokens = 2048;
  static const double defaultTopP = 1.0;
  static const double defaultFrequencyPenalty = 0.0;
  static const double defaultPresencePenalty = 0.0;

  // ---- 外置记忆库（功能三 / 功能四） ----

  /// 请求组装时注入当前会话记忆的上限条数（决策 D6：置顶优先 + 最近）。
  static const int memoryInjectMaxCount = 5;
  /// 请求组装时注入记忆的文本总字数上限（决策 D6）。
  static const int memoryInjectMaxChars = 2000;

  /// P2-13：单次请求组装的总长度预算（字符）。
  ///
  /// v1.2.25 起仅保留用于旧配置兼容：请求组装与估算已统一改为 token 口径
  /// （见 [contextRequestBudgetRatio] + `ContextAssembler`），因为「字符」
  /// 与「token 窗口」单位不一致，中文场景下该字符预算形同虚设。
  static const int requestContextMaxChars = 120000;

  /// v1.2.25：请求上下文 token 硬预算占上下文窗口的比例。
  /// 与自动压缩阈值（默认 70%）互补：即使关闭自动压缩或估算偏低，
  /// 组装时也会按「窗口 × 0.9」再兜底裁剪一次。
  static const double contextRequestBudgetRatio = 0.9;

  /// v1.2.25：摘要请求固定温度（不沿用会话采样参数，避免高温导致摘要跑偏）。
  static const double contextSummaryTemperature = 0.2;
  /// 自动整理单轮取消息上限（功能四）。
  static const int memorySummaryMaxMessages = 50;
  /// 自动整理单轮取消息文本总字数上限（功能四）。
  static const int memorySummaryMaxChars = 8000;
  /// 自动整理去重重叠阈值：与已有记忆文本重叠超过该比例则跳过（功能四）。
  static const double memorySummaryOverlapRatio = 0.3;

  // ---- 上下文自动压缩（参考 deepx-code 分层 + 摘要合并方案） ----

  /// 是否启用自动压缩（'1'/'0'，默认开启；仅在显式写入 '0' 时关闭）。
  static const String settingContextCompressionEnabled =
      'context_compression_enabled';
  /// 模型上下文窗口（token）。
  static const String settingContextWindowTokens = 'context_window_tokens';
  /// 自动压缩触发阈值（上下文窗口的百分比，1 ~ 100）。
  static const String settingContextTriggerPercent = 'context_trigger_percent';
  /// 尾部保留的最近消息 token 预算（更早的消息压成摘要）。
  static const String settingContextTailKeepTokens = 'context_tail_keep_tokens';
  /// 摘要最大字数。
  static const String settingContextSummaryMaxChars =
      'context_summary_max_chars';

  /// 默认上下文窗口（token）。
  static const int defaultContextWindowTokens = 64000;
  /// 默认触发阈值（70%）。
  static const int defaultContextTriggerPercent = 70;
  /// 默认尾部保留 token（约 20K）。
  static const int defaultContextTailKeepTokens = 20000;
  /// 默认摘要最大字数。
  static const int defaultContextSummaryMaxChars = 800;
  /// 摘要注入 system 段的标题（请求组装时使用，便于模型区分）。
  static const String contextSummarySectionTitle = '历史对话摘要';

  // ---- macOS 桌面端体验与系统集成设置 ----

  /// 桌面端聊天框发送快捷键模式（'enter' = Enter 发送/⇧Enter 换行；'cmd_enter' = ⌘Enter 发送）。
  static const String settingDesktopSendShortcut = 'desktop_send_shortcut';
  static const String desktopSendByEnter = 'enter';
  static const String desktopSendByCmdEnter = 'cmd_enter';

  /// 是否在 macOS 右上角系统菜单栏显示常驻快捷图标（'1'/'0'，默认 '1' 开启）。
  static const String settingMacosMenuBarIcon = 'macos_menubar_icon';

  /// 是否启用 macOS 全局呼出快捷键 ⌥Space（'1'/'0'，默认 '1' 开启）。
  static const String settingMacosGlobalHotkey = 'macos_global_hotkey';

  /// 关闭主窗口时驻留后台而非退出进程（'1'/'0'，默认 '1' 开启）。
  static const String settingMacosCloseToBackground =
      'macos_close_to_background';
}
