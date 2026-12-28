import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../application/providers/api_configs_provider.dart';
import '../../data/preset_providers.dart';
import '../../data/secure_storage/api_key_store.dart';
import '../../domain/models/api_config.dart';
import '../../services/provider_balance_service.dart';
import '../widgets/provider_brand_icon.dart';
import 'api_config_detail_page.dart';

/// API 服务商总览列表页（支持原厂图标、Gemini 默认预设与实时余额展示）。
class ApiConfigListPage extends ConsumerStatefulWidget {
  const ApiConfigListPage({super.key});

  @override
  ConsumerState<ApiConfigListPage> createState() => _ApiConfigListPageState();
}

class _ApiConfigListPageState extends ConsumerState<ApiConfigListPage> {
  final ProviderBalanceService _balanceService = ProviderBalanceService();
  final Map<int, ProviderBalance> _balances = {};
  final Set<int> _loadingIds = {};
  bool _refreshingAll = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _refreshAllBalances();
    });
  }

  Future<void> _refreshBalance(ApiConfig config) async {
    final id = config.id;
    if (id == null) return;
    if (mounted) {
      setState(() => _loadingIds.add(id));
    }
    try {
      final apiKey = config.apiKeyRef.isEmpty
          ? ''
          : (await ApiKeyStore.read(config.apiKeyRef) ?? '');
      final result = await _balanceService.fetchBalance(
        baseUrl: config.baseUrl,
        apiKey: apiKey,
      );
      if (!mounted) return;
      setState(() {
        _balances[id] = result;
      });
    } finally {
      if (mounted) {
        setState(() => _loadingIds.remove(id));
      }
    }
  }

  Future<void> _refreshAllBalances() async {
    if (_refreshingAll) return;
    final configs = ref.read(apiConfigsProvider);
    if (configs.isEmpty) return;
    setState(() => _refreshingAll = true);
    try {
      await Future.wait(configs.map(_refreshBalance));
    } finally {
      if (mounted) setState(() => _refreshingAll = false);
    }
  }

  @override
  Widget build(BuildContext context, ) {
    final apiConfigs = ref.watch(apiConfigsProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final favorites = apiConfigs.where((c) => c.favorite).toList();
    final showFavoriteHeader = favorites.isNotEmpty;
    final itemCount = apiConfigs.length + (showFavoriteHeader ? 1 : 0);

    return Scaffold(
      appBar: AppBar(
        title: const Text('服务商管理'),
        actions: [
          if (apiConfigs.isNotEmpty)
            IconButton(
              icon: _refreshingAll
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Theme.of(context).appBarTheme.foregroundColor ??
                            colorScheme.onPrimary,
                      ),
                    )
                  : const Icon(Icons.account_balance_wallet_outlined),
              tooltip: '刷新全部余额',
              onPressed: _refreshingAll ? null : _refreshAllBalances,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: apiConfigs.isEmpty
                ? _buildEmpty(context)
                : RefreshIndicator(
                    onRefresh: _refreshAllBalances,
                    child: ListView.builder(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      itemCount: itemCount,
                      itemBuilder: (context, index) {
                        if (showFavoriteHeader && index == 0) {
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                            child: Row(
                              children: [
                                Icon(Icons.star,
                                    size: 16, color: Colors.amber.shade700),
                                const SizedBox(width: 6),
                                Text(
                                  '收藏',
                                  style: Theme.of(context)
                                      .textTheme
                                      .labelLarge
                                      ?.copyWith(color: colorScheme.primary),
                                ),
                              ],
                            ),
                          );
                        }
                        final itemIndex =
                            showFavoriteHeader ? index - 1 : index;
                        final config = apiConfigs[itemIndex];
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Divider(height: 1),
                            ListTile(
                              leading: ProviderBrandIcon(
                                name: config.name,
                                baseUrl: config.baseUrl,
                                size: 40,
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      config.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  _buildBalanceChip(context, config),
                                ],
                              ),
                              subtitle: Text(
                                config.baseUrl,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    icon: Icon(
                                      config.favorite
                                          ? Icons.star
                                          : Icons.star_border,
                                      color: config.favorite
                                          ? Colors.amber.shade700
                                          : colorScheme.onSurfaceVariant,
                                    ),
                                    tooltip: config.favorite
                                        ? '取消收藏'
                                        : '收藏（置顶展示）',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () => ref
                                        .read(apiConfigsProvider.notifier)
                                        .toggleFavorite(config),
                                  ),
                                  if (config.enabled) ...[
                                    Container(
                                      width: 8,
                                      height: 8,
                                      decoration: const BoxDecoration(
                                        color: Color(0xFF07C160),
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
                                  Icon(
                                    Icons.chevron_right,
                                    color: colorScheme.onSurfaceVariant,
                                  ),
                                ],
                              ),
                              onTap: () => _openDetail(context, config),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colorScheme.primary,
                    side: BorderSide(color: colorScheme.primary),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(24),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  icon: const Icon(Icons.add),
                  label: const Text('添加'),
                  onPressed: () => _showAddSheet(context),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBalanceChip(BuildContext context, ApiConfig config) {
    final id = config.id;
    if (id == null) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    if (_loadingIds.contains(id)) {
      return const SizedBox(
        width: 12,
        height: 12,
        child: CircularProgressIndicator(strokeWidth: 1.5),
      );
    }
    final balance = _balances[id];
    if (balance == null || balance.status == BalanceStatus.unsupported) {
      return const SizedBox.shrink();
    }
    final Color fg;
    final Color bg;
    switch (balance.status) {
      case BalanceStatus.ok:
        fg = const Color(0xFF07C160);
        bg = const Color(0xFF07C160).withValues(alpha: 0.12);
      case BalanceStatus.localFree:
        fg = colorScheme.onSurfaceVariant;
        bg = colorScheme.surfaceContainerHighest;
      case BalanceStatus.error:
      case BalanceStatus.missingKey:
        fg = colorScheme.error;
        bg = colorScheme.error.withValues(alpha: 0.10);
      case BalanceStatus.unsupported:
        return const SizedBox.shrink();
    }
    return InkWell(
      onTap: () => _refreshBalance(config),
      borderRadius: BorderRadius.circular(4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          balance.label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: fg,
          ),
        ),
      ),
    );
  }

  Widget _buildEmpty(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.dns_outlined,
              size: 48, color: colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text('尚未添加服务商', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(
            '点击下方「添加」，配置 OpenAI / Gemini 等兼容接口后即可对话',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /// 打开详情页；[preset] 非空表示从预设新建（自动填充，仅需填 API Key）。
  Future<void> _openDetail(
    BuildContext context,
    ApiConfig? existing, {
    PresetProvider? preset,
  }) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ApiConfigDetailPage(existing: existing, preset: preset),
      ),
    );
    if (mounted) _refreshAllBalances();
  }

  /// 「+ 添加」：弹出预设服务商选择面板（底部弹层）。
  void _showAddSheet(BuildContext context) {
    final pageContext = context;
    final existingNames =
        ref.read(apiConfigsProvider).map((c) => c.name).toSet();
    showModalBottomSheet<void>(
      context: pageContext,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                '选择服务商预设',
                style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
            ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final preset in presetProviders)
                    ListTile(
                      leading: ProviderBrandIcon(
                        name: preset.name,
                        baseUrl: preset.baseUrl,
                        iconKey: preset.iconKey,
                        size: 38,
                      ),
                      title: Text(preset.name),
                      subtitle: Text(
                        preset.baseUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: existingNames.contains(preset.name)
                          ? Text(
                              '已添加',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(sheetContext)
                                    .colorScheme
                                    .primary,
                              ),
                            )
                          : null,
                      onTap: () {
                        Navigator.of(sheetContext).pop();
                        final existing = ref
                            .read(apiConfigsProvider)
                            .where((c) => c.name == preset.name)
                            .firstOrNull;
                        _openDetail(
                          pageContext,
                          existing,
                          preset: existing == null ? preset : null,
                        );
                      },
                    ),
                  const Divider(),
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('手动配置'),
                    subtitle: const Text('自定义名称 / 接口地址 / 模型列表'),
                    onTap: () {
                      Navigator.of(sheetContext).pop();
                      _openDetail(pageContext, null);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
