import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Photos the platform leaves in the app's temp directories.
///
/// The photo picker copies every picked or shot photo there, with its
/// original metadata (GPS position, device, capture time), and never removes
/// it. What Whisper sends is anonymized; that copy is not, and it sits
/// outside the encrypted database. It goes as soon as its bytes are read, at
/// launch (a pick interrupted by a kill), and with the panic wipe.
abstract final class TempFiles {
  static const _imageExtensions = {
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'heic',
    'heif',
    'bmp',
  };

  static bool _isImage(FileSystemEntity e) {
    if (e is! File) return false;
    final name = e.uri.pathSegments.last;
    final dot = name.lastIndexOf('.');
    return dot >= 0 &&
        _imageExtensions.contains(name.substring(dot + 1).toLowerCase());
  }

  /// Deletes the images at the top of [dirs], and the sub-directories holding
  /// nothing but images (the picker gives each pick its own). Anything else
  /// there belongs to someone else and stays. Returns how many entries went.
  static Future<int> purgeIn(Iterable<Directory> dirs) async {
    var removed = 0;
    for (final dir in dirs) {
      final List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } on FileSystemException {
        continue; // Missing or unreadable: nothing of ours in there.
      }
      for (final e in entries) {
        try {
          if (_isImage(e)) {
            e.deleteSync();
            removed++;
          } else if (e is Directory) {
            final inside = e.listSync(followLinks: false);
            if (inside.isNotEmpty && inside.every(_isImage)) {
              e.deleteSync(recursive: true);
              removed++;
            }
          }
        } on FileSystemException {
          // Best effort: the next purge tries again.
        }
      }
    }
    return removed;
  }

  /// [purgeIn] the temp directories of this platform. Never throws: this
  /// runs at launch and inside the panic wipe.
  static Future<void> purgePickedPhotos() async {
    try {
      final paths = {
        Directory.systemTemp.path,
        (await getTemporaryDirectory()).path,
      };
      await purgeIn(paths.map(Directory.new));
    } catch (_) {
      // No temp directory on this platform (tests): nothing to purge.
    }
  }
}
