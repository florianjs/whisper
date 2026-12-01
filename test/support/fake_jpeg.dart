import 'dart:math';
import 'dart:typed_data';

/// [size] bytes shaped like a JPEG of [width] x [height]: start marker,
/// comment segments filled with seeded noise, a frame header carrying the
/// dimensions, end marker. Not decodable: for tests about transport and
/// storage, where only the frame header is ever read.
Uint8List fakeJpeg(
  int size, {
  int width = 800,
  int height = 600,
  int seed = 1,
}) {
  const fixed = 2 + 19 + 2; // SOI, SOF0 segment, EOI
  assert(size >= fixed, 'a JPEG needs at least $fixed bytes');
  final r = Random(seed);
  final out = BytesBuilder()..add([0xFF, 0xD8]);
  var left = size - fixed;
  while (left >= 4) {
    final payload = min(left - 4, 0xFFFF - 2);
    out
      ..add([0xFF, 0xFE, (payload + 2) >> 8, (payload + 2) & 0xFF])
      ..add(List.generate(payload, (_) => r.nextInt(256)));
    left -= payload + 4;
  }
  out
    // Fill bytes: legal before any marker.
    ..add(List.filled(left, 0xFF))
    ..add([0xFF, 0xC0, 0x00, 0x11, 0x08])
    ..add([height >> 8, height & 0xFF, width >> 8, width & 0xFF, 0x03])
    ..add([0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01])
    ..add([0xFF, 0xD9]);
  return out.toBytes();
}
