import Foundation

/// Errors thrown while extracting, parsing, or validating a DER `SubjectPublicKeyInfo` or its SHA-256 fingerprint.
public enum SPKIError: Error, LocalizedError, Sendable, Equatable {
  /// The supplied SHA-256 digest did not have the expected 32-byte length.
  case invalidDigestLength(expected: Int, actual: Int)
  /// The DER-encoded certificate or `SubjectPublicKeyInfo` payload was malformed or non-canonical.
  case invalidDER(reason: String)
  /// The `SecKey` could not be converted to a canonical DER `SubjectPublicKeyInfo` (unsupported type, size, or non-exportable).
  case unsupportedPublicKey(reason: String)

  /// A human-readable description of the SPKI error.
  public var errorDescription: String? {
    switch self {
    case .invalidDigestLength(let expected, let actual):
      return "Invalid SPKI SHA-256 digest length: expected \(expected) bytes, got \(actual)."
    case .invalidDER(let reason):
      return "Invalid DER SubjectPublicKeyInfo: \(reason)."
    case .unsupportedPublicKey(let reason):
      return "Unsupported public key for SPKI derivation: \(reason)."
    }
  }
}
