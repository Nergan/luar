import 'package:flutter_test/flutter_test.dart';
import 'package:luar/format.dart';

void main() {
  test('a stock is counted in luarzinho bytes', () {
    expect(noteUnits(1, 1), 1);
    expect(noteUnits(160, 1), 160);
    expect(groupedCount(1000000), '1 000 000');
    expect(notesLabel(1), '❍ 1');
    expect(notesLabel(13106), '❍ 13 106');
    expect(stockLabel({'notes': 4}), '❍ 4');
    expect(stockFill({'left': 50, 'cap': 200}), 0.25);
    expect(stockFill({'left': 0, 'cap': 200}), 0);
    expect(stockFill({'left': 300, 'cap': 400, 'bar_base': 300}), 1);
    expect(looksLikeAudio('song.m4a'), isTrue);
    expect(looksLikeAudio('voice.OPUS'), isTrue);
    expect(looksLikeAudio('note.txt'), isFalse);
  });

  test('system copy is lowercase and keeps inverted marks', () {
    expect(uiCopy('Delete this chat?'), '¿ delete this chat ?');
    expect(uiCopy('No notes in this chat yet.'), '· no notes in this chat yet ·');
    expect(uiCopy('Settings'), 'settings');
    expect(uiCopy('Keep the phones near each other. Read the name before you accept.'), 'keep the phones near each other. read the name before you accept.');
  });

  test('the cost aside stays short and has no edge dots', () {
    expect(costAside(90), 'costs ❍ 90');
    expect(costAside(13106), 'costs ❍ 13 106');
    expect(costAside(90).contains('.'), isFalse);
  });

  test('a mixed bundle length matches the v2 layout', () {
    expect(
      bundleLen(5, const [
        BundlePartLen(kind: 'photo', nameLen: 0, bytes: 3),
        BundlePartLen(kind: 'file', nameLen: 5, bytes: 2),
      ]),
      4 + 4 + 5 + 2 + (1 + 2 + 0 + 2 + 4 + 3) + (1 + 2 + 5 + 2 + 4 + 2),
    );
  });

  test('a typed date stays inside the chat and rejects a future day', () {
    final span = parseWhen('24.12.26 18:42');
    expect(span, isNotNull);
    expect(span!.to, span.from + 59);
    final day = parseWhen('24.12.26');
    expect(day, isNotNull);
    expect(day!.to - day.from, 23 * 3600 + 59 * 60 + 59);
    expect(parseWhen('32.01.26'), isNull);
    expect(parseWhen('tomorrow'), isNull);
    final born = DateTime(2026, 12, 1).millisecondsSinceEpoch ~/ 1000;
    final now = DateTime(2026, 12, 24, 18, 0).millisecondsSinceEpoch ~/ 1000;
    expect(whenProblem(parseWhen('25.12.26')!, born: born, now: now), 'That time has not happened yet.');
    expect(whenProblem(parseWhen('30.11.26')!, born: born, now: now), 'That time is older than this chat.');
    expect(whenProblem(parseWhen('24.12.26 17:00')!, born: born, now: now), isNull);
    expect(whenProblem(parseWhen('24.12.26')!, born: born, now: now), isNull);
    expect(noteMeta(now, 'read', 90), '24.12.26 18:00 · seen · ❍ 90');
    expect(noteMeta(now, 'mailbox', 1048608), '24.12.26 18:00 · at the mailbox · ❍ 1\u00A0048\u00A0608');
    expect(looksLikeAudio('song.MP3'), isTrue);
    expect(looksLikeAudio('notes.pdf'), isFalse);
    expect(noteTime(0), '');
  });

  test('byte labels stay readable', () {
    expect(bytesLabel(96), '96 b');
    expect(bytesLabel(128 * 1024), '128 kb');
    expect(bytesLabel(5 * 1024 * 1024), '5 mb');
  });

  test('a refill fill starts from the pad already held', () {
    const floor = 512 * 1024;
    const size = 1024 * 1024;
    expect(padHaveBytes(floor: floor, ready: 0, size: size), floor);
    expect(padHaveBytes(floor: floor, ready: 256 * 1024, size: size), floor + 256 * 1024);
    expect(padGoalBytes(floor: floor, size: size), floor + size);
    expect(padFillFraction(have: floor, goal: floor + size), closeTo(floor / (floor + size), 0.0001));
    expect(padFillFraction(have: 0, goal: size), 0);
    expect(padFillFraction(have: size, goal: size), 1);
    expect(padAcrossBytes(stream: 0, header: 80, size: size), 0);
    expect(padAcrossBytes(stream: 80, header: 80, size: size), 0);
    expect(padAcrossBytes(stream: 80 + 256 * 1024, header: 80, size: size), 256 * 1024);
    expect(padAcrossBytes(stream: 80 + size, header: 80, size: size), size);
  });

  test('the mailbox dot stays lit through one missed check', () {
    final now = DateTime(2026, 12, 25, 13, 52);
    expect(linkLooksUp(up: true, seen: null, now: now), isTrue);
    expect(linkLooksUp(up: false, seen: null, now: now), isFalse);
    expect(linkLooksUp(up: false, seen: now.subtract(const Duration(seconds: 5)), now: now), isTrue);
    expect(linkLooksUp(up: false, seen: now.subtract(const Duration(seconds: 21)), now: now), isTrue);
    expect(linkLooksUp(up: false, seen: now.subtract(const Duration(seconds: 61)), now: now), isFalse);
  });

  test('a draft stays sendable only while the quoted cost fits the pad', () {
    expect(draftFitsPad(cost: 90, left: 90, mediaLeft: 10, media: false), isTrue);
    expect(draftFitsPad(cost: 91, left: 90, mediaLeft: 200, media: false), isFalse);
    expect(draftFitsPad(cost: 90, left: 200, mediaLeft: 90, media: true), isTrue);
    expect(draftFitsPad(cost: 91, left: 200, mediaLeft: 90, media: true), isFalse);
  });

  test('the meeting ring puts a mark where the fill ends', () {
    const floor = 512 * 1024;
    const maxBytes = 8 * 1024 * 1024;
    const tick = 2 * 1024 * 1024;
    final at = dialFraction(floor: floor, size: tick, maxBytes: maxBytes);
    expect(dialSize(fraction: at, floor: floor, maxBytes: maxBytes), tick);
    expect(dialSize(fraction: 0, floor: floor, maxBytes: maxBytes), meetingPair);
    expect(
      dialFraction(floor: 0, size: 4 * 1024 * 1024, maxBytes: 25 * 1024 * 1024),
      closeTo((4 * 1024 * 1024) / (25 * 1024 * 1024), 0.0001),
    );
  });

  test('custom sizes snap to pairs of blocks', () {
    expect(snapSize('0.3'), 256 * 1024);
    expect(snapSize('0.1'), isNull);
    expect(snapSize('30'), isNull);
  });

  test('a newer release is recognized', () {
    expect(newerVersion('0.1.0', 'v0.1.1'), isTrue);
    expect(newerVersion('0.1.0', 'v0.1.0'), isFalse);
    expect(newerVersion('0.2.0', 'v0.1.9'), isFalse);
  });

  test('a circle stays recordable only while the media pad can pay for the shortest clip', () {
    expect(padCostOf(4), 96);
    expect(padCostOf(bundleLen(0, [const BundlePartLen(kind: 'circle', nameLen: 0, bytes: circleFloorBytes)])), 524320);
    expect(circleFitsPad(mediaLeft: 524320, textLen: 0, parts: const []), isTrue);
    expect(circleFitsPad(mediaLeft: 524319, textLen: 0, parts: const []), isFalse);
    expect(circleFitsPad(mediaLeft: 524320, textLen: 0, parts: [const BundlePartLen(kind: 'photo', nameLen: 0, bytes: 100000)]), isFalse);
  });
}
