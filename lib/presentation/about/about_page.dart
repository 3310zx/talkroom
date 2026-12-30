import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants.dart';
import '../widgets/macos_page_chrome.dart';

/// R21 关于页：版本号、更新日志、开源信息与 GitHub Releases 跳转。
///
/// 入口：设置页「关于」区段、macOS 菜单「关于 Talkroom」。
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  static const String _repoUrl = 'https://github.com/3310zx/talkroom';

  static const String _releaseUrl = '$_repoUrl/releases/latest';

  /// 内置更新日志（中文）：最新版本在前，历史版本简列。
  static const List<({String version, String notes})> kChangelog = [
    (
      version: 'v1.2.37',
      notes:
          '修复：macOS ad-hoc 签名下 Keychain -34018 权限错误导致服务商「保存」静默失败，'
          '自动降级至应用沙盒私有密钥存储（0600）并为保存异常补充显式中文提示；'
          '适配 SiliconFlow 余额接口官方下线（HTTP 410），改为引导一键打开官方账单控制台；'
          '全局新增 MacosSafeAppBar 避让左上角红绿灯、支持标题栏拖拽与 ⌘← 快捷键返回；'
          '优化：服务商详情、关于、MCP 插件、云同步、全局搜索、会话参数与记忆库等子页面在大屏下居中限宽（720–780dp）。',
    ),
    (
      version: 'v1.2.36',
      notes:
          '新增：服务商「获取」模型改为带关键词搜索、能力快捷筛选与多选勾选弹窗（不再一次性塞入全量模型），'
          '并以小字和图标展示上下文长度、视觉理解、图片/视频生成与思考强度支持情况；'
          '对话界面快捷条新增「思考强度」五档选择器（默认/关闭/低/中/高，不支持网关自动 400 降级重试，兼容 delta.reasoning）；'
          '修复：编辑会话参数误清空 sync_uuid 与历史压缩摘要、参数页返回后列表状态未同步、删除会话残留孤儿记忆，'
          '以及服务商填完密钥后余额卡片仍卡在「未填密钥」的问题。',
    ),
    (
      version: 'v1.2.35',
      notes:
          '修复：Android 安全存储偶发 BadPaddingException / BAD_DECRYPT 解密报错刷屏，'
          '开启 resetOnError 并自动清理失效密文后以中文提示引导重填 API Key，禁用 Android 自动备份避免密钥失配；'
          '重写「上一条发出的消息」定位逻辑，按真实坐标精准对齐上一条用户消息并消除长文会话卡顿；'
          '优化：聊天底部统一为一体式圆角输入容器与右侧竖排紧凑悬浮跳转胶囊，去除快捷条中与顶栏重复的「参数」「压缩上下文」按钮。',
    ),
    (
      version: 'v1.2.34',
      notes:
          '新增：GPT 风格跨会话全局记忆（数据库 v17，默认关闭可在设置中按需开启），'
          '包含「跨会话全局记忆」「允许 AI 自动保存/遗忘记忆」「允许 AI 检索历史聊天记录」三项独立开关，'
          '支持内置 save_memory / delete_memory / search_chat_history 工具、更新记忆后一键撤销提示，'
          '以及记忆库全局/会话分栏管理；'
          '增强：Chatbox v3 备份完整导入 resources/* 实体图片与文本附件、copilots.json（Prompt 模板）、'
          'agent-memories（全局记忆库）与可选 agent-soul（全局提示词）。',
    ),
    (
      version: 'v1.2.33',
      notes:
          '新增：兼容 Chatbox 新版备份格式（formatVersion 3，manifest.json + sessions/*.jsonl），'
          '自动沿活跃主分支还原消息（过滤被重新生成/编辑的旧分支），保留 archived/starred 元数据、'
          '消息级模型名、报错信息与非默认 systemPrompt；'
          '修复：备份导出排除 cloud_sync_* 并剥离 MCP bearer_token 明文密钥，'
          '修复 tool-call 与顶层 content 共存丢正文、克隆同名会话去重误吞、'
          'image 引用漏计与下载弹窗 dispose 未取消任务的问题；'
          '优化：大备份单次解压并放入后台 Isolate 解析。',
    ),
    (
      version: 'v1.2.32',
      notes:
          '优化：平板端默认两栏宽敞布局（详情面板默认隐藏，顶栏「详情面板」按钮按需展开并带关闭按钮），'
          '三栏顶栏统一左对齐扁平风格与 1dp 底部分割线，左侧 NavigationRail 背景自然贯通状态栏，'
          '会话列表「归档」入口避让系统 Taskbar/导航栏；'
          '修复：APK 下载失败时不再暴露原始 Dio 英文堆栈，按 404/403/5xx/超时给出中文提示并提供「前往 Releases」浏览器下载兜底，'
          '下载异常自动清理残留文件并统一落盘文件名 talkroom_vX.Y.Z.apk。',
    ),
    (
      version: 'v1.2.31',
      notes:
          '修复：macOS 空态竖排排版与设计语言统一（回归原生毛玻璃 + M3）、'
          '全局搜索泄漏已删除会话、超长会话搜索跳转失效、Tool Calling 多轮正文丢失、'
          '手机抽屉未过滤归档会话、macOS 顶栏重复按钮及备份导入缺少 sync_uuid。',
    ),
    (
      version: 'v1.2.30',
      notes:
          '新增：Tool Calling 与 HTTP/SSE MCP 插件、内置网页抓取、AI 自动标题、'
          '对话分支（分叉为新会话）、输入框快捷控制条、宽屏自适应排版与代码块换行；'
          '超长会话 60 条分页渲染与 FTS5 全文检索（数据库 v16）。',
    ),
    (
      version: 'v1.2.29',
      notes:
          '新增：电脑与手机互联 v2（sync_uuid、软删除、WS 鉴权心跳、秒级事件推送、'
          'UDP 局域网自动发现与 IP 漂移寻回、一键导入 API 配置）、Cloudflare Worker + D1 自动云同步；'
          'macOS 设置页补齐品牌图标与实时余额；消息气泡三层 RepaintBoundary 优化。',
    ),
    (
      version: 'v1.2.28',
      notes: '新增：Gemini 默认预设、10 家服务商原厂风格矢量图标与实时余额查询。',
    ),
    (
      version: 'v1.2.17',
      notes:
          '修复：暗色模式下提示文字对比度过低不可读；性能图表 no such column: '
          'duration_ms（数据库 v11 迁移）；手机端会话长按编辑菜单与桌面端一致。',
    ),
    (
      version: 'v1.2.16',
      notes:
          '新增：跨会话消息搜索支持标题命中；会话导出 Markdown/PDF（桌面端可选保存目录）；'
          '启动直达新会话；请求耗时与 Token 用量性能图表；关于页；模型服务商收藏置顶。',
    ),
    (
      version: 'v1.2.15',
      notes: '会话列表长按/右键菜单：置顶、重命名、默认模板、归档、删除。',
    ),
    (
      version: 'v1.2.14',
      notes: '局域网双端同步、主动消息、增量备份等基础设施完善。',
    ),
    (
      version: 'v1.2.0',
      notes: '自适应界面：宽屏双栏/三栏布局、移动端底部导航。',
    ),
    (
      version: 'v1.0.0',
      notes: '首个版本：OpenAI 兼容 API 对话、多服务商配置、会话与全文搜索、PDF 导出。',
    ),
  ];

  Future<void> _launch(String url) async {
    final uri = Uri.parse(url);
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // 打不开链接时静默失败，桌面端一般由系统浏览器接管。
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: const MacosSafeAppBar(title: Text('关于')),
      body: ResponsivePageBody(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 40),
          children: [
          // 应用标识
          Center(
            child: Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: const Color(0xFF07C160),
                borderRadius: BorderRadius.circular(18),
              ),
              child: const Icon(Icons.chat_bubble, color: Colors.white, size: 40),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              AppConstants.appName,
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: Text(
              '版本 ${AppConstants.appVersion}',
              style: Theme.of(context)
                  .textTheme
                  .bodyMedium
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 8),
          Center(
            child: Text(
              '跨平台第三方 LLM 对话客户端\nmacOS / Android / Web',
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: colorScheme.onSurfaceVariant),
            ),
          ),
          const SizedBox(height: 24),
          // 版本与更新日志
          _sectionTitle(context, '更新日志'),
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in kChangelog) ...[
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.version,
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            item.notes,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(color: colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                    if (item != kChangelog.last)
                      const Divider(height: 1),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 24),
          // 开源信息
          _sectionTitle(context, '开源信息'),
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.code),
              title: const Text('GitHub 仓库'),
              subtitle: const Text('3310zx/talkroom\n基于 Flutter 开源生态构建，欢迎 Star 与反馈'),
              isThreeLine: true,
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _launch(_repoUrl),
            ),
          ),
          const SizedBox(height: 8),
          Card(
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.update),
              title: const Text('版本发布页'),
              subtitle: const Text('查看 Releases 与安装包（APK / macOS dmg）'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _launch(_releaseUrl),
            ),
          ),
          const SizedBox(height: 24),
          // 跳转按钮
          FilledButton.icon(
            onPressed: () => _launch(_releaseUrl),
            icon: const Icon(Icons.download),
            label: const Text('前往 GitHub Releases 下载'),
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
          ),
        ],
      ),
      ),
    );
  }

  Widget _sectionTitle(BuildContext context, String title) {
    return Text(
      title,
      style: Theme.of(context)
          .textTheme
          .titleMedium
          ?.copyWith(fontWeight: FontWeight.bold),
    );
  }
}
