import 'package:flutter/services.dart';

/// Compares dotted release versions ("1.0.10" > "1.0.9"); unparsable parts
/// count as 0.
int compareVersions(String a, String b) {
  final pa = a.split('.'), pb = b.split('.');
  for (var i = 0; i < 3; i++) {
    final x = i < pa.length ? int.tryParse(pa[i]) ?? 0 : 0;
    final y = i < pb.length ? int.tryParse(pb[i]) ?? 0 : 0;
    if (x != y) return x < y ? -1 : 1;
  }
  return 0;
}

/// True when [latest] is a release newer than [current].
bool upgradeAvailable(String? latest, String? current) =>
    latest != null &&
    latest.isNotEmpty &&
    current != null &&
    current.isNotEmpty &&
    compareVersions(latest, current) > 0;

const _console = MethodChannel('dev.rymesh.app/console');

/// Hands a downloaded APK to Android's package installer. Returns `started`,
/// or `needs_permission` after opening the "install unknown apps" setting for
/// Rymesh (the user allows it once and taps again).
Future<String> installApk(String path) async =>
    await _console.invokeMethod<String>('installApk', {'path': path}) ??
    'started';
