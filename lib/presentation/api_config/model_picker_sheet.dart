import 'package:flutter/material.dart';

import '../../core/model_capabilities.dart';

/// 模型能力小字与图标标签行（服务商模型列表、拉取模型弹窗、聊天页切换模型共用）。
class ModelCapabilityBadges extends StatelessWidget {
  const ModelCapabilityBadges({
    super.key,
    required this.info,
    this.showUnknownFallback = false,
  });

  final ModelCapabilityInfo info;

  /// 当上下文与四类特殊能力均未识别时，是否展示「通用文本对话」占位说明。
  final bool showUnknownFallback;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final items = <Widget>[];

    final ctxLabel = info.contextLabel;
    if (ctxLabel != null) {
      items.add(_badge(
        context,
        icon: Icons.straighten,
        label: '$ctxLabel 上下文',
        color: cs.onSurfaceVariant,
      ));
    }
    if (info.supportsVision) {
      items.add(_badge(
        context,
        icon: Icons.visibility_outlined,
        label: '视觉',
        color: cs.primary,
      ));
    }
    if (info.supportsImageGen) {
      items.add(_badge(
        context,
        icon: Icons.image_outlined,
        label: '图片生成',
        color: cs.tertiary,
      ));
    }
    if (info.supportsVideoGen) {
      items.add(_badge(
        context,
        icon: Icons.videocam_outlined,
        label: '视频生成',
        color: cs.tertiary,
      ));
    }
    if (info.supportsReasoningEffort) {
      items.add(_badge(
        context,
        icon: Icons.psychology_outlined,
        label: '思考强度',
        color: cs.secondary,
      ));
    }

    if (items.isEmpty) {
      if (!showUnknownFallback) return const SizedBox.shrink();
      items.add(_badge(
        context,
        icon: Icons.chat_bubble_outline,
        label: '文本对话',
        color: cs.onSurfaceVariant,
      ));
    }

    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: items,
    );
  }

  Widget _badge(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11.5, color: color),
          const SizedBox(width: 3),
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              height: 1.2,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 服务商「获取」模型弹窗：支持关键词搜索、能力快捷筛选与多选勾选添加，
/// 不会一次性把服务商上百个模型全部塞进列表。
Future<List<String>?> showSearchableModelPicker({
  required BuildContext context,
  required String providerName,
  required List<ModelCapabilityInfo> fetchedModels,
  required List<String> currentSelectedIds,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => _SearchableModelPickerSheet(
      providerName: providerName,
      fetchedModels: fetchedModels,
      initialSelectedIds: currentSelectedIds,
    ),
  );
}

enum _CapFilter { all, selected, vision, reasoning, mediaGen }

class _SearchableModelPickerSheet extends StatefulWidget {
  const _SearchableModelPickerSheet({
    required this.providerName,
    required this.fetchedModels,
    required this.initialSelectedIds,
  });

  final String providerName;
  final List<ModelCapabilityInfo> fetchedModels;
  final List<String> initialSelectedIds;

  @override
  State<_SearchableModelPickerSheet> createState() =>
      _SearchableModelPickerSheetState();
}

class _SearchableModelPickerSheetState
    extends State<_SearchableModelPickerSheet> {
  final TextEditingController _searchCtrl = TextEditingController();
  late final Set<String> _selected;
  String _query = '';
  _CapFilter _filter = _CapFilter.all;

  @override
  void initState() {
    super.initState();
    _selected = Set<String>.from(widget.initialSelectedIds);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<ModelCapabilityInfo> get _filteredModels {
    final q = _query.trim().toLowerCase();
    return widget.fetchedModels.where((m) {
      final matchesFilter = switch (_filter) {
        _CapFilter.all => true,
        _CapFilter.selected => _selected.contains(m.id),
        _CapFilter.vision => m.supportsVision,
        _CapFilter.reasoning => m.supportsReasoningEffort,
        _CapFilter.mediaGen => m.supportsMediaGen,
      };
      if (!matchesFilter) return false;
      if (q.isEmpty) return true;
      return m.id.toLowerCase().contains(q) ||
          (m.displayName?.toLowerCase().contains(q) ?? false);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final filtered = _filteredModels;
    final screenHeight = MediaQuery.sizeOf(context).height;

    return SizedBox(
      height: (screenHeight * 0.82).clamp(420.0, 760.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '选择要添加的模型',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${widget.providerName.isEmpty ? "当前服务商" : widget.providerName}'
                        ' · 共检测到 ${widget.fetchedModels.length} 个模型，已选 ${_selected.length} 个',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  onPressed: _selected.isEmpty
                      ? null
                      : () => setState(() => _selected.clear()),
                  child: const Text('清空已选'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: TextField(
              controller: _searchCtrl,
              autofocus: false,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search, size: 20),
                hintText: '搜索模型名称（如 deepseek、gemini、qwen、vl…）',
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() => _query = '');
                        },
                      ),
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              onChanged: (v) => setState(() => _query = v),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                _filterChip('全部 (${widget.fetchedModels.length})', _CapFilter.all),
                const SizedBox(width: 6),
                _filterChip('已选 (${_selected.length})', _CapFilter.selected),
                const SizedBox(width: 6),
                _filterChip('视觉理解', _CapFilter.vision,
                    icon: Icons.visibility_outlined),
                const SizedBox(width: 6),
                _filterChip('思考强度', _CapFilter.reasoning,
                    icon: Icons.psychology_outlined),
                const SizedBox(width: 6),
                _filterChip('图片/视频生成', _CapFilter.mediaGen,
                    icon: Icons.image_outlined),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const Divider(height: 1),
          Expanded(
            child: filtered.isEmpty
                ? Center(
                    child: Text(
                      '没有匹配的模型',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final info = filtered[index];
                      final checked = _selected.contains(info.id);
                      return InkWell(
                        onTap: () {
                          setState(() {
                            if (checked) {
                              _selected.remove(info.id);
                            } else {
                              _selected.add(info.id);
                            }
                          });
                        },
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      info.id,
                                      style: theme.textTheme.bodyMedium?.copyWith(
                                        fontWeight: checked
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                      ),
                                    ),
                                    if (info.displayName != null) ...[
                                      const SizedBox(height: 2),
                                      Text(
                                        info.displayName!,
                                        style: theme.textTheme.bodySmall?.copyWith(
                                          color: cs.onSurfaceVariant,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 6),
                                    ModelCapabilityBadges(
                                      info: info,
                                      showUnknownFallback: true,
                                    ),
                                  ],
                                ),
                              ),
                              Checkbox(
                                value: checked,
                                onChanged: (v) {
                                  setState(() {
                                    if (v == true) {
                                      _selected.add(info.id);
                                    } else {
                                      _selected.remove(info.id);
                                    }
                                  });
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: Row(
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: () {
                    // 保留既有已选顺序，新增模型按远端列表顺序追加
                    final ordered = <String>[
                      for (final old in widget.initialSelectedIds)
                        if (_selected.contains(old)) old,
                      for (final m in widget.fetchedModels)
                        if (_selected.contains(m.id) &&
                            !widget.initialSelectedIds.contains(m.id))
                          m.id,
                    ];
                    Navigator.of(context).pop(ordered);
                  },
                  child: Text('确定（已选 ${_selected.length} 个）'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String label, _CapFilter value, {IconData? icon}) {
    final selected = _filter == value;
    return FilterChip(
      visualDensity: VisualDensity.compact,
      avatar: icon == null ? null : Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      selected: selected,
      showCheckmark: icon == null,
      onSelected: (_) => setState(() => _filter = value),
    );
  }
}
