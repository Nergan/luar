import 'package:flutter_test/flutter_test.dart';
import 'package:luar/format.dart';

void main() {
  test('byte labels stay readable', () {
    expect(bytesLabel(96), '96 B');
    expect(bytesLabel(128 * 1024), '128 KB');
    expect(bytesLabel(5 * 1024 * 1024), '5 MB');
  });

  test('custom sizes snap to pairs of blocks', () {
    expect(snapSize('0.3'), 256 * 1024);
    expect(snapSize('0.1'), isNull);
    expect(snapSize('30'), isNull);
  });

  test('a PIN needs four to eight digits', () {
    expect(pinRejection(''), 'Enter 4 to 8 digits.');
    expect(pinRejection('12'), 'Enter 4 to 8 digits.');
    expect(pinRejection('123456789'), 'Enter 4 to 8 digits.');
    expect(pinRejection('12ab'), 'Enter 4 to 8 digits.');
    expect(pinRejection('1234'), isNull);
  });

  test('a newer release is recognized', () {
    expect(newerVersion('0.1.0', 'v0.1.1'), isTrue);
    expect(newerVersion('0.1.0', 'v0.1.0'), isFalse);
    expect(newerVersion('0.2.0', 'v0.1.9'), isFalse);
  });
}
