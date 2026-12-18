// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rymesh_app/ui/widgets/home_hero.dart';

void main() {
  testWidgets('hero is decorative and hidden in short viewports', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(800, 700));
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: HomeHero())),
    );
    expect(find.text('Rymesh'), findsOneWidget);
    expect(tester.getSemantics(find.text('Rymesh')).label, '');
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(size: Size(800, 500)),
          child: Scaffold(body: HomeHero()),
        ),
      ),
    );
    expect(find.text('Rymesh'), findsNothing);
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(800, 500),
            viewInsets: EdgeInsets.only(bottom: 300),
          ),
          child: Scaffold(body: HomeHero()),
        ),
      ),
    );
    expect(find.text('Rymesh'), findsNothing);
    await tester.binding.setSurfaceSize(null);
  });
}
