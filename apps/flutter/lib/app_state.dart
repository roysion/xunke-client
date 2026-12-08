import 'api_client.dart';

/// BFF 地址：编译期注入，避免写死。
///   flutter run --dart-define=BFF_BASE=https://10.0.0.2:8443
const String kBffBase = String.fromEnvironment(
  'BFF_BASE',
  defaultValue: 'https://127.0.0.1:8443',
);

/// 全局客户端（简化版；正式版换 Riverpod/Provider 注入）。
final ApiClient api = ApiClient(baseUrl: kBffBase);
