import 'package:flutter_test/flutter_test.dart';
import 'package:xunke_client/settings.dart';

void main() {
  group('服务器地址规范化', () {
    test('缺协议头时补 https', () {
      expect(AppSettings.normalize('192.168.1.10:8443'), 'https://192.168.1.10:8443');
    });

    test('保留已声明的 http（内网调试）', () {
      expect(AppSettings.normalize('http://10.0.0.2:8080'), 'http://10.0.0.2:8080');
    });

    test('去掉尾部斜杠', () {
      expect(AppSettings.normalize('https://bff.example.com:8443/'), 'https://bff.example.com:8443');
    });

    test('去掉首尾空格', () {
      expect(AppSettings.normalize('  https://a.com:8443  '), 'https://a.com:8443');
    });

    test('空串保持空', () {
      expect(AppSettings.normalize('   '), '');
    });
  });
}
