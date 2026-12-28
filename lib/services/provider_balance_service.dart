import 'package:dio/dio.dart';

/// 服务商实时余额查询结果。
enum BalanceStatus {
  /// 成功拉取到真实余额数值。
  ok,

  /// 本地模型服务（如 Ollama），免计费。
  localFree,

  /// 该服务商未开放基于 API Key 的实时余额查询接口。
  unsupported,

  /// 缺少 API Key。
  missingKey,

  /// 网络或接口错误。
  error,
}

class ProviderBalance {
  const ProviderBalance({
    required this.status,
    required this.label,
    this.detail,
    this.consoleUrl,
  });

  final BalanceStatus status;

  /// 简短展示文案（如 `¥12.40`、`$5.00`、`本地免计费`）。
  final String label;

  /// 补充明细（如 `赠送 ¥2.00 · 充值 ¥10.40` 或错误原因）。
  final String? detail;

  /// 服务商用量/账单控制台链接（不支持直查时供用户一键跳转）。
  final String? consoleUrl;
}

/// 服务商实时余额查询服务（支持 DeepSeek、SiliconFlow、Kimi/Moonshot、OpenRouter）。
class ProviderBalanceService {
  ProviderBalanceService({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 8),
              ),
            );

  final Dio _dio;

  /// 按服务商 baseUrl 推断官方用量/账单控制台 URL。
  static String? consoleUrlFor(String baseUrl) {
    final u = baseUrl.toLowerCase();
    if (u.contains('deepseek.com')) return 'https://platform.deepseek.com/usage';
    if (u.contains('siliconflow')) return 'https://cloud.siliconflow.cn/expensebill';
    if (u.contains('moonshot')) return 'https://platform.moonshot.cn/console/pay';
    if (u.contains('openrouter.ai')) return 'https://openrouter.ai/credits';
    if (u.contains('googleapis.com')) return 'https://aistudio.google.com/apikey';
    if (u.contains('openai.com')) return 'https://platform.openai.com/usage';
    if (u.contains('bigmodel.cn')) return 'https://open.bigmodel.cn/finance/overview';
    if (u.contains('dashscope.aliyuncs.com')) return 'https://bailian.console.aliyun.com/';
    if (u.contains('groq.com')) return 'https://console.groq.com/settings/billing';
    if (u.contains('volces.com')) return 'https://console.volcengine.com/ark/';
    return null;
  }

  /// 查询指定服务商实时余额。
  Future<ProviderBalance> fetchBalance({
    required String baseUrl,
    required String apiKey,
  }) async {
    final u = baseUrl.toLowerCase();
    final console = consoleUrlFor(baseUrl);

    if (u.contains('localhost') || u.contains('127.0.0.1')) {
      return const ProviderBalance(
        status: BalanceStatus.localFree,
        label: '本地免计费',
        detail: '本地部署模型，不消耗云端 API 余额',
      );
    }

    final key = apiKey.trim();
    if (u.contains('api.deepseek.com')) {
      if (key.isEmpty) {
        return ProviderBalance(
          status: BalanceStatus.missingKey,
          label: '未填密钥',
          detail: '请先填写 DeepSeek API Key',
          consoleUrl: console,
        );
      }
      return _fetchDeepSeek(key, console);
    }

    if (u.contains('siliconflow')) {
      if (key.isEmpty) {
        return ProviderBalance(
          status: BalanceStatus.missingKey,
          label: '未填密钥',
          detail: '请先填写 SiliconFlow API Key',
          consoleUrl: console,
        );
      }
      return _fetchSiliconFlow(key, console);
    }

    if (u.contains('moonshot')) {
      if (key.isEmpty) {
        return ProviderBalance(
          status: BalanceStatus.missingKey,
          label: '未填密钥',
          detail: '请先填写 Kimi API Key',
          consoleUrl: console,
        );
      }
      return _fetchMoonshot(key, console);
    }

    if (u.contains('openrouter.ai')) {
      if (key.isEmpty) {
        return ProviderBalance(
          status: BalanceStatus.missingKey,
          label: '未填密钥',
          detail: '请先填写 OpenRouter API Key',
          consoleUrl: console,
        );
      }
      return _fetchOpenRouter(key, console);
    }

    return ProviderBalance(
      status: BalanceStatus.unsupported,
      label: '不支持直查',
      detail: '该服务商未开放 API Key 余额接口，可在官方控制台查看',
      consoleUrl: console,
    );
  }

  Future<ProviderBalance> _fetchDeepSeek(String key, String? console) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://api.deepseek.com/user/balance',
        options: Options(headers: {'Authorization': 'Bearer $key'}),
      );
      final list = resp.data?['balance_infos'];
      if (list is List && list.isNotEmpty) {
        final item = list.first as Map<String, dynamic>;
        final currency = (item['currency'] ?? 'CNY').toString();
        final symbol = currency == 'USD' ? r'$' : '¥';
        final total = item['total_balance']?.toString() ?? '0';
        final granted = item['granted_balance']?.toString() ?? '0';
        final topped = item['topped_up_balance']?.toString() ?? '0';
        return ProviderBalance(
          status: BalanceStatus.ok,
          label: '$symbol$total',
          detail: '赠送 $symbol$granted · 充值 $symbol$topped',
          consoleUrl: console,
        );
      }
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: '返回格式异常',
        consoleUrl: console,
      );
    } on DioException catch (e) {
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: _friendlyDioError(e),
        consoleUrl: console,
      );
    }
  }

  Future<ProviderBalance> _fetchSiliconFlow(String key, String? console) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://api.siliconflow.cn/v1/user/info',
        options: Options(headers: {'Authorization': 'Bearer $key'}),
      );
      final data = resp.data?['data'];
      if (data is Map<String, dynamic>) {
        final total = data['totalBalance']?.toString() ??
            data['balance']?.toString() ??
            '0';
        final charge = data['chargeBalance']?.toString();
        final gift = data['balance']?.toString();
        final detail = (charge != null && gift != null)
            ? '赠送 ¥$gift · 充值 ¥$charge'
            : null;
        return ProviderBalance(
          status: BalanceStatus.ok,
          label: '¥$total',
          detail: detail,
          consoleUrl: console,
        );
      }
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: '返回格式异常',
        consoleUrl: console,
      );
    } on DioException catch (e) {
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: _friendlyDioError(e),
        consoleUrl: console,
      );
    }
  }

  Future<ProviderBalance> _fetchMoonshot(String key, String? console) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://api.moonshot.cn/v1/users/me/balance',
        options: Options(headers: {'Authorization': 'Bearer $key'}),
      );
      final data = resp.data?['data'];
      if (data is Map<String, dynamic>) {
        final avail = data['available_balance']?.toString() ?? '0';
        final voucher = data['voucher_balance']?.toString() ?? '0';
        final cash = data['cash_balance']?.toString() ?? '0';
        return ProviderBalance(
          status: BalanceStatus.ok,
          label: '¥$avail',
          detail: '代金券 ¥$voucher · 现金 ¥$cash',
          consoleUrl: console,
        );
      }
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: '返回格式异常',
        consoleUrl: console,
      );
    } on DioException catch (e) {
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: _friendlyDioError(e),
        consoleUrl: console,
      );
    }
  }

  Future<ProviderBalance> _fetchOpenRouter(String key, String? console) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://openrouter.ai/api/v1/credits',
        options: Options(headers: {'Authorization': 'Bearer $key'}),
      );
      final data = resp.data?['data'];
      if (data is Map<String, dynamic>) {
        final total = (data['total_credits'] as num?)?.toDouble() ?? 0.0;
        final used = (data['total_usage'] as num?)?.toDouble() ?? 0.0;
        final remain = total - used;
        return ProviderBalance(
          status: BalanceStatus.ok,
          label: '\$${remain.toStringAsFixed(2)}',
          detail:
              '总额 \$${total.toStringAsFixed(2)} · 已用 \$${used.toStringAsFixed(2)}',
          consoleUrl: console,
        );
      }
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: '返回格式异常',
        consoleUrl: console,
      );
    } on DioException catch (e) {
      return ProviderBalance(
        status: BalanceStatus.error,
        label: '查询失败',
        detail: _friendlyDioError(e),
        consoleUrl: console,
      );
    }
  }

  String _friendlyDioError(DioException e) {
    final code = e.response?.statusCode;
    if (code == 401 || code == 403) return 'API Key 无效或无权访问（HTTP $code）';
    if (code != null) return '接口返回错误（HTTP $code）';
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return '请求超时，请检查网络';
    }
    return e.message ?? '网络异常';
  }
}
