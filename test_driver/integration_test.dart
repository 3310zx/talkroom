import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';

/// 性能取证驱动：把 integration_test 里 binding.reportData 写成本地 JSON。
Future<void> main() async {
  await integrationDriver(
    responseDataCallback: (Map<String, dynamic>? data) async {
      if (data == null) return;
      final file = File('drawer_perf_result.json');
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(data),
      );
      // ignore: avoid_print
      print('PERF_RESULT_FILE=${file.absolute.path}');
    },
  );
}
