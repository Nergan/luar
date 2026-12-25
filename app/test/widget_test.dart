import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:luar/album.dart';
import 'package:luar/format.dart';
import 'package:luar/online_dot.dart';
import 'package:luar/pages/chat.dart';
import 'package:luar/pages/how.dart';
import 'package:luar/theme.dart';
import 'package:luar/widgets.dart';

void main() {
  testWidgets('the explanation names the pad and the mailbox', (tester) async {
    await tester.pumpWidget(MaterialApp(theme: luarTheme(), home: const HowPage()));
    expect(find.text('two phones, one pad'), findsOneWidget);
    expect(find.text('asks'), findsOneWidget);
    expect(find.text('accepts'), findsOneWidget);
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

  testWidgets('a wait mark keeps its size while it moves', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            LuarMotion(kind: LuarMotionKind.seek, size: 96, label: 'Looking for another Luar nearby'),
            Text('Ada'),
          ],
        ),
      ),
    ));
    expect(find.text('Looking for another Luar nearby'), findsNothing);
    expect(find.byType(LuarMotion), findsOneWidget);
    final mark = tester.getSize(find.byType(LuarMotion));
    final caption = tester.getTopLeft(find.text('Ada'));
    expect(mark, const Size(96, 96));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getSize(find.byType(LuarMotion)), mark);
    expect(tester.getTopLeft(find.text('Ada')), caption);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a note is a rounded rectangle with the corners left empty', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const size = Size(180, 72);
    final path = chatBalloonPath(size);
    expect(path.contains(const Offset(90, 30)), isTrue);
    expect(path.contains(const Offset(20, 36)), isTrue);
    expect(path.contains(const Offset(160, 36)), isTrue);
    expect(path.contains(const Offset(4, 4)), isFalse);
    expect(path.contains(const Offset(176, 4)), isFalse);
    expect(path.contains(const Offset(4, 69)), isFalse);
    expect(path.contains(const Offset(176, 69)), isFalse);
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
    expect(guestName(0), 'amber badger');
    expect(guestName(1), 'brisk badger');
    expect(guestName(20), 'amber brook');
    expect(guestName(0), isNot(contains('#')));
    final names = {for (var i = 0; i < 200; i++) guestName(i)};
    expect(names.length, greaterThan(100));
    for (final name in names) {
      expect(RegExp(r'^[a-z]+ [a-z]+$').hasMatch(name), isTrue);
    }
    expect(needsGuestName(''), isTrue);
    expect(needsGuestName('User#123'), isTrue);
    expect(needsGuestName('quiet heron'), isFalse);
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
    expect(symbolsPerSegment, 99);
    expect(meetingSeconds(256 * 1024), 173);
    expect(meetingSeconds(5 * 1024 * 1024), 2581);
    expect(savedFraction(0, 5), 0);
    expect(savedFraction(1, 5), closeTo(0.2, 0.001));
    expect(savedFraction(5, 5), 1);
    expect(recoveredFraction(0, 5, 0), 0);
    expect(recoveredFraction(0, 5, 99), closeTo(0.2, 0.001));
    expect(recoveredFraction(1, 5, 10), closeTo(0.2, 0.001));
    expect(padTicks(25 * 1024 * 1024), contains(1024 * 1024));
    expect(padTicks(512 * 1024), [256 * 1024, 512 * 1024]);
  });

  test('the edge meter leaves the top center toward the right', () {
    const size = Size(200, 400);
    final loop = edgeLoop(size, 7);
    final metric = loop.computeMetrics().single;
    final tangent = metric.getTangentForOffset(metric.length * 0.02)!;
    expect(tangent.position.dx, greaterThan(size.width / 2));
    expect(tangent.position.dy, closeTo(7, 0.5));
    final end = metric.getTangentForOffset(metric.length - 1)!;
    expect(end.position.dx, closeTo(size.width / 2, 8));
    expect(end.position.dy, closeTo(7, 0.5));
  });

  test('the rounded edge starts at the top center and stays inside the corner', () {
    const size = Size(200, 400);
    final loop = roundEdgeLoop(size, 12, 36);
    final metric = loop.computeMetrics().single;
    final tangent = metric.getTangentForOffset(metric.length * 0.02)!;
    expect(tangent.position.dx, greaterThan(size.width / 2));
    expect(tangent.position.dy, closeTo(12, 0.5));
    const corner = Offset(188, 12);
    var nearest = double.infinity;
    for (var i = 0; i <= 48; i++) {
      final at = metric.length * i / 48;
      final point = metric.getTangentForOffset(at <= 0 ? 0 : (at >= metric.length ? metric.length - 0.05 : at))!.position;
      final dist = (point - corner).distance;
      if (dist < nearest) nearest = dist;
    }
    expect(nearest, greaterThan(10));
  });

  testWidgets('a border mark sets the shared amount', (tester) async {
    var chosen = 256 * 1024;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => BorderDial(
            progress: 0,
            maxBytes: 25 * 1024 * 1024,
            live: true,
            frame: true,
            onChanged: (value) => setState(() => chosen = value),
            child: const SizedBox.expand(),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('mark-4194304')));
    await tester.pump();
    expect(chosen, 4 * 1024 * 1024);
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('a finger on the border sets the amount', (tester) async {
    var chosen = 256 * 1024;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => BorderDial(
            progress: 0,
            maxBytes: 25 * 1024 * 1024,
            live: true,
            frame: true,
            onChanged: (value) => setState(() => chosen = value),
            child: const Center(child: SizedBox(width: 40, height: 40)),
          ),
        ),
      ),
    ));
    await tester.tapAt(const Offset(640, 24));
    await tester.pump();
    expect(chosen, greaterThan(256 * 1024));
    await tester.pump(const Duration(milliseconds: 200));
  });

  testWidgets('a long name keeps the dot inside the title', (tester) async {
    final controller = TextEditingController(text: 'A very long nickname that cannot fit in a narrow title');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            key: const Key('nick-slot'),
            width: 180,
            child: NickTitle(controller: controller, online: true, onSubmitted: () {}),
          ),
        ),
      ),
    ));
    await tester.pump();
    final box = tester.getRect(find.byKey(const Key('nick-slot')));
    final dot = tester.getRect(find.byType(OnlineDot));
    expect(dot.left, greaterThanOrEqualTo(box.left));
    expect(dot.right, lessThanOrEqualTo(box.right + 0.5));
    expect(find.textContaining('A very long nickname'), findsOneWidget);

    controller.text = 'Ada';
    await tester.pump();
    final shortDot = tester.getRect(find.byType(OnlineDot));
    expect(shortDot.left, lessThan(box.left + 80));
    expect(shortDot.right, lessThanOrEqualTo(box.right + 0.5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a size mark sets the slider', (tester) async {
    var chosen = 256 * 1024;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => PadSlider(
            value: chosen,
            maxBytes: 25 * 1024 * 1024,
            onChanged: (value) => setState(() => chosen = value),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('4 mb'));
    await tester.pump();
    expect(chosen, 4 * 1024 * 1024);
  });

  testWidgets('a mismatch note fades in at the center', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: CalmNotice(text: 'Set both sliders to the same mark.'))),
    ));
    expect(find.text('· set both sliders to the same mark ·'), findsOneWidget);
    final fade = find.descendant(of: find.byType(CalmNotice), matching: find.byType(FadeTransition));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 0);
    await tester.pump(const Duration(milliseconds: 480));
    expect(tester.widget<FadeTransition>(fade).opacity.value, 1);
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
    expect(lime, const Color(0xFFDEFBAC));
    expect(ink, const Color(0xFF1E1E1E));
    expect(tester.widget<ColoredBox>(find.byKey(const Key('download-fill'))).color, lime);
    expect(styles.where((color) => color == ink), isNotEmpty);
    expect(styles.where((color) => color == lime), isNotEmpty);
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

  testWidgets('an album tile keeps a fixed size for four pictures', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: AlbumMosaic(
          count: 4,
          tile: (index) => ColoredBox(color: index.isEven ? lime : ink),
        ),
      ),
    ));
    expect(tester.getSize(find.byType(AlbumMosaic)), const Size(248, 248));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the remove mark keeps a thin outline and a stable hit size', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: RemoveMark(onPressed: () {})),
    ));
    expect(tester.getSize(find.byType(RemoveMark)), const Size(28, 28));
    expect(find.byIcon(Icons.close), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the viewer shows who and when, and a tap hides those labels', (tester) async {
    final dir = Directory.systemTemp.createTempSync('luar-viewer');
    final file = File('${dir.path}/shot.jpg')..writeAsBytesSync(List<int>.filled(32, 1));
    addTearDown(() => dir.deleteSync(recursive: true));
    await tester.pumpWidget(MaterialApp(
      home: MediaViewer(files: [file], kinds: const ['photo'], start: 0, who: 'Ada', when: '24 dec 16:06'),
    ));
    expect(find.text('Ada'), findsOneWidget);
    expect(find.text('24 dec 16:06'), findsOneWidget);
    await tester.tap(find.byType(MediaViewer));
    await tester.pump();
    final hidden = tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(hidden.opacity, 0);
    await tester.tap(find.byType(MediaViewer));
    await tester.pump();
    final shown = tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity));
    expect(shown.opacity, 1);
  });

  testWidgets('a fill stays on the first value and then eases to the next', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SoftAmount(
          value: 0.25,
          builder: (context, value) => SizedBox(key: const Key('fill'), width: 200 * value, height: 8),
        ),
      ),
    ));
    expect(tester.getSize(find.byKey(const Key('fill'))).width, 50);

    await tester.pumpWidget(MaterialApp(
      home: Center(
        child: SoftAmount(
          value: 0.75,
          builder: (context, value) => SizedBox(key: const Key('fill'), width: 200 * value, height: 8),
        ),
      ),
    ));
    await tester.pump();
    expect(tester.getSize(find.byKey(const Key('fill'))).width, 50);
    await tester.pump(luarMove);
    expect(tester.getSize(find.byKey(const Key('fill'))).width, 150);
  });

  testWidgets('a banner opens and closes without jumping past its child', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Reveal(show: false, child: SizedBox(height: 40, child: Text('ready'))),
      ),
    ));
    expect(tester.getSize(find.byType(Reveal)).height, 0);

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Reveal(show: true, child: SizedBox(height: 40, child: Text('ready'))),
      ),
    ));
    await tester.pump();
    await tester.pump(luarMove);
    expect(find.text('ready'), findsOneWidget);
    expect(tester.getSize(find.byType(Reveal)).height, 40);
  });

  testWidgets('a first appearance can stay still when it should not replay', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Arrive(play: false, child: Text('kept')),
    ));
    final fade = tester.widget<FadeTransition>(find.descendant(of: find.byType(Arrive), matching: find.byType(FadeTransition)));
    expect(fade.opacity.value, 1);
    expect(find.text('kept'), findsOneWidget);
  });

  testWidgets('pad fill shows generated bytes out of the agreed volume', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: PadCount(have: 262144, goal: 1048576))),
    ));
    expect(find.text('262 144'), findsOneWidget);
    expect(find.text('out of'), findsOneWidget);
    expect(find.text('1 048 576'), findsOneWidget);
    final block = tester.getSize(find.byType(PadCount));
    final have = tester.getTopLeft(find.text('262 144'));
    final mid = tester.getTopLeft(find.text('out of'));
    final goal = tester.getTopLeft(find.text('1 048 576'));
    expect(mid.dy, greaterThan(have.dy));
    expect(goal.dy, greaterThan(mid.dy));

    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Center(child: PadCount(have: 1048576, goal: 1048576))),
    ));
    expect(tester.getSize(find.byType(PadCount)), block);
    expect(find.text('1 048 576'), findsNWidgets(2));
  });

  testWidgets('enough fills when the other phone has already pressed it', (tester) async {
    var taps = 0;
    await tester.pumpWidget(MaterialApp(
      theme: luarTheme(),
      home: Scaffold(
        body: Center(
          child: EnoughMark(remote: false, waiting: false, onPressed: () => taps++),
        ),
      ),
    ));
    final idle = tester.getSize(find.byType(EnoughMark));
    expect(find.text('enough'), findsOneWidget);
    final idleBox = tester.widget<AnimatedContainer>(find.descendant(of: find.byType(EnoughMark), matching: find.byType(AnimatedContainer)));
    expect((idleBox.decoration as BoxDecoration).color, const Color(0x00000000));

    await tester.pumpWidget(MaterialApp(
      theme: luarTheme(),
      home: Scaffold(
        body: Center(
          child: EnoughMark(remote: true, waiting: false, onPressed: () => taps++),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.getSize(find.byType(EnoughMark)), idle);
    final lit = tester.widget<AnimatedContainer>(find.descendant(of: find.byType(EnoughMark), matching: find.byType(AnimatedContainer)));
    expect((lit.decoration as BoxDecoration).color, lime);
    await tester.tap(find.text('enough'));
    expect(taps, 1);

    await tester.pumpWidget(MaterialApp(
      theme: luarTheme(),
      home: Scaffold(
        body: Center(
          child: EnoughMark(remote: false, waiting: true, onPressed: null),
        ),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 160));
    expect(find.text('waiting for enough'), findsOneWidget);
    expect(tester.getSize(find.byType(EnoughMark)), idle);
  });

  testWidgets('a circle on a tall screen stays in the middle', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: SizedBox.expand(
        child: Center(
          child: CirclePlayer(file: null, secs: 3, mine: false, active: true, onClaim: () {}),
        ),
      ),
    ));
    final circle = tester.getRect(find.byWidgetPredicate((widget) => widget is SizedBox && widget.width == 196 && widget.height == 196));
    final screen = tester.getSize(find.byType(MaterialApp));
    expect(circle.center.dy, closeTo(screen.height / 2, 36));
    expect(circle.top, greaterThan(80));
  });

  testWidgets('a swapped list keeps a bounded height', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Swap(
          child: ListView(
            key: const ValueKey('list'),
            children: const [SizedBox(height: 48, child: Text('row'))],
          ),
        ),
      ),
    ));
    expect(find.text('row'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('a pull stops after the mailbox check already running', () async {
    final open = Completer<void>();
    final next = Completer<void>();
    final running = open.future.whenComplete(() {
      unawaited(next.future);
    });
    var shown = false;
    final pull = joinOpenMailboxCheck(running, () async {
      shown = true;
    });
    open.complete();
    await pull.timeout(const Duration(milliseconds: 300));
    expect(shown, isTrue);
    expect(next.isCompleted, isFalse);
  });
}

BoxDecoration _decoration(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(find.descendant(of: find.byType(OnlineDot), matching: find.byType(DecoratedBox)));
  return box.decoration as BoxDecoration;
}
