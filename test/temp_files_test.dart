import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:whisper/data/temp_files.dart';

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('whisper_temp_'));
  tearDown(() => temp.deleteSync(recursive: true));

  File file(String path) => File('${temp.path}/$path')
    ..createSync(recursive: true)
    ..writeAsBytesSync([1, 2, 3]);

  test('removes picked photos, whatever the picker called them', () async {
    final camera = file('1f0e3dad-9990.jpg');
    final scaled = file('scaled_IMG_0042.JPEG');
    final gallery = file('5b2c7a10-aaaa/IMG_0042.heic');

    expect(await TempFiles.purgeIn([temp]), 3);

    expect(camera.existsSync(), isFalse);
    expect(scaled.existsSync(), isFalse);
    expect(gallery.parent.existsSync(), isFalse);
  });

  test('leaves what belongs to others', () async {
    final update = file('updates/whisper-update.apk');
    final transport = file('pt/state.json');
    final mixed = file('mixed/photo.jpg');
    file('mixed/notes.txt');
    final other = file('engine.bin');
    Directory('${temp.path}/empty').createSync();

    expect(await TempFiles.purgeIn([temp]), 0);

    expect(update.existsSync(), isTrue);
    expect(transport.existsSync(), isTrue);
    expect(mixed.existsSync(), isTrue);
    expect(other.existsSync(), isTrue);
    expect(Directory('${temp.path}/empty').existsSync(), isTrue);
  });

  test('a missing directory is not an error', () async {
    expect(await TempFiles.purgeIn([Directory('${temp.path}/nope')]), 0);
  });
}
