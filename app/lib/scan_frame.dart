import 'dart:typed_data';

class CameraLuma {
  const CameraLuma({required this.bytes, required this.width, required this.height, required this.stride, required this.pixel});
  final Uint8List bytes;
  final int width;
  final int height;
  final int stride;
  final int pixel;
}

/// The Y plane from a camera. Rows are often padded, and some devices report a
/// stride even when the copied bytes are packed tight. Pixel stride is the gap
/// between neighboring samples.
CameraLuma? cameraLuma({
  required Uint8List bytes,
  required int width,
  required int height,
  required int bytesPerRow,
  required int bytesPerPixel,
}) {
  if (width <= 0 || height <= 0 || bytes.isEmpty) return null;
  final pixel = bytesPerPixel <= 0 ? 1 : bytesPerPixel;
  var stride = bytesPerRow;
  if (pixel == 1 && stride > width && bytes.length == width * height) {
    stride = width;
  }
  if (stride < width * pixel) return null;
  final full = bytes.length ~/ stride;
  final leftover = bytes.length - full * stride;
  final rows = leftover >= width * pixel ? full + 1 : full;
  if (rows <= 0) return null;
  final used = rows < height ? rows : height;
  return CameraLuma(bytes: bytes, width: width, height: used, stride: stride, pixel: pixel);
}
