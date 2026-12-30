import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../application/providers/settings_provider.dart';
import '../../core/constants.dart';
import '../../core/utils.dart';
import '../../services/mcp/mcp_client.dart';
import '../widgets/macos_page_chrome.dart';

/// 工具与 MCP 插件管理页（支持内置网页抓取 + Streamable HTTP/SSE MCP 服务器）。
class McpServersPage extends ConsumerStatefulWidget {
  const McpServersPage({super.key});

  @override
  ConsumerState<McpServersPage> createState() => _McpServersPageState();
}

class _McpServersPageState extends ConsumerState<McpServersPage> {
  final McpHttpClient _client = McpHttpClient();
  final Map<String, int> _toolCounts = {};
  final Set<String> _testingIds = {};

  Future<void> _saveServers(List<McpServerConfig> list) async {
    await ref.read(settingsProvider.notifier).set(
          AppConstants.settingMcpServers,
          McpServerConfig.encodeList(list),
        );
  }

  Future<void> _testServer(McpServerConfig server) async {
    setState(() => _testingIds.add(server.id));
    try {
      final tools = await _client.listTools(server);
      if (!mounted) return;
      setState(() => _toolCounts[server.id] = tools.length);
      showToast(context, '连接成功，发现 ${tools.length} 个工具');
    } catch (e) {
      if (mounted) showToast(context, '连接失败：$e');
    } finally {
      if (mounted) setState(() => _testingIds.remove(server.id));
    }
  }

  Future<void> _showAddOrEditDialog(
    List<McpServerConfig> current, {
    McpServerConfig? existing,
  }) async {
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    final urlCtrl = TextEditingController(text: existing?.url ?? '');
    final tokenCtrl = TextEditingController(text: existing?.bearerToken ?? '');
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(existing == null ? '添加 HTTP/SSE MCP 服务' : '编辑 MCP 服务'),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: '服务名称',
                  hintText: '如 搜索 / CUA 助手 / 知识库',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlCtrl,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: 'MCP Endpoint URL',
                  hintText: 'https://example.com/mcp',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: tokenCtrl,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'Bearer Token（可选）',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved != true) return;
    final url = urlCtrl.text.trim();
    if (url.isEmpty) return;
    final name = nameCtrl.text.trim().isEmpty ? 'MCP 服务' : nameCtrl.text.trim();
    final updated = List<McpServerConfig>.from(current);
    if (existing == null) {
      updated.add(McpServerConfig(
        id: const Uuid().v4(),
        name: name,
        url: url,
        bearerToken: tokenCtrl.text.trim(),
        enabled: true,
      ));
    } else {
      final idx = updated.indexWhere((e) => e.id == existing.id);
      if (idx >= 0) {
        updated[idx] = existing.copyWith(
          name: name,
          url: url,
          bearerToken: tokenCtrl.text.trim(),
        );
      }
    }
    await _saveServers(updated);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final webFetchEnabled =
        settings[AppConstants.settingWebFetchEnabled] == '1';
    final servers =
        McpServerConfig.decodeList(settings[AppConstants.settingMcpServers]);

    return Scaffold(
      appBar: MacosSafeAppBar(
        title: const Text('工具与 MCP 插件'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '添加 MCP 服务',
            onPressed: () => _showAddOrEditDialog(servers),
          ),
        ],
      ),
      body: ResponsivePageBody(
        maxWidth: 760,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
          Card(
            child: SwitchListTile(
              secondary: const Icon(Icons.public),
              title: const Text('内置网页抓取（fetch_webpage）'),
              subtitle: const Text('对话中允许模型主动读取公开网页正文（无需外部 API Key）'),
              value: webFetchEnabled,
              onChanged: (v) => ref
                  .read(settingsProvider.notifier)
                  .set(AppConstants.settingWebFetchEnabled, v ? '1' : '0'),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Text(
                  'HTTP / SSE MCP 服务器（${servers.length}）',
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                ),
              ),
              FilledButton.tonalIcon(
                onPressed: () => _showAddOrEditDialog(servers),
                icon: const Icon(Icons.add, size: 16),
                label: const Text('添加'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (servers.isEmpty)
            const Card(
              child: ListTile(
                leading: Icon(Icons.extension_outlined),
                title: Text('尚未添加 MCP 服务器'),
                subtitle: Text('支持 Streamable HTTP / JSON-RPC 2.0 MCP 服务，兼容沙盒环境'),
              ),
            )
          else
            for (final s in servers)
              Card(
                child: ListTile(
                  leading: Switch(
                    value: s.enabled,
                    onChanged: (v) async {
                      final next = servers
                          .map((e) => e.id == s.id ? e.copyWith(enabled: v) : e)
                          .toList();
                      await _saveServers(next);
                    },
                  ),
                  title: Text(s.name),
                  subtitle: Text(
                    '${s.url}${_toolCounts[s.id] != null ? '\n可用工具：${_toolCounts[s.id]} 个' : ''}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: '测试并发现工具',
                        icon: _testingIds.contains(s.id)
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.wifi_tethering, size: 18),
                        onPressed: _testingIds.contains(s.id)
                            ? null
                            : () => _testServer(s),
                      ),
                      IconButton(
                        tooltip: '编辑',
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        onPressed: () =>
                            _showAddOrEditDialog(servers, existing: s),
                      ),
                      IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline, size: 18),
                        onPressed: () async {
                          final next =
                              servers.where((e) => e.id != s.id).toList();
                          await _saveServers(next);
                        },
                      ),
                    ],
                  ),
                ),
              ),
        ],
      ),
      ),
    );
  }
}
