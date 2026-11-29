/// 配对二维码解析（v1.2.26 从 ScanPairPage 的 _parsePairUrl 抽为顶层纯函数）。
///
/// 抽出的动因：扫码配对逻辑无法在单测中直接触达（依赖相机与 State），
/// 而其中唯一的纯逻辑就是协议串解析。抽为无副作用的顶层函数后，
/// 生产代码与回归测试共用同一份实现，避免两处逻辑漂移。
library;

/// 配对二维码协议前缀。
const String pairUrlPrefix = 'talkroom://pair';

/// 解析约定格式：talkroom://pair?host=192.168.1.100&port=8787&code=123456
///
/// 规则：
/// - 仅接受以 [pairUrlPrefix] 开头的字符串，前缀不符直接返回 null；
/// - host / port / code 三个查询参数各自 trim 后必须均非空，否则返回 null；
/// - 成功时返回 `{'host': ..., 'port': ..., 'code': ...}`（键名与页面回填字段一致）。
///
/// 端口不做数字校验：由连接配置页在提交时用 `int.tryParse` 统一拦截并提示，
/// 保持本函数只负责协议结构判定。
Map<String, String>? parsePairUrl(String raw) {
  if (!raw.startsWith(pairUrlPrefix)) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null) return null;
  final host = uri.queryParameters['host']?.trim() ?? '';
  final port = uri.queryParameters['port']?.trim() ?? '';
  final code = uri.queryParameters['code']?.trim() ?? '';
  if (host.isEmpty || port.isEmpty || code.isEmpty) return null;
  return {'host': host, 'port': port, 'code': code};
}
