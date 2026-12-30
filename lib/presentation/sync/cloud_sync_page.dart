import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/cloud_sync_provider.dart';
import '../../application/providers/settings_provider.dart';
import '../../core/constants.dart';
import '../widgets/macos_page_chrome.dart';
import '../../core/utils.dart';

/// Cloudflare Worker + D1 自动云同步配置页。
class CloudSyncPage extends ConsumerStatefulWidget {
  const CloudSyncPage({super.key});

  @override
  ConsumerState<CloudSyncPage> createState() => _CloudSyncPageState();
}

class _CloudSyncPageState extends ConsumerState<CloudSyncPage> {
  final _urlCtrl = TextEditingController();
  final _tokenCtrl = TextEditingController();
  bool _enabled = false;
  bool _testing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _enabled = settings[AppConstants.settingCloudSyncEnabled] == '1';
    _urlCtrl.text = settings[AppConstants.settingCloudSyncUrl] ?? '';
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final url = _urlCtrl.text.trim();
    final token = _tokenCtrl.text.trim();
    if (_enabled && url.isEmpty) {
      showToast(context, '请填写 Cloudflare Worker 地址');
      return;
    }
    setState(() => _saving = true);
    try {
      final service = ref.read(cloudSyncServiceProvider);
      await service.saveConfig(enabled: _enabled, url: url, token: token);
      await ref.read(settingsProvider.notifier).load();
      ref.read(cloudSyncStatusProvider.notifier).setConfig(
            enabled: _enabled,
            url: url,
          );
      if (!mounted) return;
      showToast(context, _enabled ? '已保存并启用 Cloudflare 云同步' : '已关闭云同步');
      if (_enabled) {
        final (ok, msg) = await service.syncOnce();
        if (mounted) showToast(context, msg);
        if (ok) _tokenCtrl.clear();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _test() async {
    setState(() => _testing = true);
    try {
      final (_, msg) = await ref
          .read(cloudSyncServiceProvider)
          .testConnection(url: _urlCtrl.text.trim());
      if (mounted) showToast(context, msg);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _syncNow() async {
    final (_, msg) = await ref
        .read(cloudSyncServiceProvider)
        .syncOnce(force: true);
    if (mounted) showToast(context, msg);
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(cloudSyncStatusProvider);
    final lastAt = status.lastSyncAtMs;
    final lastText = lastAt == null
        ? '从未同步'
        : DateTime.fromMillisecondsSinceEpoch(lastAt)
            .toLocal()
            .toString()
            .substring(0, 19);

    return Scaffold(
      appBar: const MacosSafeAppBar(title: Text('Cloudflare 云同步')),
      body: ResponsivePageBody(
        maxWidth: 720,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
          Card(
            child: ListTile(
              leading: Icon(
                status.syncing
                    ? Icons.sync
                    : (status.enabled ? Icons.cloud_done : Icons.cloud_off),
                color: status.enabled ? Colors.green : Colors.grey,
                size: 32,
              ),
              title: Text(
                status.syncing
                    ? '正在同步…'
                    : (status.enabled ? '自动云同步已开启' : '未开启'),
              ),
              subtitle: Text(
                '上次同步：$lastText'
                '${status.lastError == null ? '' : '\n${status.lastError}'}',
              ),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            title: const Text('启用自动云同步'),
            subtitle: const Text('发消息/改会话后自动 2 秒防抖同步，切回前台自动补拉'),
            value: _enabled,
            onChanged: (v) => setState(() => _enabled = v),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _urlCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Cloudflare Worker 地址',
              hintText: 'https://talkroom-sync.xxx.workers.dev',
              prefixIcon: Icon(Icons.cloud_outlined),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _tokenCtrl,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'SYNC_TOKEN（留空则保留已保存令牌）',
              hintText: '与 Worker Secret 中的 SYNC_TOKEN 一致',
              prefixIcon: Icon(Icons.key_outlined),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _testing ? null : _test,
                  icon: _testing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.wifi_tethering),
                  label: const Text('测试连接'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: status.syncing ? null : _syncNow,
                  icon: const Icon(Icons.sync),
                  label: const Text('立即同步'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _saving ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label: Text(_saving ? '保存中…' : '保存配置'),
          ),
          const SizedBox(height: 24),
          Text(
            '部署说明：\n'
            '1. 在仓库目录 cloudflare/talkroom-sync/ 下运行 wrangler d1 create 创建免费 D1 数据库；\n'
            '2. 执行 schema.sql 建表并用 wrangler secret put SYNC_TOKEN 设置私有令牌；\n'
            '3. 运行 wrangler deploy 部署后填入上方 Worker 地址与令牌；\n'
            '4. 若国内网络访问 workers.dev 不稳，建议在 Cloudflare 绑定自定义域名；\n'
            '5. 云同步与局域网同步使用独立游标，可同时开启、互不冲突。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
      ),
    );
  }
}
