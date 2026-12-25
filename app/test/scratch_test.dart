import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:luar/scratch.dart';

void main() {
  test('a cold start drops files and folders left in cache', () async {
    final root = await Directory.systemTemp.createTemp('luar-scratch-');
    try {
      await File('${root.path}/picked-1.m4a').writeAsBytes([1, 2, 3]);
      await File('${root.path}/voice-1.m4a').writeAsBytes([4]);
      final nested = Directory('${root.path}/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee');
      await nested.create();
      await File('${nested.path}/clip.mp4').writeAsBytes(List<int>.filled(32, 7));

      await dropChildren([root, root]);

      expect(await root.exists(), isTrue);
      expect(await root.list().toList(), isEmpty);
    } finally {
      if (await root.exists()) await root.delete(recursive: true);
    }
  });
}
