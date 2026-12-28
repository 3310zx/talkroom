/// 预设服务商清单（独立数据文件，不依赖 UI 层）。
///
/// 用于「添加服务商」时快速填充接口地址与常用模型，用户只需填写
/// API Key 即可使用。数据只读，不会写入 SQLite；真实配置仍由用户
/// 在 [ApiConfigDetailPage] 中确认后通过 [apiConfigsProvider] 保存。
class PresetProvider {
  final String name;
  final String baseUrl;
  final List<String> modelIds;
  final bool requiresApiKey;
  final int brandColorArgb;

  /// 原厂品牌图标键名（由 UI 层 `ProviderBrandIcon` 映射绘制）。
  final String iconKey;

  const PresetProvider({
    required this.name,
    required this.baseUrl,
    required this.modelIds,
    required this.requiresApiKey,
    required this.brandColorArgb,
    required this.iconKey,
  });
}

/// 内置预设服务商清单（含 OpenAI、Gemini、DeepSeek 等 10 家常用服务商）。
const List<PresetProvider> presetProviders = [
  PresetProvider(
    name: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    modelIds: ['gpt-4o', 'gpt-4o-mini', 'gpt-4.1', 'gpt-4.1-mini', 'o3-mini'],
    requiresApiKey: true,
    brandColorArgb: 0xFF10A37F, // OpenAI 绿
    iconKey: 'openai',
  ),
  PresetProvider(
    name: 'Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
    modelIds: [
      'gemini-2.5-pro',
      'gemini-2.5-flash',
      'gemini-2.5-flash-lite',
      'gemini-2.0-flash',
    ],
    requiresApiKey: true,
    brandColorArgb: 0xFF4285F4, // Google Gemini 蓝
    iconKey: 'gemini',
  ),
  PresetProvider(
    name: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    modelIds: ['deepseek-chat', 'deepseek-reasoner'],
    requiresApiKey: true,
    brandColorArgb: 0xFF4D6BFE, // DeepSeek 蓝紫
    iconKey: 'deepseek',
  ),
  PresetProvider(
    name: 'SiliconFlow',
    baseUrl: 'https://api.siliconflow.cn/v1',
    modelIds: [
      'deepseek-ai/DeepSeek-V3',
      'Qwen/Qwen2.5-72B-Instruct',
      'THUDM/GLM-4-9B-Chat',
      'meta-llama/Llama-3.3-70B-Instruct',
    ],
    requiresApiKey: true,
    brandColorArgb: 0xFF00A8E8, // 硅基流动天蓝
    iconKey: 'siliconflow',
  ),
  PresetProvider(
    name: 'Kimi',
    baseUrl: 'https://api.moonshot.cn/v1',
    modelIds: [
      'kimi-k2-0711-preview',
      'moonshot-v1-128k',
      'moonshot-v1-32k',
      'moonshot-v1-8k',
    ],
    requiresApiKey: true,
    brandColorArgb: 0xFF6C5CE7, // 月之暗面紫
    iconKey: 'kimi',
  ),
  PresetProvider(
    name: '智谱 GLM',
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    modelIds: ['glm-4-plus', 'glm-4-air', 'glm-4-flash'],
    requiresApiKey: true,
    brandColorArgb: 0xFF3B82F6, // 智谱蓝
    iconKey: 'zhipu',
  ),
  PresetProvider(
    name: '通义千问',
    baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
    modelIds: ['qwen-max', 'qwen-plus', 'qwen-turbo', 'qwen-long'],
    requiresApiKey: true,
    brandColorArgb: 0xFFFF6A00, // 通义橙红
    iconKey: 'qwen',
  ),
  PresetProvider(
    name: 'Ollama 本地',
    baseUrl: 'http://localhost:11434/v1',
    modelIds: ['llama3.1', 'qwen2.5', 'qwen2.5-coder', 'deepseek-r1'],
    requiresApiKey: false, // 本地服务，无需密钥
    brandColorArgb: 0xFF1E1E1E, // Ollama 黑
    iconKey: 'ollama',
  ),
  PresetProvider(
    name: 'Groq',
    baseUrl: 'https://api.groq.com/openai/v1',
    modelIds: [
      'llama-3.3-70b-versatile',
      'llama-3.1-8b-instant',
      'mixtral-8x7b-32768',
    ],
    requiresApiKey: true,
    brandColorArgb: 0xFFF55036, // Groq 橙红
    iconKey: 'groq',
  ),
  PresetProvider(
    name: '火山方舟豆包',
    baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
    modelIds: [
      'doubao-pro-32k',
      'doubao-pro-4k',
      'doubao-lite-32k',
      'doubao-lite-4k',
    ],
    requiresApiKey: true,
    brandColorArgb: 0xFF165DFF, // 火山引擎蓝
    iconKey: 'doubao',
  ),
];

/// 按名称查找预设（用于判断某服务商是否来自预设）。
PresetProvider? presetProviderByName(String name) {
  for (final p in presetProviders) {
    if (p.name == name) return p;
  }
  return null;
}

/// 根据服务商名称或 baseUrl 推断原厂图标键名（自定义别名也能正确命中原厂图标）。
String detectProviderIconKey({required String name, String baseUrl = ''}) {
  final n = name.toLowerCase();
  final u = baseUrl.toLowerCase();
  if (n.contains('gemini') ||
      n.contains('google') ||
      u.contains('generativelanguage.googleapis.com')) {
    return 'gemini';
  }
  if (n.contains('deepseek') || u.contains('api.deepseek.com')) {
    return 'deepseek';
  }
  if (n.contains('openai') || u.contains('api.openai.com')) {
    return 'openai';
  }
  if (n.contains('silicon') || n.contains('硅基') || u.contains('siliconflow')) {
    return 'siliconflow';
  }
  if (n.contains('kimi') || n.contains('moonshot') || u.contains('moonshot')) {
    return 'kimi';
  }
  if (n.contains('glm') || n.contains('智谱') || u.contains('bigmodel.cn')) {
    return 'zhipu';
  }
  if (n.contains('qwen') ||
      n.contains('通义') ||
      n.contains('千问') ||
      u.contains('dashscope.aliyuncs.com')) {
    return 'qwen';
  }
  if (n.contains('ollama') ||
      u.contains('localhost:11434') ||
      u.contains('127.0.0.1:11434')) {
    return 'ollama';
  }
  if (n.contains('groq') || u.contains('api.groq.com')) {
    return 'groq';
  }
  if (n.contains('doubao') ||
      n.contains('豆包') ||
      n.contains('火山') ||
      u.contains('volces.com')) {
    return 'doubao';
  }
  return '';
}
