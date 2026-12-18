import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:rymesh_app/main.dart';
import 'package:rymesh_app/ui/screens/home_screen.dart';
import 'package:rymesh_app/ui/screens/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'phase4_real_test.dart' as phase4;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('RYMESH_TEST_URL');
  const ticket = String.fromEnvironment('RYMESH_TEST_TICKET');
  testWidgets('phase 5 opens real console settings and device controls', (
    tester,
  ) async {
    expect(url, 'http://127.0.0.1:18899');
    expect(const bool.fromEnvironment('RYMESH_EXTERNAL_CONSOLE'), isTrue);
    expect(ticket, isNotEmpty);
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(const RymeshApp());
    final settings = find.byKey(const Key('home-settings-button'));
    await phase4.waitStep(
      tester,
      'phase5-home',
      () => settings.evaluate().isNotEmpty,
    );
    await phase4.capture(tester, 'phase5-home-ready');
    final home = find.byType(HomeScreen);
    final state = tester.widget<HomeScreen>(home).state;
    final api = state.api!;
    final navigator = Navigator.of(tester.element(home));
    String? id;
    Object? qrFailure;
    navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          state: state,
          scanQrCode: (code) async {
            try {
              final export = await api
                  .exportVault([id!], code: code)
                  .timeout(const Duration(seconds: 30));
              final picture = await vg.loadPicture(
                SvgStringLoader(export['qr_svg'] as String),
                null,
              );
              final temp = await Directory.systemTemp.createTemp('phase5-qr');
              final scanner = MobileScannerController();
              final recorder = ui.PictureRecorder();
              ui.Canvas(recorder)
                ..scale(8)
                ..drawPicture(picture.picture);
              final scaled = recorder.endRecording();
              final image = await scaled.toImage(
                picture.size.width.ceil() * 8,
                picture.size.height.ceil() * 8,
              );
              scaled.dispose();
              try {
                final data = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                final png = await File('${temp.path}/export.png')
                    .writeAsBytes(data!.buffer.asUint8List());
                final capture = await scanner.analyzeImage(
                  png.path,
                  formats: [BarcodeFormat.qrCode],
                );
                final qr = capture?.barcodes.single.rawValue;
                if (qr == null || !qr.startsWith('RYMESH1:')) {
                  throw StateError(
                    'Exported PNG did not decode as a Rymesh QR code',
                  );
                }
                return qr;
              } finally {
                image.dispose();
                picture.picture.dispose();
                await scanner.dispose();
                await temp.delete(recursive: true);
              }
            } catch (error) {
              qrFailure = error;
              rethrow;
            }
          },
        ),
      ),
    );
    Future<void> category(String id) async {
      final row = find.byKey(Key('settings-category-$id'));
      await phase4.waitStep(
        tester,
        'phase5-category-$id',
        () => row.evaluate().isNotEmpty,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    await category('devices');
    final add = find.widgetWithIcon(FilledButton, Icons.add);
    await phase4.waitStep(
      tester,
      'phase5-settings',
      () => add.evaluate().isNotEmpty,
    );
    await phase4.capture(tester, 'phase5-settings');
    await tester.tap(add);
    await phase4.waitStep(
      tester,
      'phase5-device',
      () => find.byType(AlertDialog).evaluate().isNotEmpty,
    );
    await phase4.capture(tester, 'phase5-device');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    final response = await api
        .createDevice({
          'name': 'Phase 5 emulator fixture',
          'ssh_host': 'phase5-fixture.invalid',
          'ssh_port': 1,
          'ssh_user': 'fixture',
          'use_agent': true,
        })
        .timeout(const Duration(seconds: 30));
    final fixtureId = response['device']['id'] as String;
    id = fixtureId;
    try {
      await tester.tap(find.widgetWithIcon(IconButton, Icons.refresh));
      await phase4.waitStep(
        tester,
        'phase5-fixture',
        () => find.text('Phase 5 emulator fixture').evaluate().isNotEmpty,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await category('migration');
      final qrButton = find.widgetWithText(OutlinedButton, 'Show QR code');
      await tester.scrollUntilVisible(
        qrButton,
        180,
        maxScrolls: 20,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(qrButton);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '2345-6789-ABCD-EFGH');
      await tester.tap(find.text('Save'));
      await phase4.waitStep(
        tester,
        'phase5-qr-export',
        () => find.byType(SvgPicture).evaluate().isNotEmpty,
      );
      await phase4.capture(tester, 'phase5-qr-export');
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      final scan = find.widgetWithText(OutlinedButton, 'Scan QR code');
      await tester.scrollUntilVisible(
        scan,
        150,
        maxScrolls: 20,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(scan);
      await phase4.waitStep(
        tester,
        'phase5-pairing-code',
        () => find.text('16-character pairing code').evaluate().isNotEmpty,
      );
      await phase4.capture(tester, 'phase5-pairing-code');
      await tester.tap(find.widgetWithText(FilledButton, 'Scan QR code'));
      final success = find.textContaining('Imported 1 device');
      await phase4.waitStep(
        tester,
        'phase5-qr-import',
        () =>
            success.evaluate().isNotEmpty ||
            qrFailure != null ||
            find.byType(SnackBar).evaluate().isNotEmpty,
      );
      if (qrFailure != null || success.evaluate().isEmpty) {
        await phase4.capture(tester, 'phase5-debug-qr-import');
        fail(
          'QR import failed: ${qrFailure ?? tester.widget<SnackBar>(find.byType(SnackBar)).content}',
        );
      }
      await phase4.capture(tester, 'phase5-qr-import');
      ScaffoldMessenger.of(
        tester.element(find.byType(SettingsScreen, skipOffstage: false)),
      ).hideCurrentSnackBar();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await category('about');
      final runtime = find.text('Runtime information');
      await tester.scrollUntilVisible(
        runtime,
        250,
        maxScrolls: 25,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(runtime);
      expect(runtime.hitTestable(), findsOneWidget);
      await tester.tap(runtime);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('PID'),
        150,
        maxScrolls: 10,
        scrollable: find.byType(Scrollable).first,
      );
      await phase4.capture(tester, 'phase5-runtime');
    } finally {
      await api.deleteDevice(fixtureId).timeout(const Duration(seconds: 30));
    }
  }, skip: url.isEmpty);
}
