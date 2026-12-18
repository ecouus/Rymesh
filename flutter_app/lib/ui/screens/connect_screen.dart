import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../state/app_state.dart';
import '../strings.dart';
import 'home_screen.dart';

class ConnectScreen extends StatefulWidget {
  const ConnectScreen({super.key, required this.state, this.startupError});
  final AppState state;
  final String? startupError;
  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends State<ConnectScreen> {
  final url = TextEditingController(), ticket = TextEditingController();
  bool busy = false, triedRestore = false;
  String? error;
  @override
  void initState() {
    super.initState();
    error = widget.startupError;
    url.text = widget.state.baseUrl;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var restored = false;
      try {
        restored = await widget.state.restore();
      } catch (_) {
        // A saved console can be unavailable. Leave manual connection usable.
      }
      if (!mounted) return;
      if (restored) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => HomeScreen(state: widget.state)),
        );
      }
      setState(() => triedRestore = true);
    });
  }

  Future<void> connect() async {
    setState(() => busy = true);
    try {
      await widget.state.connect(url.text.trim(), ticket.text.trim());
      if (mounted) {
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(builder: (_) => HomeScreen(state: widget.state)),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is HttpException && e.message == 'Login expired'
              ? S.of(context, 'loginExpired')
              : e.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                S.of(c, 'connectTitle'),
                style: Theme.of(c).textTheme.titleLarge,
              ),
              const SizedBox(height: 24),
              TextField(
                controller: url,
                decoration: InputDecoration(labelText: S.of(c, 'url')),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('ticket-field'),
                controller: ticket,
                decoration: InputDecoration(labelText: S.of(c, 'ticket')),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    error!,
                    style: TextStyle(color: Theme.of(c).colorScheme.error),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: busy ? null : connect,
                child: Text(busy ? S.of(c, 'connecting') : S.of(c, 'connect')),
              ),
              if (!triedRestore)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(child: CircularProgressIndicator()),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
