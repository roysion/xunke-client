import 'app_state.dart';

/// 推流状态共享缓存：同一所学校 30 分钟内只探测一次，
/// 教室列表、切换教室弹窗、在播列表都复用它。
class RoomHealthCache {
  RoomHealthCache._();

  static const _ttl = Duration(minutes: 30);
  static final Map<String, Map<String, bool>> _bySchool = {};
  static final Map<String, DateTime> _at = {};
  static final Map<String, String?> _authError = {};

  static bool has(String schoolId) => _at.containsKey(schoolId);

  static DateTime? updatedAt(String schoolId) => _at[schoolId];

  static Map<String, bool> get(String schoolId) => _bySchool[schoolId] ?? const {};

  static String? authError(String schoolId) => _authError[schoolId];

  static bool isFresh(String schoolId) {
    final at = _at[schoolId];
    return at != null && DateTime.now().difference(at) < _ttl;
  }

  /// 取数据；未命中或过期时才请求服务端。
  static Future<Map<String, bool>> ensure(String schoolId, {bool force = false}) async {
    if (!force && isFresh(schoolId)) return get(schoolId);
    final h = await AppState.api.roomHealth(schoolId, refresh: force);
    final list = ((h['rooms'] as List?) ?? const []);
    final map = <String, bool>{
      for (final r in list) ((r as Map)['id']?.toString() ?? ''): r['streamOk'] == true,
    };
    _bySchool[schoolId] = map;
    _authError[schoolId] = h['authError']?.toString();
    _at[schoolId] = DateTime.now();
    return map;
  }

  static void clear([String? schoolId]) {
    if (schoolId == null) {
      _bySchool.clear();
      _at.clear();
      _authError.clear();
    } else {
      _bySchool.remove(schoolId);
      _at.remove(schoolId);
      _authError.remove(schoolId);
    }
  }
}
