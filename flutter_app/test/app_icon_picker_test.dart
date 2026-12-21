import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:rymesh_app/ui/theme.dart';
import 'package:rymesh_app/ui/widgets/app_icon_picker.dart';

double _width(WidgetTester tester, String name) =>
    ((tester.widget<Container>(find.byKey(Key('app-icon-$name-frame'))))
                .decoration!
            as BoxDecoration)
        .border!
        .top
        .width;

Future<List<MethodCall>> _pump(
  WidgetTester tester,
  MethodChannel channel,
  String initial,
) async {
  var current = initial;
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
    call,
  ) async {
    calls.add(call);
    if (call.method == 'setAppIcon') {
      current = (call.arguments as Map)['name'] as String;
    }
    return current;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: RymeshTheme.light,
      home: Scaffold(body: AppIconPicker(channel: channel)),
    ),
  );
  await tester.pumpAndSettle();
  return calls;
}

void main() {
  testWidgets('app icon row switches the launcher icon', (tester) async {
    final calls = await _pump(tester, const MethodChannel('test/icon1'), 'white');
    expect(find.text('App icon'), findsOneWidget);
    expect(find.textContaining('launcher may take'), findsOneWidget);
    expect(calls.single.method, 'getAppIcon');
    expect(_width(tester, 'white'), 2.5);
    expect(_width(tester, 'black'), 1);

    await tester.tap(find.byKey(const Key('app-icon-black')));
    await tester.pumpAndSettle();
    expect(calls.last.method, 'setAppIcon');
    expect(calls.last.arguments, {'name': 'black'});
    expect(_width(tester, 'black'), 2.5);
    expect(_width(tester, 'white'), 1);

    final count = calls.length;
    await tester.tap(find.byKey(const Key('app-icon-black')));
    await tester.pumpAndSettle();
    expect(calls.length, count);
  });

  testWidgets('starts on black when the launcher already uses it', (
    tester,
  ) async {
    await _pump(tester, const MethodChannel('test/icon2'), 'black');
    expect(_width(tester, 'black'), 2.5);
    expect(_width(tester, 'white'), 1);
  });
}
