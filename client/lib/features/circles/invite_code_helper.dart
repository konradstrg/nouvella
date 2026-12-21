import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';

/// Generates human-friendly, cryptographically random circle invite codes and
/// computes their SHA-256 hex digest so the plaintext invite code never hits
/// the Supabase database.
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
