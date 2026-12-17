import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:luar/scan_frame.dart';

void main() {
  test('padded rows keep their stride and a short last row still counts', () {
    const width = 8;
    const height = 3;
    const stride = 16;
    final bytes = Uint8List(stride * (height - 1) + width);
    final luma = cameraLuma(bytes: bytes, width: width, height: height, bytesPerRow: stride, bytesPerPixel: 1);
    expect(luma, isNotNull);
    expect(luma!.stride, stride);
    expect(luma.height, height);
    expect(luma.pixel, 1);
  });

  test('a tight copy is not read with a hardware stride', () {
    final bytes = Uint8List(12 * 6);
    final luma = cameraLuma(bytes: bytes, width: 12, height: 6, bytesPerRow: 16, bytesPerPixel: 1);
    expect(luma, isNotNull);
    expect(luma!.stride, 12);
    expect(luma.height, 6);
  });

  test('pixel stride wider than the row is rejected', () {
    final bytes = Uint8List(8);
    expect(cameraLuma(bytes: bytes, width: 8, height: 2, bytesPerRow: 8, bytesPerPixel: 2), isNull);
  });
}
