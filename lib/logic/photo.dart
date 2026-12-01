import 'dart:convert';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:ndk/ndk.dart' show Nip01Event;

import 'nickname.dart';

/// Largest JPEG we send. Base64 + two NIP-44 layers inflate it ~3.4×
/// (measured on real relays: a 16 KB photo became a 54.7 KB event), so 12 KB
/// keeps the gift wrap near 41 KB: under NIP-44's 64 KB plaintext cap and
/// common 64 KB relay event limits, with margin.
const maxPhotoBytes = 12 * 1024;

class PhotoTooLargeException implements Exception {
  const PhotoTooLargeException();
}

/// Square, small, re-encoded JPEG with **no metadata**: phone photos carry
/// EXIF (GPS position, device model, capture time) that must never leave the
/// device. Heavy: call through `compute`.
Uint8List processProfilePhoto(Uint8List input) {
  final decoded = _decode(input);
  // Apply the EXIF rotation into the pixels first, or stripping the tag
  // would leave portrait photos sideways. (The JPEG decoder already does it
  // and drops the tag, making this a no-op there; other formats need it.)
  final upright = img.bakeOrientation(decoded);

  for (final size in const [256, 192, 128]) {
    final square = img.copyResizeCropSquare(
      upright,
      size: size,
      interpolation: img.Interpolation.average,
    )..exif = img.ExifData();
    for (final quality in const [82, 72, 62, 52, 42]) {
      final jpg = img.encodeJpg(square, quality: quality);
      if (jpg.length <= maxPhotoBytes) return jpg;
    }
  }
  throw const PhotoTooLargeException();
}

/// Largest image sent in a chat (split into chunks for transport).
const maxChatImageBytes = 250 * 1024;

/// Chat photo, anonymized: EXIF rotation applied, then re-encoded without any
/// metadata (GPS, device, time, thumbnails), longest side ≤ 1280 px. Downscaling
/// also weakens — but cannot erase — sensor-noise fingerprinting. Heavy: call
/// through `compute`. Returns JPEG bytes and their dimensions.
({Uint8List bytes, int width, int height}) anonymizeChatImage(Uint8List input) {
  final upright = img.bakeOrientation(_decode(input));
  for (final side in const [1280, 1024, 800]) {
    final longest = upright.width > upright.height
        ? upright.width
        : upright.height;
    final scaled = longest <= side
        ? img.Image.from(upright)
        : img.copyResize(
            upright,
            width: upright.width >= upright.height ? side : null,
            height: upright.height > upright.width ? side : null,
            interpolation: img.Interpolation.average,
          );
    scaled.exif = img.ExifData();
    for (final quality in const [80, 70, 60, 50]) {
      final jpg = img.encodeJpg(scaled, quality: quality);
      if (jpg.length <= maxChatImageBytes) {
        return (bytes: jpg, width: scaled.width, height: scaled.height);
      }
    }
  }
  throw const PhotoTooLargeException();
}

/// Width and height of a JPEG, read from its frame header without decoding
/// anything. Null if [bytes] is not a well-formed JPEG up to that header.
///
/// For images that come from the network: the app only ever sends baseline
/// JPEGs, so anything else is refused before it reaches the platform's image
/// decoders (a much larger attack surface: PNG, WebP, GIF…), and the
/// dimensions a decoder will allocate for are known, not just claimed.
/// Stricter than decoders on purpose: junk between segments is refused.
(int, int)? jpegSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) return null;
  var i = 2;
  while (i + 1 < bytes.length) {
    if (bytes[i] != 0xFF) return null;
    final marker = bytes[i + 1];
    if (marker == 0xFF) {
      i++; // Fill byte before a marker.
      continue;
    }
    i += 2;
    // Markers without a payload.
    if (marker == 0x01 || (marker >= 0xD0 && marker <= 0xD8)) continue;
    // End of image, or pixel data, before any frame header.
    if (marker == 0xD9 || marker == 0xDA) return null;
    if (i + 1 >= bytes.length) return null;
    final length = bytes[i] << 8 | bytes[i + 1];
    if (length < 2 || i + length > bytes.length) return null;
    // SOF0…SOF15, minus the three that aren't frame headers (DHT, JPG, DAC).
    final frame =
        marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 &&
        marker != 0xC8 &&
        marker != 0xCC;
    if (frame) {
      if (length < 8) return null;
      final height = bytes[i + 3] << 8 | bytes[i + 4];
      final width = bytes[i + 5] << 8 | bytes[i + 6];
      return width == 0 || height == 0 ? null : (width, height);
    }
    i += length;
  }
  return null;
}

/// Largest side accepted for a contact's profile photo (ours are 256).
const maxProfilePhotoSide = 1024;

/// Decoders throw RangeError & co. on garbage; normalize to FormatException.
img.Image _decode(Uint8List input) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(input);
  } catch (_) {
    decoded = null;
  }
  if (decoded == null) throw const FormatException('not an image');
  return decoded;
}

/// Private profile data sent inside a NIP-17 gift wrap to accepted contacts
/// only — never as public kind-0 metadata, which would bind a face to the
/// pubkey for anyone to see.
class ProfileCard {
  const ProfileCard({
    required this.version,
    this.image,
    this.name,
    this.wantsYours = false,
  });

  /// Monotonic; receivers ignore anything older than what they hold.
  final int version;

  /// JPEG bytes, or null when the photo was removed.
  final Uint8List? image;

  /// Chosen nickname ([sanitizeNickname]d), or null for none. Older cards
  /// have no name: they read as "no nickname".
  final String? name;

  /// Asks the receiver to send their own card back (used when accepting a
  /// contact whose card we never received).
  final bool wantsYours;

  /// Rumor kind for profile cards. Never published unwrapped, so it only has
  /// to be distinct from the chat kinds.
  static const kind = 14444;

  Nip01Event toRumor({required String sender, required String recipient}) =>
      Nip01Event(
        pubKey: sender,
        kind: kind,
        tags: [
          ['p', recipient],
        ],
        content: jsonEncode({
          'v': version,
          'image': image == null ? null : base64Encode(image!),
          if (name != null) 'name': name,
          if (wantsYours) 'want': true,
        }),
        createdAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );

  /// Null for anything malformed or oversized (it comes from the network).
  static ProfileCard? fromRumor(Nip01Event rumor) {
    if (rumor.kind != kind) return null;
    try {
      final json = jsonDecode(rumor.content) as Map<String, dynamic>;
      final version = json['v'];
      if (version is! int || version < 0) return null;
      final b64 = json['image'];
      Uint8List? image;
      if (b64 is String) {
        image = base64Decode(b64);
        if (image.length > maxPhotoBytes) return null;
        // It goes to the platform's image decoder: a JPEG, of a sane size.
        final size = jpegSize(image);
        if (size == null ||
            size.$1 > maxProfilePhotoSide ||
            size.$2 > maxProfilePhotoSide) {
          return null;
        }
      } else if (b64 != null) {
        return null;
      }
      final name = json['name'];
      return ProfileCard(
        version: version,
        image: image,
        // A bad name only loses the name, not the photo.
        name: name is String ? sanitizeNickname(name) : null,
        wantsYours: json['want'] == true,
      );
    } catch (_) {
      return null;
    }
  }
}
