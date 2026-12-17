import 'package:flutter_test/flutter_test.dart';
import 'package:luar/session.dart';

void main() {
  test('a command before the files are open returns at once', () async {
    final session = Session();
    final reply = await session.command({'op': 'sync'});
    expect(reply['ok'], isFalse);
    expect(reply['error'], 'Luar is still opening.');
  });

  test('a lock held by the background check is not described as broken files', () {
    final session = Session();
    expect(session.openFailure('Bad state: Luar is already running. Close the other window and try again.'), contains('background check'));
    expect(session.openFailure('disk full'), 'Luar could not open its private files.');
  });

  test('sync stays off the pad while two phones are meeting', () async {
    final session = Session();
    session.setMeeting(true);
    final reply = await session.command({'op': 'sync'});
    expect(reply['ok'], isTrue);
    expect(reply['sent'], 0);
    expect(reply['got'], 0);
  });
}
