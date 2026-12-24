import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:nouvella/features/e2ee/circle_key_store.dart';

/// Generates human-friendly, cryptographically random circle invite codes,
/// computes their SHA-256 hex digest for the server, and embeds/parses the
/// circle's local AES-256 key (`CODE#<base64url-key>`) so the key is shared
/// solely out-of-band and never hits the server.
class InviteCodeHelper {
  InviteCodeHelper._();

  // Crockford-like alphabet without confusing characters (0/O, 1/I/L)
  static const String _alphabet = '23456789ABCDEFGHJKMNPQRSTUVWXYZ';

  /// Generates a 12-character grouped invite code (e.g. `ABCD-EFGH-JKLM`).
  static String generateCode() {
    final random = Random.secure();
    final chars = List<String>.generate(
      12,
      (_) => _alphabet[random.nextInt(_alphabet.length)],
      growable: false,
    );
    return '${chars.sublist(0, 4).join()}-'
        '${chars.sublist(4, 8).join()}-'
        '${chars.sublist(8, 12).join()}';
  }

  /// Combines an invite [code] with the circle's AES-256 key into a single
  /// copyable out-of-band token (`ABCD-EFGH-JKLM#<key>`).
  static String formatShareableToken({
    required String code,
    required Uint8List circleKeyBytes,
  }) {
    final encodedKey = CircleKeyStore.encodeKey(circleKeyBytes);
    return '$code#$encodedKey';
  }

  /// Parses a `CODE#<key>` invite token into its server invite code and local
  /// 32-byte AES circle key.
  static ({String code, Uint8List circleKeyBytes}) parseShareableToken(
    String raw,
  ) {
    final trimmed = raw.trim();
    final hashIdx = trimmed.indexOf('#');
    if (hashIdx <= 0 || hashIdx >= trimmed.length - 1) {
      throw const FormatException(
        'Ungültiger Einladungs-Token (erwartet: CODE#SCHLÜSSEL).',
      );
    }
    final code = trimmed.substring(0, hashIdx).trim();
    final rawKey = trimmed.substring(hashIdx + 1).trim();
    if (normalize(code).length < 8) {
      throw const FormatException('Einladungscode ist zu kurz.');
    }
    final keyBytes = CircleKeyStore.decodeKey(rawKey);
    return (code: code, circleKeyBytes: keyBytes);
  }

  /// Normalizes user input (uppercase, strips spaces and hyphens).
  static String normalize(String rawCode) {
    return rawCode.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
  }

  /// Computes lowercase 64-char SHA-256 hex digest of the normalized code.
  static Future<String> hashCodeForServer(String rawCode) async {
    final normalized = normalize(rawCode);
    if (normalized.length < 8) {
      throw const FormatException('Einladungscode ist zu kurz.');
    }
    final digest = await Sha256().hash(utf8.encode(normalized));
    final buffer = StringBuffer();
    for (final byte in digest.bytes) {
      buffer.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}
