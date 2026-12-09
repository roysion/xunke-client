import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xunke_client/app_state.dart';
import 'package:xunke_client/main.dart';

void main() {
  setUpAll(() async {
    // 已配置服务器地址 → 启动后直接进登录页
    SharedPreferences.setMockInitialValues({
      'bff_base_url': 'https://bff.test:8443',
      'bff_allow_insecure_tls': true,
    });
    await AppState.init();
  });

  testWidgets('已配置时进入登录页', (tester) async {
    await tester.pumpWidget(const XunkeApp());
    await tester.pumpAndSettle();
    expect(find.text('在线巡课'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
    // 登录页应显示当前服务器，便于用户确认连的是哪台
    expect(find.textContaining('bff.test:8443'), findsOneWidget);
  });

  testWidgets('未配置时进入连接设置页', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await AppState.init();
    await tester.pumpWidget(const XunkeApp());
    await tester.pumpAndSettle();
    expect(find.text('连接设置'), findsOneWidget);
  });
}
