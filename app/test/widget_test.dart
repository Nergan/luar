import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luar/format.dart';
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

  test('an unset name becomes two words, and User#123 is replaced', () {
    expect(guestName(0), 'Amber Badger');
    expect(guestName(1), 'Brisk Badger');
    expect(guestName(20), 'Amber Brook');
    expect(guestName(0), isNot(contains('#')));
    final names = {for (var i = 0; i < 200; i++) guestName(i)};
    expect(names.length, greaterThan(100));
    for (final name in names) {
      expect(RegExp(r'^[A-Z][a-z]+ [A-Z][a-z]+$').hasMatch(name), isTrue);
    }
    expect(needsGuestName(''), isTrue);
    expect(needsGuestName('User#123'), isTrue);
    expect(needsGuestName('Quiet Heron'), isFalse);
  });

  testWidgets('a 16:9 camera covers the empty band on a taller screen', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 180,
            height: 400,
            child: FrameCover(aspect: 9 / 16, child: ColoredBox(key: Key('frame'), color: lime)),
          ),
        ),
      ),
    );
    final painted = tester.getRect(find.byKey(const Key('frame')));
    final screen = tester.getRect(find.byType(FrameCover));
    expect(painted.left, lessThanOrEqualTo(screen.left + 0.1));
    expect(painted.top, lessThanOrEqualTo(screen.top + 0.1));
    expect(painted.right, greaterThanOrEqualTo(screen.right - 0.1));
    expect(painted.bottom, greaterThanOrEqualTo(screen.bottom - 0.1));
    expect(tester.takeException(), isNull);
  });

  test('the slider leaves a reserve and matches the camera hold', () {
    expect(meetingCeiling(0), 25 * 1024 * 1024);
    expect(meetingCeiling(200 * 1024), 0);
    expect(meetingCeiling(25 * 1024 * 1024), 20 * 1024 * 1024);
    expect(meetingSeconds(256 * 1024), 271);
    expect(meetingSeconds(5 * 1024 * 1024), 4162);
    expect(padTicks(25 * 1024 * 1024), contains(1024 * 1024));
    expect(padTicks(512 * 1024), [256 * 1024, 512 * 1024]);
  });

  testWidgets('a download fills from the left and keeps both colors', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: DownloadFill(label: 'Downloading 40%', progress: 0.4)),
      ),
    );
    expect(find.text('Downloading 40%'), findsNWidgets(2));
    final styles = tester.widgetList<Text>(find.text('Downloading 40%')).map((text) => text.style?.color).toList();
    expect(styles, containsAll([lime, ink]));
    final fill = tester.getSize(find.byKey(const Key('download-fill')));
    final button = tester.getSize(find.byType(DownloadFill));
    expect(fill.height, button.height);
    expect(fill.width, button.width);
    final clip = tester.renderObject<RenderClipRect>(find.byType(ClipRect));
    final visible = clip.clipper!.getClip(clip.size);
    expect(visible.height, clip.size.height);
    expect(visible.width, closeTo(clip.size.width * 0.4, 1));
    expect(tester.takeException(), isNull);
  });
}

BoxDecoration _decoration(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(find.descendant(of: find.byType(OnlineDot), matching: find.byType(DecoratedBox)));
  return box.decoration as BoxDecoration;
}
