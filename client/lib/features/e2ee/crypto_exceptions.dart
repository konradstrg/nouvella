/// Base exception for all cryptographic and E2EE envelope errors.
class CryptoException implements Exception {
  const CryptoException(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null
      ? 'CryptoException: $message'
      : 'CryptoException: $message ($cause)';
}

/// Thrown when a circle's local AES-256 key is missing from secure storage.
class KeyNotFoundException extends CryptoException {
  const KeyNotFoundException(super.message, [super.cause]);
}

/// Thrown when AEAD authentication fails or keys do not match.
class DecryptionFailedException extends CryptoException {
  const DecryptionFailedException(super.message, [super.cause]);
}

/// Thrown when an [EncryptedEnvelope] cannot be parsed or has an unsupported version.
class EnvelopeFormatException extends CryptoException {
  const EnvelopeFormatException(super.message, [super.cause]);
}
