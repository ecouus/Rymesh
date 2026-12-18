import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/client.dart';

class AppState extends ChangeNotifier {
  RymeshApi? api;
  String baseUrl = 'http://127.0.0.1:8899';
  String node = 'local';
  ThemeMode themeMode = ThemeMode.system;
  Future<void> setThemeMode(ThemeMode value) async {
    themeMode = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('theme_mode', value.name);
  }

  Future<void> setLanguage(String value) async {
    final client = api!;
    await client.updateSettings({'language': value}, hub: true);
    await client.authenticate();
    notifyListeners();
  }

  Locale? get locale => switch (api?.language) {
    'en' => const Locale('en'),
    'zh' => const Locale('zh'),
    _ => null,
  };

  Future<bool> restore() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString('console_url') ?? baseUrl;
    final cookie = prefs.getString('session_cookie');
    final candidate = RymeshApi(baseUrl, cookie: cookie);
    if (!await candidate.authenticate()) {
      return false;
    }
    api = candidate;
    node = prefs.getString('node') ?? 'local';
    notifyListeners();
    return true;
  }

  Future<void> connect(String url, String? ticket) async {
    baseUrl = url;
    final candidate = RymeshApi(url);
    if (ticket != null && ticket.isNotEmpty) {
      await candidate.loginWithTicket(ticket);
    } else if (!await candidate.authenticate()) {
      throw StateError('Unauthenticated');
    }
    api = candidate;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('console_url', url);
    themeMode =
        ThemeMode.values
            .where((m) => m.name == prefs.getString('theme_mode'))
            .firstOrNull ??
        ThemeMode.system;
    await prefs.setString('session_cookie', candidate.sessionCookie ?? '');
    notifyListeners();
  }
}
