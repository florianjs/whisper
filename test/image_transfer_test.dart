import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:ndk/shared/nips/nip01/bip340.dart';
import 'package:whisper/logic/identity.dart';
import 'package:whisper/logic/image_transfer.dart';
import 'package:whisper/logic/nip17.dart';
import 'package:whisper/logic/photo.dart';

import 'photo_test.dart' show gpsTaggedPhoto;
import 'support/fake_jpeg.dart';

Uint8List randomBytes(int n, [int seed = 1]) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

ImageHeader headerFor(Uint8List bytes, String fileId) => ImageHeader(
  fileId: fileId,
  sha256: ImageTransfer.sha256Hex(bytes),
  size: bytes.length,
  chunks: ImageTransfer.split(bytes).length,
  width: 800,
  height: 600,
);

const sender = 'aa';

void main() {
  group('anonymizeChatImage', () {
    test('strips GPS/camera model, applies rotation, caps size', () {
      final out = anonymizeChatImage(gpsTaggedPhoto());
      expect(out.bytes.length, lessThanOrEqualTo(maxChatImageBytes));
      final decoded = img.decodeJpg(out.bytes)!;
      expect(decoded.exif.isEmpty, isTrue);
      expect(String.fromCharCodes(out.bytes), isNot(contains('SpyPhone')));
      // Fixture is landscape + "rotate 90°": the user saw a portrait photo.
      expect(out.height, greaterThan(out.width));
      expect((decoded.width, decoded.height), (out.width, out.height));
    });

    test('keeps small images at their size', () {
      final small = img.encodeJpg(img.Image(width: 300, height: 200));
      final out = anonymizeChatImage(small);
      expect((out.width, out.height), (300, 200));
    });
  });

  group('Reassembler', () {
    test('header first, then chunks in any order', () {
      final bytes = fakeJpeg(40000);
      final id = ImageTransfer.newFileId(Random(1));
      final chunks = ImageTransfer.split(bytes);
      expect(chunks, hasLength(4));

      final r = Reassembler();
      expect(r.addHeader(sender, headerFor(bytes, id)), isNull);
      expect(r.addChunk(sender, ImageChunk(id, 2, chunks[2])), isNull);
      expect(r.addChunk(sender, ImageChunk(id, 0, chunks[0])), isNull);
      expect(r.progress(sender, id), (2, 4));
      expect(r.addChunk(sender, ImageChunk(id, 3, chunks[3])), isNull);
      expect(r.addChunk(sender, ImageChunk(id, 1, chunks[1])), bytes);
    });

    test('chunks before the header', () {
      final bytes = fakeJpeg(30000);
      final id = ImageTransfer.newFileId(Random(2));
      final r = Reassembler();
      final chunks = ImageTransfer.split(bytes);
      for (var i = 0; i < chunks.length; i++) {
        expect(r.addChunk(sender, ImageChunk(id, i, chunks[i])), isNull);
      }
      expect(r.addHeader(sender, headerFor(bytes, id)), bytes);
    });

    test('tampered chunk fails the hash and is dropped', () {
      final bytes = fakeJpeg(30000);
      final id = ImageTransfer.newFileId(Random(3));
      final r = Reassembler()..addHeader(sender, headerFor(bytes, id));
      final chunks = ImageTransfer.split(bytes);
      final bad = Uint8List.fromList(chunks[1])..[5] ^= 0xff;
      r.addChunk(sender, ImageChunk(id, 0, chunks[0]));
      r.addChunk(sender, ImageChunk(id, 1, bad));
      expect(r.addChunk(sender, ImageChunk(id, 2, chunks[2])), isNull);
      expect(r.progress(sender, id), isNull, reason: 'slot discarded');
    });

    test('another sender cannot complete or poison my file', () {
      final bytes = fakeJpeg(20000);
      final id = ImageTransfer.newFileId(Random(4));
      final r = Reassembler()..addHeader(sender, headerFor(bytes, id));
      final chunks = ImageTransfer.split(bytes);
      r.addChunk('mallory', ImageChunk(id, 0, randomBytes(chunks[0].length)));
      r.addChunk(sender, ImageChunk(id, 0, chunks[0]));
      expect(r.addChunk(sender, ImageChunk(id, 1, chunks[1])), bytes);
    });

    test('only a JPEG of the announced dimensions comes out', () {
      Uint8List? assemble(
        Uint8List bytes, {
        int width = 800,
        int height = 600,
      }) {
        final id = ImageTransfer.newFileId(Random(5));
        final r = Reassembler()
          ..addHeader(
            sender,
            ImageHeader(
              fileId: id,
              sha256: ImageTransfer.sha256Hex(bytes),
              size: bytes.length,
              chunks: ImageTransfer.split(bytes).length,
              width: width,
              height: height,
            ),
          );
        Uint8List? out;
        final chunks = ImageTransfer.split(bytes);
        for (var i = 0; i < chunks.length; i++) {
          out = r.addChunk(sender, ImageChunk(id, i, chunks[i]));
        }
        return out;
      }

      final real = img.encodeJpg(img.Image(width: 320, height: 240));
      expect(assemble(real, width: 320, height: 240), real);
      // Right hash, wrong content: another format, noise, or a frame far
      // larger than the header admits to (a decompression bomb).
      expect(
        assemble(img.encodePng(img.Image(width: 800, height: 600))),
        isNull,
      );
      expect(assemble(randomBytes(20000)), isNull);
      expect(assemble(fakeJpeg(20000, width: 60000, height: 60000)), isNull);
      expect(assemble(real), isNull, reason: '320x240 announced as 800x600');
    });

    test('strangers cannot push my contacts\' files out', () {
      final r = Reassembler();
      final bytes = fakeJpeg(20000);
      final id = ImageTransfer.newFileId(Random(99));
      r.addHeader(sender, headerFor(bytes, id));

      // Anyone who knows my key can send chunks, under as many keys as
      // they like.
      for (var i = 0; i < 200; i++) {
        r.addChunk(
          'stranger$i',
          ImageChunk(ImageTransfer.newFileId(Random(i)), 0, randomBytes(10)),
          trusted: false,
        );
      }
      expect(r.progress(sender, id), (0, 2), reason: 'still expected');
      final chunks = ImageTransfer.split(bytes);
      r.addChunk(sender, ImageChunk(id, 0, chunks[0]));
      expect(r.addChunk(sender, ImageChunk(id, 1, chunks[1])), bytes);
    });

    test('a stranger\'s file becomes trusted with its group header', () {
      final r = Reassembler();
      final bytes = fakeJpeg(20000);
      final id = ImageTransfer.newFileId(Random(98));
      final chunks = ImageTransfer.split(bytes);
      // Chunks first, from a group member who isn't a contact.
      r.addChunk('member', ImageChunk(id, 0, chunks[0]), trusted: false);
      r.addHeader('member', headerFor(bytes, id));
      for (var i = 0; i < Reassembler.maxStrangerFiles + 3; i++) {
        r.addChunk(
          'stranger$i',
          ImageChunk(ImageTransfer.newFileId(Random(i)), 0, randomBytes(10)),
          trusted: false,
        );
      }
      expect(r.addChunk('member', ImageChunk(id, 1, chunks[1])), bytes);
    });

    test('pending files are capped and expire', () {
      var now = DateTime(2026);
      final r = Reassembler(now: () => now);
      for (var i = 0; i < Reassembler.maxPendingFiles + 5; i++) {
        r.addChunk(
          sender,
          ImageChunk(ImageTransfer.newFileId(Random(i)), 0, randomBytes(10)),
        );
      }
      final bytes = fakeJpeg(20000);
      final id = ImageTransfer.newFileId(Random(99));
      r.addHeader(sender, headerFor(bytes, id));
      expect(r.progress(sender, id), (0, 2));
      now = now.add(Reassembler.maxAge + const Duration(minutes: 1));
      r.addChunk(
        sender,
        ImageChunk(ImageTransfer.newFileId(Random(7)), 0, randomBytes(10)),
      );
      expect(r.progress(sender, id), isNull);
    });
  });

  group('ImageHeader validation', () {
    ImageHeader? parse(Map<String, Object> patch) => ImageHeader.fromJson({
      ...headerFor(fakeJpeg(30000), 'ab' * 16).toJson(),
      ...patch,
    });

    test('accepts a well-formed header', () {
      expect(parse({}), isNotNull);
    });

    test('rejects lies and oversize', () {
      expect(parse({'f': 'nothex'}), isNull);
      expect(parse({'h': 'zz'}), isNull);
      expect(parse({'n': 99}), isNull, reason: 'n must match size');
      expect(
        parse({
          's': ImageTransfer.maxBytes + 1,
          // Consistent chunk count, so only the size cap can reject it.
          'n': ((ImageTransfer.maxBytes + 1) / ImageTransfer.chunkBytes).ceil(),
        }),
        isNull,
      );
      expect(parse({'w': 100000}), isNull);
    });
  });

  test('a full-size chunk still fits comfortably in a gift wrap', () async {
    final priv = Bip340.generatePrivateKey().privateKey!;
    final me = Identity(privateKey: priv, publicKey: Bip340.getPublicKey(priv));
    final rumor = ImageTransfer.chunkRumor(
      sender: me.publicKey,
      recipient: me.publicKey,
      fileId: ImageTransfer.newFileId(),
      index: 0,
      data: randomBytes(ImageTransfer.chunkBytes),
    );
    final wrap = await Nip17.wrap(
      sender: me,
      recipientPubkey: me.publicKey,
      rumor: rumor,
    );
    expect(wrap.content.length, lessThan(48 * 1024));
    final back = await Nip17.unwrap(me: me, giftWrap: wrap);
    expect(ImageChunk.fromRumor(back)!.data.length, ImageTransfer.chunkBytes);
  });
}
