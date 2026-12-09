import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 已保存的账户。
class SavedAccount {
  SavedAccount({required this.loginNo, required this.password, this.name});

  final String loginNo;
  final String password;
  final String? name;

  Map<String, dynamic> toJson() => {'loginNo': loginNo, 'password': _mask(password), 'name': name};

  static SavedAccount fromJson(Map<String, dynamic> j) => SavedAccount(
        loginNo: j['loginNo'] as String? ?? '',
        password: _unmask(j['password'] as String? ?? ''),
        name: j['name'] as String?,
      );

  /// 简单混淆（不是加密）：避免密码以明文躺在 SharedPreferences 里被随手看到。
  /// 真要防提取需上系统钥匙串（iOS Keychain / Android Keystore）。
  static String _mask(String s) {
    final bytes = utf8.encode(s);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] ^= (0x5A + i % 7) & 0xFF;
    }
    return base64Encode(bytes);
  }

  static String _unmask(String s) {
    try {
      final bytes = base64Decode(s);
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] ^= (0x5A + i % 7) & 0xFF;
      }
      return utf8.decode(bytes);
    } catch (_) {
      return '';
    }
  }
}

/// 账户记忆与切换。
class AccountStore {
  static const _kAccounts = 'saved_accounts';
  static const _kRemember = 'remember_password';

  static Future<bool> rememberEnabled() async {
    final p = await SharedPreferences.getInstance();
    return p.getBool(_kRemember) ?? true;
  }

  static Future<void> setRemember(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_kRemember, v);
    if (!v) await clear();
  }

  static Future<List<SavedAccount>> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getStringList(_kAccounts) ?? const [];
    final out = <SavedAccount>[];
    for (final s in raw) {
      try {
        out.add(SavedAccount.fromJson(jsonDecode(s) as Map<String, dynamic>));
      } catch (_) {
        // 忽略损坏条目
      }
    }
    return out;
  }

  static Future<void> save(SavedAccount acc) async {
    final list = await load();
    list.removeWhere((a) => a.loginNo == acc.loginNo);
    list.insert(0, acc);
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_kAccounts, list.map((a) => jsonEncode(a.toJson())).toList());
  }

  static Future<void> remove(String loginNo) async {
    final list = await load();
    list.removeWhere((a) => a.loginNo == loginNo);
    final p = await SharedPreferences.getInstance();
    await p.setStringList(_kAccounts, list.map((a) => jsonEncode(a.toJson())).toList());
  }

  static Future<void> clear() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_kAccounts);
  }
}
