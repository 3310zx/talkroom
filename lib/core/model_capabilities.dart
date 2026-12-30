/// 模型能力与上下文长度识别器。
///
/// 结合两部分信息：
/// 1. 服务商 `/models` 接口返回的真实元数据字段（兼容 OpenRouter / SiliconFlow /
///    OneAPI / NewAPI / Ollama / vLLM / Gemini OpenAI 兼容层等常见扩展字段）；
/// 2. 主流模型家族命名启发式规则（在标准 OpenAI `/models` 仅返回 `id` 时兜底推断）。
library;

/// 思考强度档位（对话页选择器与请求组装共用）。
enum ReasoningEffortLevel {
  auto('auto', '默认', '跟随模型默认思考策略（不附加额外参数）'),
  off('off', '关闭', '尽可能关闭思考过程，优先最快响应'),
  low('low', '低', '轻量思考，适合简单问答与日常对话'),
  medium('medium', '中', '均衡思考深度与响应速度'),
  high('high', '高', '深度推理，适合复杂代码、数学与长篇推演');

  const ReasoningEffortLevel(this.wireValue, this.label, this.description);

  final String wireValue;
  final String label;
  final String description;

  static ReasoningEffortLevel fromWire(String? raw) {
    if (raw == null || raw.isEmpty) return ReasoningEffortLevel.auto;
    for (final level in ReasoningEffortLevel.values) {
      if (level.wireValue == raw) return level;
    }
    return ReasoningEffortLevel.auto;
  }
}

/// 单个模型的能力与规格画像。
class ModelCapabilityInfo {
  const ModelCapabilityInfo({
    required this.id,
    this.displayName,
    this.contextTokens,
    this.supportsVision = false,
    this.supportsImageGen = false,
    this.supportsVideoGen = false,
    this.supportsReasoningEffort = false,
  });

  final String id;
  final String? displayName;

  /// 上下文窗口大小（token 数，未知时为 null）。
  final int? contextTokens;

  /// 是否支持视觉输入（识图 / 多模态理解）。
  final bool supportsVision;

  /// 是否支持图片生成（文生图 / 图生图）。
  final bool supportsImageGen;

  /// 是否支持视频生成（文生视频 / 图生视频）。
  final bool supportsVideoGen;

  /// 是否支持思考强度 / 推理深度调节。
  final bool supportsReasoningEffort;

  /// 是否有图片或视频生成能力。
  bool get supportsMediaGen => supportsImageGen || supportsVideoGen;

  /// 格式化上下文窗口标签（如 `128K`、`1M`、`32K`）；未知时返回 null。
  String? get contextLabel {
    final tokens = contextTokens;
    if (tokens == null || tokens <= 0) return null;
    if (tokens >= 1000000) {
      final m = tokens / 1000000.0;
      // 兼容 1048576 (1024*1024) 这类 2 的幂写法，统一展示为 1M / 2M
      final rounded = (tokens / 1000000.0).round();
      if ((tokens - rounded * 1048576).abs() <= 65536 ||
          (m - rounded).abs() < 0.08) {
        return '${rounded}M';
      }
      return '${m.toStringAsFixed(1)}M';
    }
    if (tokens >= 1000) {
      final k = (tokens / 1024.0);
      // 兼容 131072 -> 128K、65536 -> 64K、32768 -> 32K、128000 -> 128K
      for (final std in const [4, 8, 16, 32, 64, 96, 128, 160, 200, 256, 400, 512]) {
        if ((k - std).abs() <= 2.5 || ((tokens / 1000.0) - std).abs() <= 2.0) {
          return '${std}K';
        }
      }
      return '${(tokens / 1000).round()}K';
    }
    return '$tokens';
  }
}

/// 模型能力解析与进程内元数据缓存。
abstract final class ModelCapabilities {
  /// 缓存从 `/models` 接口拿到的真实模型能力（key 为小写 modelId），
  /// 供已保存模型卡片与聊天页模型切换器直接复用精确规格。
  static final Map<String, ModelCapabilityInfo> _runtimeCache = {};

  /// 写入运行期拉取到的模型能力缓存。
  static void cacheAll(Iterable<ModelCapabilityInfo> items) {
    for (final item in items) {
      _runtimeCache[item.id.toLowerCase()] = item;
    }
  }

  /// 清空运行期缓存（仅测试用）。
  static void clearCacheForTest() => _runtimeCache.clear();

  /// 根据模型 ID 获取能力画像（优先命中接口真实缓存，未命中走启发式推断）。
  static ModelCapabilityInfo resolve(String modelId) {
    final trimmed = modelId.trim();
    final cached = _runtimeCache[trimmed.toLowerCase()];
    if (cached != null) {
      return cached.id == trimmed
          ? cached
          : ModelCapabilityInfo(
              id: trimmed,
              displayName: cached.displayName,
              contextTokens: cached.contextTokens,
              supportsVision: cached.supportsVision,
              supportsImageGen: cached.supportsImageGen,
              supportsVideoGen: cached.supportsVideoGen,
              supportsReasoningEffort: cached.supportsReasoningEffort,
            );
    }
    return inferFromId(trimmed);
  }

  /// 从 `/models` 单个 JSON 条目解析能力画像（融合真实字段 + 命名启发式兜底）。
  static ModelCapabilityInfo? fromApiJson(Object? raw) {
    if (raw is! Map) return null;
    final map = raw.cast<String, dynamic>();
    final idRaw = map['id'] ?? map['name'];
    if (idRaw is! String || idRaw.trim().isEmpty) return null;
    final id = idRaw.trim();
    final heuristic = inferFromId(id);

    final displayName = _stringOrNull(map['name']) ??
        _stringOrNull(map['display_name']) ??
        _stringOrNull(map['nickname']);

    // 1. 上下文窗口
    int? contextTokens = _parsePositiveInt(map['context_length']) ??
        _parsePositiveInt(map['context_window']) ??
        _parsePositiveInt(map['max_context_length']) ??
        _parsePositiveInt(map['input_token_limit']) ??
        _parsePositiveInt(map['max_input_tokens']) ??
        _parsePositiveInt(map['num_ctx']);
    if (contextTokens == null && map['top_provider'] is Map) {
      contextTokens = _parsePositiveInt(
          (map['top_provider'] as Map)['context_length']);
    }
    if (contextTokens == null && map['limits'] is Map) {
      final limits = map['limits'] as Map;
      contextTokens = _parsePositiveInt(limits['max_context_tokens']) ??
          _parsePositiveInt(limits['context_window']);
    }
    contextTokens ??= heuristic.contextTokens;

    // 2. 模态与类型字段解析
    var vision = heuristic.supportsVision;
    var imageGen = heuristic.supportsImageGen;
    var videoGen = heuristic.supportsVideoGen;
    var reasoningEffort = heuristic.supportsReasoningEffort;

    final arch = map['architecture'];
    if (arch is Map) {
      final inMods = _stringList(arch['input_modalities']);
      final outMods = _stringList(arch['output_modalities']);
      final modality = (_stringOrNull(arch['modality']) ?? '').toLowerCase();
      if (inMods.any((m) => m.contains('image') || m.contains('video')) ||
          modality.contains('image->') ||
          modality.contains('+image')) {
        vision = true;
      }
      if (outMods.any((m) => m.contains('image')) ||
          modality.endsWith('->image')) {
        imageGen = true;
      }
      if (outMods.any((m) => m.contains('video')) ||
          modality.endsWith('->video')) {
        videoGen = true;
      }
    }

    final inModsTop = _stringList(map['input_modalities']);
    final outModsTop = _stringList(map['output_modalities']);
    if (inModsTop.any((m) => m.contains('image') || m.contains('video'))) {
      vision = true;
    }
    if (outModsTop.any((m) => m.contains('image'))) imageGen = true;
    if (outModsTop.any((m) => m.contains('video'))) videoGen = true;

    final typeStr = [
      _stringOrNull(map['type']),
      _stringOrNull(map['sub_type']),
      _stringOrNull(map['task_type']),
      ..._stringList(map['tags']),
      ..._stringList(map['capabilities'] is List ? map['capabilities'] : null),
    ].whereType<String>().join(' ').toLowerCase();

    if (typeStr.contains('vision') ||
        typeStr.contains('multimodal') ||
        typeStr.contains('image-to-text')) {
      vision = true;
    }
    if (typeStr.contains('text-to-image') ||
        typeStr.contains('image-generation') ||
        typeStr.contains('image_generation')) {
      imageGen = true;
    }
    if (typeStr.contains('text-to-video') ||
        typeStr.contains('image-to-video') ||
        typeStr.contains('video-generation') ||
        typeStr.contains('video_generation')) {
      videoGen = true;
    }
    if (typeStr.contains('reasoning') || typeStr.contains('thinking')) {
      reasoningEffort = true;
    }

    final caps = map['capabilities'];
    if (caps is Map) {
      if (caps['vision'] == true || caps['multimodal'] == true) vision = true;
      if (caps['image_generation'] == true) imageGen = true;
      if (caps['video_generation'] == true) videoGen = true;
      if (caps['reasoning'] == true ||
          caps['reasoning_effort'] == true ||
          caps['thinking'] == true) {
        reasoningEffort = true;
      }
    }

    final supportedParams = _stringList(map['supported_parameters']);
    if (supportedParams.any((p) =>
        p == 'reasoning' ||
        p == 'reasoning_effort' ||
        p == 'thinking' ||
        p == 'enable_thinking' ||
        p == 'include_reasoning')) {
      reasoningEffort = true;
    }

    final info = ModelCapabilityInfo(
      id: id,
      displayName: (displayName != null && displayName != id) ? displayName : null,
      contextTokens: contextTokens,
      supportsVision: vision,
      supportsImageGen: imageGen,
      supportsVideoGen: videoGen,
      supportsReasoningEffort: reasoningEffort,
    );
    _runtimeCache[id.toLowerCase()] = info;
    return info;
  }

  /// 纯基于模型 ID 的能力与上下文长度启发式推断。
  static ModelCapabilityInfo inferFromId(String modelId) {
    final lower = modelId.trim().toLowerCase();

    final imageGen = _matchesAny(lower, const [
      'dall-e',
      'gpt-image',
      'imagen',
      'image-generation',
      'flash-image',
      'flux',
      'stable-diffusion',
      'sdxl',
      'sd-3',
      'sd3',
      'kolors',
      'cogview',
      'ideogram',
      'recraft',
      'midjourney',
      'playground-v',
      'wanx',
      'qwen-image',
      'hidream',
      'janus-pro',
    ]);

    final videoGen = _matchesAny(lower, const [
      'sora',
      'veo',
      'cogvideo',
      'hunyuanvideo',
      'hunyuan-video',
      'kling',
      'luma',
      'ltx-video',
      'mochi-1',
      'skyreels',
      'seedance',
      'step-video',
      'minimax-video',
      'hailuo',
      't2v',
      'i2v',
      'wan2.',
      'wan-2.',
      'wan-ai/wan',
    ]);

    final vision = !imageGen &&
        !videoGen &&
        (_matchesAny(lower, const [
              'vision',
              '-vl',
              '_vl',
              '/vl',
              'vl-',
              'qvq',
              'pixtral',
              'llava',
              'internvl',
              'minicpm-v',
              'glm-4v',
              'glm-4.5v',
              'step-1v',
              'step-1o',
              'kimi-vl',
              'kimi-latest',
              'janus',
              'gpt-4o',
              'gpt-4.1',
              'gpt-4.5',
              'gpt-5',
              'gpt-4-turbo',
              'chatgpt-4o',
              'claude-3',
              'claude-3.5',
              'claude-3.7',
              'claude-4',
              'claude-sonnet',
              'claude-opus',
              'claude-haiku',
              'gemini-1.5',
              'gemini-2',
              'gemini-3',
              'gemini-exp',
              'gemini-pro-vision',
              'grok-2-vision',
              'grok-3',
              'grok-4',
              'llama-4',
              'llama-3.2-11b',
              'llama-3.2-90b',
            ]) ||
            RegExp(r'(^|[/-])(o1|o3|o4-mini)($|[-/])').hasMatch(lower) &&
                !lower.contains('o1-mini') &&
                !lower.contains('o1-preview') &&
                !lower.contains('o3-mini'));

    final reasoningEffort = !imageGen &&
        !videoGen &&
        (_matchesAny(lower, const [
              'thinking',
              'reasoner',
              'deepseek-r1',
              '/r1',
              '-r1',
              'qwq',
              'qvq',
              'qwen3',
              'glm-z1',
              'glm-4.5',
              'claude-3-7',
              'claude-3.7',
              'claude-4',
              'claude-sonnet-4',
              'claude-opus-4',
              'gemini-2.5',
              'gemini-3',
              'grok-3-mini',
              'grok-4',
              'gpt-5',
              'deepseek-v3.1',
              'deepseek-v3.2',
              'deepseek-v4',
              'minimax-m1',
              'hunyuan-t1',
            ]) ||
            RegExp(r'(^|[/-])(o1|o3|o4)(-|$)').hasMatch(lower) ||
            lower == 'o1' ||
            lower == 'o3');

    final contextTokens = (imageGen || videoGen)
        ? null
        : _inferContextTokens(lower);

    return ModelCapabilityInfo(
      id: modelId.trim(),
      contextTokens: contextTokens,
      supportsVision: vision,
      supportsImageGen: imageGen,
      supportsVideoGen: videoGen,
      supportsReasoningEffort: reasoningEffort,
    );
  }

  static int? _inferContextTokens(String lower) {
    // 1. 显式后缀/标记（如 -128k, -32k, -1m, -200k）
    final explicitM = RegExp(r'(?:^|[-_/])([124])m(?:$|[-_/])').firstMatch(lower);
    if (explicitM != null) {
      return int.parse(explicitM.group(1)!) * 1000000;
    }
    final explicitK =
        RegExp(r'(?:^|[-_/])(4|8|16|32|64|96|128|200|256|512)k(?:$|[-_/])')
            .firstMatch(lower);
    if (explicitK != null) {
      return int.parse(explicitK.group(1)!) * 1000;
    }

    // 2. 主流模型家族默认上下文窗口
    if (lower.contains('gemini-1.5') ||
        lower.contains('gemini-2') ||
        lower.contains('gemini-3') ||
        lower.contains('gemini-exp')) {
      return 1000000;
    }
    if (lower.contains('gpt-4.1') ||
        lower.contains('qwen-long') ||
        lower.contains('glm-4-long') ||
        lower.contains('llama-4') ||
        lower.contains('minimax-text-01') ||
        lower.contains('minimax-m1')) {
      return 1000000;
    }
    if (lower.contains('gpt-5')) {
      return 400000;
    }
    if (lower.contains('grok-4')) {
      return 256000;
    }
    if (lower.contains('claude-3') ||
        lower.contains('claude-4') ||
        lower.contains('claude-sonnet') ||
        lower.contains('claude-opus') ||
        lower.contains('claude-haiku') ||
        RegExp(r'(^|[/-])(o1|o3|o4)').hasMatch(lower) ||
        lower.contains('minimax')) {
      return 200000;
    }
    if (lower.contains('gpt-4o') ||
        lower.contains('gpt-4.5') ||
        lower.contains('gpt-4-turbo') ||
        lower.contains('deepseek') ||
        lower.contains('qwen2.5') ||
        lower.contains('qwen3') ||
        lower.contains('qwen-max') ||
        lower.contains('qwen-plus') ||
        lower.contains('qwen-turbo') ||
        lower.contains('qwen-vl') ||
        lower.contains('qwq') ||
        lower.contains('qvq') ||
        lower.contains('glm-4') ||
        lower.contains('glm-z1') ||
        lower.contains('kimi') ||
        lower.contains('doubao') ||
        lower.contains('hunyuan') ||
        lower.contains('hy4') ||
        lower.contains('grok-3') ||
        lower.contains('llama-3.1') ||
        lower.contains('llama-3.2') ||
        lower.contains('llama-3.3') ||
        lower.contains('mistral-large') ||
        lower.contains('pixtral')) {
      return 128000;
    }
    if (lower.contains('qwen2') ||
        lower.contains('yi-large') ||
        lower.contains('mixtral-8x7b')) {
      return 32000;
    }
    if (lower.contains('gpt-3.5')) {
      return 16000;
    }
    if (lower.contains('gpt-4')) {
      return 8000;
    }
    return null;
  }

  static bool _matchesAny(String lower, List<String> needles) {
    for (final n in needles) {
      if (lower.contains(n)) return true;
    }
    return false;
  }

  static String? _stringOrNull(Object? v) => v is String ? v : null;

  static int? _parsePositiveInt(Object? v) {
    if (v is int && v > 0) return v;
    if (v is num && v > 0) return v.toInt();
    if (v is String) {
      final parsed = int.tryParse(v.trim());
      if (parsed != null && parsed > 0) return parsed;
    }
    return null;
  }

  static List<String> _stringList(Object? v) {
    if (v is! List) return const [];
    return v
        .map((e) => e?.toString().toLowerCase().trim() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
  }
}
