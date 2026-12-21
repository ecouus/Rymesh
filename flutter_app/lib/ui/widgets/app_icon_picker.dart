import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../strings.dart';

const _console = MethodChannel('dev.rymesh.app/console');

/// Settings row that switches the launcher icon between the white (default)
/// and black variants. The native side enables one activity-alias and disables
/// the other.
class AppIconPicker extends StatefulWidget {
  const AppIconPicker({super.key, this.channel = _console});
  final MethodChannel channel;
  @override
  State<AppIconPicker> createState() => _AppIconPickerState();
}

class _AppIconPickerState extends State<AppIconPicker> {
  String _current = 'white';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final name = await widget.channel.invokeMethod<String>('getAppIcon');
      if (mounted && (name == 'white' || name == 'black')) {
        setState(() => _current = name!);
      }
    } on PlatformException {
      // keep the default
    } on MissingPluginException {
      // not running on Android
    }
  }

  Future<void> _pick(String name) async {
    if (_busy || name == _current) return;
    setState(() => _busy = true);
    try {
      await widget.channel.invokeMethod<String>('setAppIcon', {'name': name});
      if (mounted) setState(() => _current = name);
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? e.code)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _option(String name, String label) {
    final colors = Theme.of(context).colorScheme;
    final selected = _current == name;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: Key('app-icon-$name'),
        borderRadius: BorderRadius.circular(18),
        onTap: () => _pick(name),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                key: Key('app-icon-$name-frame'),
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: selected ? colors.primary : colors.outlineVariant,
                    width: selected ? 2.5 : 1,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: Image.asset(
                    'assets/icons/app_icon_$name.png',
                    width: 56,
                    height: 56,
                    errorBuilder: (_, _, _) => SizedBox(
                      width: 56,
                      height: 56,
                      child: ColoredBox(
                        color: name == 'black'
                            ? const Color(0xFF000000)
                            : const Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: selected ? colors.primary : null,
                  fontWeight: selected ? FontWeight.w600 : null,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    String t(String key) => S.of(context, key);
    final theme = Theme.of(context);
    return Padding(
      key: const Key('app-icon-row'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(t('appIcon'), style: theme.textTheme.titleMedium),
          const SizedBox(height: 2),
          Text(
            t('appIconHint'),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _option('white', t('appIconWhite')),
              const SizedBox(width: 8),
              _option('black', t('appIconBlack')),
            ],
          ),
        ],
      ),
    );
  }
}

/// The app's own icon at [size], in the variant currently chosen for the
/// launcher (white until the native side says otherwise).
class CurrentAppIcon extends StatefulWidget {
  const CurrentAppIcon({super.key, this.size = 52, this.channel = _console});
  final double size;
  final MethodChannel channel;
  @override
  State<CurrentAppIcon> createState() => _CurrentAppIconState();
}

class _CurrentAppIconState extends State<CurrentAppIcon> {
  String _name = 'white';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final name = await widget.channel.invokeMethod<String>('getAppIcon');
      if (mounted && (name == 'white' || name == 'black')) {
        setState(() => _name = name!);
      }
    } on PlatformException {
      // keep white
    } on MissingPluginException {
      // not running on Android
    }
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(widget.size * 0.27),
    child: Image.asset(
      'assets/icons/app_icon_$_name.png',
      width: widget.size,
      height: widget.size,
      errorBuilder: (_, _, _) => SizedBox(
        width: widget.size,
        height: widget.size,
        child: ColoredBox(
          color: _name == 'black'
              ? const Color(0xFF000000)
              : const Color(0xFFFFFFFF),
        ),
      ),
    ),
  );
}
