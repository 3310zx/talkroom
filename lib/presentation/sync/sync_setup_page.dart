import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/api_configs_provider.dart';
import '../../application/providers/settings_provider.dart';
import '../../application/providers/sync_provider.dart';
import '../../core/constants.dart';
import '../../core/utils.dart';
import '../../services/local_server/lan_discovery.dart';
import 'cloud_sync_page.dart';
import 'scan_pair_page.dart';

/// 客户端连接配置页（PRD 第 7 章 7.3，v2 增强）。
///
/// 支持：
/// - 扫码/手动输入电脑局域网 IP、端口、6 位配对码完成配对；
/// - 备用地址（Tailscale / ZeroTier / 反代地址）自动故障切换；
/// - 立即手动同步（会话元数据 + 消息 + 附件）；
/// - 一键从电脑端导入已启用的 API 服务商配置。
class SyncSetupPage extends ConsumerStatefulWidget {
  const SyncSetupPage({super.key});

  @override
  ConsumerState<SyncSetupPage> createState() => _SyncSetupPageState();
}

class _SyncSetupPageState extends ConsumerState<SyncSetupPage> {
  final _hostCtrl = TextEditingController();
  final _portCtrl = TextEditingController();
  final _altHostCtrl = TextEditingController();
  final _altPortCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  bool _pairing = false;
  bool _discovering = false;
  bool _syncingNow = false;
  bool _importingConfigs = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _hostCtrl.text = settings[AppConstants.settingSyncHost] ?? '';
    _portCtrl.text =
        settings[AppConstants.settingSyncPort] ?? '${AppConstants.defaultServerPort}';
    _altHostCtrl.text = settings[AppConstants.settingSyncAltHost] ?? '';
    _altPortCtrl.text = settings[AppConstants.settingSyncAltPort] ?? '';
    _nameCtrl.text = settings[AppConstants.settingLocalDeviceName] ?? '我的手机';
  }

  @override
  void dispose() {
    _hostCtrl.dispose();
    _portCtrl.dispose();
    _altHostCtrl.dispose();
    _altPortCtrl.dispose();
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _discoverLan() async {
    if (_discovering) return;
    setState(() => _discovering = true);
    try {
      final servers = await discoverLanServers();
      if (!mounted) return;
      if (servers.isEmpty) {
        _toast('未发现同局域网电脑端，请确认电脑已启动本地服务');
        return;
      }
      if (servers.length == 1) {
        final s = servers.first;
        _hostCtrl.text = s.host;
        _portCtrl.text = '${s.port}';
        _toast('已自动发现电脑：${s.host}:${s.port}，请输入 6 位配对码');
        return;
      }
      final picked = await showDialog<DiscoveredLanServer>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择局域网电脑'),
          children: [
            for (final s in servers)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(s),
                child: Text('${s.host}:${s.port}（协议 v${s.protocolVersion}）'),
              ),
          ],
        ),
      );
      if (picked != null && mounted) {
        _hostCtrl.text = picked.host;
        _portCtrl.text = '${picked.port}';
        _toast('已填入 ${picked.host}:${picked.port}');
      }
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  /// R15：扫码配对入口，进入相机扫码页。
  Future<void> _scanPair() async {
    final parsed = await Navigator.of(context).push<Map<String, String>>(
      MaterialPageRoute(builder: (_) => const ScanPairPage()),
    );
    if (!mounted || parsed == null) return;
    _hostCtrl.text = parsed['host'] ?? '';
    _portCtrl.text = parsed['port'] ?? '';
    _codeCtrl.text = parsed['code'] ?? '';
    _toast('扫码成功，已自动填入电脑 IP、端口与配对码');
  }

  Future<void> _pair() async {
    final host = _hostCtrl.text.trim();
    final port = int.tryParse(_portCtrl.text.trim());
    final code = _codeCtrl.text.trim();
    final name = _nameCtrl.text.trim();
    if (host.isEmpty || port == null) {
      _toast('请填写电脑局域网 IP 与端口');
      return;
    }
    if (code.length != AppConstants.pairCodeLength) {
      _toast('配对码需为 ${AppConstants.pairCodeLength} 位数字');
      return;
    }
    setState(() => _pairing = true);
    final engine = ref.read(syncEngineProvider);
    await engine.saveAltEndpoint(
      host: _altHostCtrl.text.trim(),
      port: int.tryParse(_altPortCtrl.text.trim()),
    );
    final (ok, message) = await engine.pair(
      host: host,
      port: port,
      pairCode: code,
      deviceName: name.isEmpty ? '我的手机' : name,
    );
    if (!mounted) return;
    setState(() => _pairing = false);
    await ref.read(settingsProvider.notifier).load();
    ref.read(syncStatusProvider.notifier).setEnabled(ok);
    ref.read(syncStatusProvider.notifier).setError(ok ? null : message);
    _toast(message);
    if (ok && mounted) {
      _codeCtrl.clear();
      final shouldImport = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('配对成功'),
          content: const Text('已自动开始双向同步会话与消息。\n是否顺便从电脑端导入已启用的 API 服务商配置？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('稍后再说'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('立即导入'),
            ),
          ],
        ),
      );
      if (shouldImport == true && mounted) {
        await _importApiConfigs();
      }
    }
  }

  Future<void> _saveAltEndpoint() async {
    final engine = ref.read(syncEngineProvider);
    await engine.saveAltEndpoint(
      host: _altHostCtrl.text.trim(),
      port: int.tryParse(_altPortCtrl.text.trim()),
    );
    await ref.read(settingsProvider.notifier).load();
    if (!mounted) return;
    _toast(_altHostCtrl.text.trim().isEmpty
        ? '已清除备用地址'
        : '备用地址已保存，局域网不可达时将自动切换');
  }

  Future<void> _syncNow() async {
    if (_syncingNow) return;
    setState(() => _syncingNow = true);
    try {
      await ref.read(syncEngineProvider).syncOnce();
      if (!mounted) return;
      _toast('同步已完成');
    } finally {
      if (mounted) setState(() => _syncingNow = false);
    }
  }

  Future<void> _importApiConfigs() async {
    if (_importingConfigs) return;
    setState(() => _importingConfigs = true);
    try {
      final (ok, message, count) =
          await ref.read(syncEngineProvider).importApiConfigsFromServer();
      if (ok && count > 0) {
        await ref.read(apiConfigsProvider.notifier).load();
      }
      if (!mounted) return;
      _toast(message);
    } finally {
      if (mounted) setState(() => _importingConfigs = false);
    }
  }

  Future<void> _disableSync() async {
    await ref.read(syncEngineProvider).stop();
    await ref.read(settingsProvider.notifier).set(AppConstants.settingSyncEnabled, '0');
    ref.read(syncStatusProvider.notifier).setEnabled(false);
    ref.read(syncStatusProvider.notifier).setConnected(false);
    if (!mounted) return;
    _toast('已关闭局域网同步');
  }

  void _toast(String message) {
    if (!mounted) return;
    showToast(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(syncStatusProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('电脑与手机互联')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _statusCard(sync),
          if (sync.enabled) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _syncingNow ? null : _syncNow,
                    icon: _syncingNow
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync),
                    label: Text(_syncingNow ? '同步中...' : '立即同步'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.tonalIcon(
                    onPressed: _importingConfigs ? null : _importApiConfigs,
                    icon: _importingConfigs
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.download_outlined),
                    label: Text(_importingConfigs ? '导入中...' : '导入 API 配置'),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          TextField(
            controller: _hostCtrl,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: '电脑局域网 IP',
              hintText: '如 192.168.1.100',
              prefixIcon: Icon(Icons.lan_outlined),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _portCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '端口',
              hintText: '默认 8787',
              prefixIcon: Icon(Icons.numbers),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _codeCtrl,
            keyboardType: TextInputType.number,
            maxLength: AppConstants.pairCodeLength,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: '配对码（6 位数字）',
              hintText: '在电脑端「本地服务器」页查看',
              prefixIcon: Icon(Icons.password),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: '设备名称',
              hintText: '如 我的手机',
              prefixIcon: Icon(Icons.smartphone),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('备用地址 / Tailscale（可选）'),
            subtitle: Text(
              _altHostCtrl.text.trim().isEmpty
                  ? '出门不在局域网时自动切换到备用地址'
                  : '已配置：${_altHostCtrl.text.trim()}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            children: [
              const SizedBox(height: 8),
              TextField(
                controller: _altHostCtrl,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '备用 IP 或域名',
                  hintText: '如 100.x.x.x（Tailscale）',
                  prefixIcon: Icon(Icons.public),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _altPortCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: '备用端口（留空同主端口）',
                  prefixIcon: Icon(Icons.numbers),
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: _saveAltEndpoint,
                  icon: const Icon(Icons.save_outlined),
                  label: const Text('保存备用地址'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // R15：扫码配对 + 局域网自动发现入口。
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _discovering ? null : _discoverLan,
                  icon: _discovering
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.radar),
                  label: Text(_discovering ? '搜索中…' : '自动发现电脑'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _scanPair,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('扫码配对'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _pairing ? null : _pair,
            icon: _pairing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.link),
            label: Text(_pairing ? '配对中...' : '手动输入并配对'),
          ),
          if (sync.enabled) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _disableSync,
              icon: const Icon(Icons.link_off),
              label: const Text('关闭同步'),
            ),
          ],
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.cloud_sync_outlined),
              title: const Text('云同步（Cloudflare Worker）'),
              subtitle: const Text('电脑关机或外出时自动通过 Cloudflare 免费额度跨网同步'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const CloudSyncPage()),
              ),
            ),
          ),
          const SizedBox(height: 24),
          Text(
            '使用说明：\n'
            '1. 在电脑端设置 → 本地服务器中启动服务器，展示配对二维码与配对码；\n'
            '2. 推荐点击「扫码配对」扫描二维码，也可手动输入 IP、端口与 6 位配对码；\n'
            '3. 配对后自动通过唯一标识同步会话元数据、消息及图片/文件附件，避免两端会话 id 撞号；\n'
            '4. 可点击「导入 API 配置」一键同步电脑端已启用的服务商与模型；\n'
            '5. 可填写 Tailscale / ZeroTier 等备用地址，离开局域网时自动切换重连；\n'
            '6. 实时推送通道已启用设备令牌鉴权与心跳保活，切回前台自动补拉增量。',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _statusCard(SyncState sync) {
    final color = sync.connected
        ? Colors.green
        : (sync.enabled ? Colors.orange : Colors.grey);
    final lastSync = sync.lastSyncAtMs;
    final lastSyncText = lastSync == null
        ? '从未同步'
        : '最后同步：${DateTime.fromMillisecondsSinceEpoch(lastSync).toLocal().toString().substring(0, 19)}';
    final endpointSuffix = sync.usingFallback ? '（备用地址）' : '';
    return Card(
      child: ListTile(
        leading: Icon(
          sync.connected ? Icons.cloud_done : Icons.cloud_queue,
          color: color,
          size: 36,
        ),
        title: Text(sync.enabled
            ? (sync.connected ? '已连接$endpointSuffix' : '已配对，等待连接')
            : '未配对'),
        subtitle: Text(
          '${sync.host.isEmpty ? '--' : sync.host}:${sync.port == 0 ? '--' : sync.port}\n'
          '$lastSyncText${sync.lastError == null ? '' : '\n${sync.lastError}'}',
        ),
      ),
    );
  }
}
