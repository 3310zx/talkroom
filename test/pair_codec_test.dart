import 'package:flutter_test/flutter_test.dart';
import 'package:llm_chat_app/core/pair_codec.dart';

void main() {
  group('parsePairUrl 正常解析', () {
    test('标准配对串返回 host/port/code 三项', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=192.168.1.100&port=8787&code=123456',
      );
      expect(parsed, isNotNull);
      expect(parsed!['host'], '192.168.1.100');
      expect(parsed['port'], '8787');
      expect(parsed['code'], '123456');
      // 返回结构必须与连接配置页回填字段一致，且不带多余键。
      expect(parsed.keys.toSet(), {'host', 'port', 'code'});
    });

    test('参数顺序打乱不影响解析', () {
      final parsed = parsePairUrl(
        'talkroom://pair?code=654321&port=9000&host=10.0.0.2',
      );
      expect(parsed, {
        'host': '10.0.0.2',
        'port': '9000',
        'code': '654321',
      });
    });

    test('多余查询参数被忽略', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=192.168.1.100&port=8787&code=123456&extra=1',
      );
      expect(parsed, isNotNull);
      expect(parsed!.length, 3);
      expect(parsed['host'], '192.168.1.100');
    });
  });

  group('parsePairUrl 字段缺失', () {
    test('缺 host 返回 null', () {
      expect(
        parsePairUrl('talkroom://pair?port=8787&code=123456'),
        isNull,
      );
    });

    test('缺 port 返回 null', () {
      expect(
        parsePairUrl('talkroom://pair?host=192.168.1.100&code=123456'),
        isNull,
      );
    });

    test('缺 code 返回 null', () {
      expect(
        parsePairUrl('talkroom://pair?host=192.168.1.100&port=8787'),
        isNull,
      );
    });

    test('三个参数全缺（仅前缀）返回 null', () {
      expect(parsePairUrl('talkroom://pair'), isNull);
    });

    test('参数存在但为空白值返回 null', () {
      expect(
        parsePairUrl('talkroom://pair?host=%20&port=8787&code=123456'),
        isNull,
      );
      expect(
        parsePairUrl('talkroom://pair?host=192.168.1.100&port=8787&code=   '),
        isNull,
      );
    });
  });

  group('parsePairUrl 前缀校验', () {
    test('http 前缀返回 null', () {
      expect(parsePairUrl('https://pair?host=a&port=1&code=2'), isNull);
    });

    test('talkroom 其它路径返回 null', () {
      expect(parsePairUrl('talkroom://other?host=a&port=1&code=2'), isNull);
    });

    test('非 URL 普通文本返回 null', () {
      expect(parsePairUrl('这是一个普通二维码内容'), isNull);
    });

    test('空串返回 null', () {
      expect(parsePairUrl(''), isNull);
    });

    test('前缀大小写敏感（现状记录）', () {
      expect(parsePairUrl('Talkroom://pair?host=a&port=1&code=2'), isNull);
    });
  });

  group('parsePairUrl URL 编码', () {
    test('百分号编码的中文 host 被解码', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=%E4%B8%AD%E6%96%87&port=8787&code=123456',
      );
      expect(parsed, isNotNull);
      expect(parsed!['host'], '中文');
    });

    test('编码空格保留在值内部（不被 trim 成空）', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=192.168.1.100&port=8787&code=12%2034',
      );
      expect(parsed, isNotNull);
      expect(parsed!['code'], '12 34');
    });
  });

  group('parsePairUrl 首尾空格', () {
    test('百分号编码的首尾空格被 trim', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=%20192.168.1.100%20&port=%208787%20&code=%20123456%20',
      );
      expect(parsed, {
        'host': '192.168.1.100',
        'port': '8787',
        'code': '123456',
      });
    });

    test('裸空格版本同样被 trim', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host= 192.168.1.100 &port=8787&code=123456',
      );
      expect(parsed, isNotNull);
      expect(parsed!['host'], '192.168.1.100');
    });
  });

  group('parsePairUrl 端口非数字', () {
    test('非数字端口仍通过结构校验（交由表单层拦截）', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=192.168.1.100&port=abc&code=123456',
      );
      expect(parsed, isNotNull);
      expect(parsed!['port'], 'abc');
      // 连接配置页提交时用 int.tryParse 判空拦截，此处确保持续为 null。
      expect(int.tryParse(parsed['port']!), isNull);
    });

    test('端口越界数值不改写（不做范围校验）', () {
      final parsed = parsePairUrl(
        'talkroom://pair?host=192.168.1.100&port=99999&code=123456',
      );
      expect(parsed, isNotNull);
      expect(parsed!['port'], '99999');
    });
  });
}
