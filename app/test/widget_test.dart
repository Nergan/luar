import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luar/pages/how.dart';
import 'package:luar/theme.dart';

void main() {
  testWidgets('the explanation names the pad and the mailbox', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: luarTheme(), home: const HowPage()));
    expect(find.text('Two phones, one pad'), findsOneWidget);
    expect(find.textContaining('sealed blob'), findsOneWidget);
  });
}
