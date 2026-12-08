import 'package:flutter_test/flutter_test.dart';

import 'package:xunke_client/main.dart';

void main() {
  testWidgets('登录页可渲染', (tester) async {
    await tester.pumpWidget(const XunkeApp());
    expect(find.text('在线巡课'), findsOneWidget);
    expect(find.text('登录'), findsOneWidget);
  });
}
