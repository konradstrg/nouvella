/// Base exception for all cryptographic and E2EE envelope errors.
class CryptoException implements Exception {
  const CryptoException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() =>
      cause == null ? 'CryptoException: $message' : 'CryptoException: $message ($cause)';
}

/// Thrown when required local device keys are missing from secure storage.
class KeyNotFoundException extends CryptoException {
  const KeyNotFoundException(super.message, [super.cause]);
}

/// Thrown when AEAD authentication fails or keys do not match.
class DecryptionFailedException extends CryptoException {
  const DecryptionFailedException(super.message, [super.cause]);
}

/// Thrown when Ed25519 signature verification fails on a prekey bundle or envelope.
class SignatureVerificationException extends CryptoException {
  const SignatureVerificationException(super.message, [super.cause]);
}

/// Thrown when a peer device's identity public key changed unexpectedly (MITM / reinstall).
class UntrustedPeerKeyException extends CryptoException {
  const UntrustedPeerKeyException(super.message, [super.cause]);
}

/// Thrown when an [EncryptedEnvelope] cannot be parsed or has an unsupported version.
class EnvelopeFormatException extends CryptoException {
  const EnvelopeFormatException(super.message, [super.cause]);
}
