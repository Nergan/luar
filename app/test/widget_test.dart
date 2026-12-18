import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luar/online_dot.dart';
import 'package:luar/pages/how.dart';
import 'package:luar/theme.dart';
import 'package:luar/widgets.dart';

void main() {
  testWidgets('the explanation names the pad and the mailbox', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: luarTheme(), home: const HowPage()));
    expect(find.text('Two phones, one pad'), findsOneWidget);
    expect(find.text('Shows'), findsOneWidget);
    expect(find.text('Reads'), findsOneWidget);
    await tester.scrollUntilVisible(find.textContaining('no more than a week apart'), 400);
    expect(find.textContaining('no more than a week apart'), findsOneWidget);
    expect(find.textContaining('sealed blob'), findsWidgets);
    expect(find.text('7 days'), findsWidgets);
  });

  testWidgets('the dot glows when the mailbox answers and is a ring when it does not', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: OnlineDot(online: true))));
    await tester.pump(const Duration(milliseconds: 1600));
    final live = _decoration(tester);
    expect(tester.getSize(find.byType(OnlineDot)), const Size(10, 10));
    expect(live.shape, BoxShape.circle);
    expect(live.color, lime);
    expect(live.border, isNull);
    expect(live.boxShadow, isNotNull);
    expect(live.boxShadow!.single.blurRadius, 8);
    expect(live.boxShadow!.single.spreadRadius, 0);
    expect(live.boxShadow!.single.color, lime);

    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: OnlineDot(online: false))));
    await tester.pump();
    final dead = _decoration(tester);
    expect(tester.getSize(find.byType(OnlineDot)), const Size(10, 10));
    expect(dead.shape, BoxShape.circle);
    expect(dead.color, const Color(0x00000000));
    expect(dead.boxShadow, isEmpty);
    expect(dead.border!.top.width, 1);
    expect(dead.border!.top.color, lime);
  });

  testWidgets('a code paints without throwing', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 190,
            height: 190,
            child: QrView(modules: [1, 0, 1, 0, 1, 0, 1, 0, 1], width: 3),
          ),
        ),
      ),
    );
    expect(find.byType(QrView), findsOneWidget);
    final code = tester.widget<QrView>(find.byType(QrView));
    expect(code.light, lime);
    expect(code.dark, ink);
    expect(tester.takeException(), isNull);
  });
}

BoxDecoration _decoration(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(find.descendant(of: find.byType(OnlineDot), matching: find.byType(DecoratedBox)));
  return box.decoration as BoxDecoration;
}
