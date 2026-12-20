import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/client.dart';

class AppState extends ChangeNotifier {
  static const _console = MethodChannel('dev.rymesh.app/console');
  RymeshApi? api;
  String baseUrl = 'http://127.0.0.1:8899';
  String node = 'local';
  void setNode(String value) {
    if (node == value) return;
    node = value;
    notifyListeners();
  }

  ThemeMode themeMode = ThemeMode.system;
  bool keepAliveService = false;

  Future<void> setKeepAliveService(bool enabled) async {
    keepAliveService = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('keep_alive_service', enabled);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        if (enabled && api != null) {
          await _console.invokeMethod<void>('watchApprovals', {
            'origin': baseUrl,
            'cookie': api!.sessionCookie,
          });
        } else {
          await _console.invokeMethod<void>('stopApprovals');
        }
      } catch (_) {
        // Optional in tests or non-Android hosts.
      }
    }
  }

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
    keepAliveService = prefs.getBool('keep_alive_service') ?? false;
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
    keepAliveService = prefs.getBool('keep_alive_service') ?? false;
    await prefs.setString('session_cookie', candidate.sessionCookie ?? '');
    notifyListeners();
  }
}
