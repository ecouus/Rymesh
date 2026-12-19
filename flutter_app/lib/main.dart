import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_ui/material_ui.dart' as material;
import 'package:flutter/services.dart';

import 'state/app_state.dart';
import 'ui/screens/chat_screen.dart';
import 'ui/screens/connect_screen.dart';
import 'ui/screens/home_screen.dart';
import 'ui/theme.dart';
import 'ui/strings.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  if (defaultTargetPlatform == TargetPlatform.android) {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }
  runApp(const RymeshApp());
}

class RymeshApp extends StatefulWidget {
  const RymeshApp({super.key});
  @override
  State<RymeshApp> createState() => _RymeshAppState();
}

class _RymeshAppState extends State<RymeshApp> {
  final state = AppState();
  final navigator = GlobalKey<NavigatorState>();
  static const _console = MethodChannel('dev.rymesh.app/console');
  bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  bool get _useEmbeddedConsole =>
      _android && !const bool.fromEnvironment('RYMESH_EXTERNAL_CONSOLE');
  static const _testUrl = String.fromEnvironment('RYMESH_TEST_URL');
  static const _testTicket = String.fromEnvironment('RYMESH_TEST_TICKET');
  int _openVersion = 0;
  bool _connecting = true;
  String? _startupError;

  @override
  void initState() {
    super.initState();
    if (_android) {
      _console.setMethodCallHandler((call) async {
        if (call.method == 'notificationOpened') await _openNotification();
      });
    }
    if (_useEmbeddedConsole) {
      _startEmbeddedConsole();
    } else if (_testUrl.isNotEmpty && _testTicket.isNotEmpty) {
      state.baseUrl = _testUrl;
      state
          .connect(_testUrl, _testTicket)
          .then((_) async {
            if (_android && state.api != null && state.keepAliveService) {
              try {
                await _console.invokeMethod<void>('watchApprovals', {
                  'origin': state.baseUrl,
                  'cookie': state.api!.sessionCookie,
                });
              } catch (_) {
                // Optional in widget tests without Android platform channel.
              }
            }
            if (mounted) {
              setState(() => _connecting = false);
              if (_android && state.api != null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted) _openNotification();
                });
              }
            }
          })
          .catchError((Object error) {
            if (mounted) {
              setState(() {
                _startupError = error.toString();
                _connecting = false;
              });
            }
          });
    } else {
      _connecting = false;
    }
  }

  Future<void> _startEmbeddedConsole() async {
    try {
      final url = await _console.invokeMethod<String>('startConsole');
      final login = Uri.parse(url!);
      await state.connect(login.origin, login.queryParameters['t']);
      if (state.keepAliveService) {
        await _console.invokeMethod<void>('watchApprovals', {
          'cookie': state.api!.sessionCookie,
        });
      } else {
        await _console.invokeMethod<void>('stopApprovals');
      }
    } catch (error) {
      _startupError = error.toString();
      // The manual connection screen remains available for debug and desktop.
    } finally {
      if (mounted) {
        setState(() => _connecting = false);
        if (_useEmbeddedConsole && state.api != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _openNotification();
          });
        }
      }
    }
  }

  Future<void> _openNotification() async {
    final api = state.api;
    if (_connecting || api == null) return;
    final target = await _console.invokeListMethod<String>('takeNotification');
    if (!mounted || target == null || target.length != 2) return;
    final node = target[0];
    final version = ++_openVersion;
    try {
      final detail = await api.sessionDetail(target[1], node: node);
      if (!mounted || version != _openVersion) return;
      final session = detail.session;
      final boot = await api.bootstrap(node: node);
      if (!mounted || version != _openVersion) return;
      navigator.currentState?.pushAndRemoveUntil(
        MaterialPageRoute<void>(
          builder: (_) => ChatScreen(
            api: api,
            session: session,
            node: node,
            profile: boot.defaultProfile(session.agent),
            agentLabel: boot.agents
                .where((agent) => agent.name == session.agent)
                .firstOrNull
                ?.label,
          ),
        ),
        (route) => route.isFirst,
      );
    } catch (error) {
      final context = navigator.currentContext;
      if (mounted &&
          version == _openVersion &&
          context != null &&
          context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${S.of(context, 'error')}: $error')),
        );
      }
    }
  }

  @override
  void dispose() {
    if (_android) _console.setMethodCallHandler(null);
    state.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: state,
    builder: (context, _) => MaterialApp(
      title: 'Rymesh',
      navigatorKey: navigator,
      theme: RymeshTheme.light,
      darkTheme: RymeshTheme.dark,
      themeMode: state.themeMode,
      locale: state.locale,
      supportedLocales: const [Locale('en'), Locale('zh')],
      localizationsDelegates: material.GlobalMaterialLocalizations.delegates,
      home: state.api != null
          ? PopScope(
              canPop: !_android,
              onPopInvokedWithResult: (didPop, _) {
                if (!didPop && _android) {
                  _console.invokeMethod<void>('background');
                }
              },
              child: HomeScreen(state: state),
            )
          : _connecting
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : kDebugMode
          ? ConnectScreen(state: state, startupError: _startupError)
          : Scaffold(
              body: SafeArea(child: Center(child: Text(_startupError ?? ''))),
            ),
    ),
  );
}
