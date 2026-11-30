import Foundation
import Goose

#if canImport(CryptoKit)
import CryptoKit
#endif

#if canImport(Security)
import Security
#endif

/// A 32-byte SHA-256 digest over a certificate's canonical DER `SubjectPublicKeyInfo`.
///
/// Pinning by SPKI fingerprint survives certificate rotation and re-issuance as long as the underlying public key
/// remains the same.
public struct SPKIFingerprint: Hashable, Sendable, CustomStringConvertible {
  /// The exact byte length of a SHA-256 digest (32 bytes).
  public static let byteCount = 32

  /// The raw 32-byte SHA-256 digest.
  public let digest: Data

  /// Wraps an already-computed 32-byte SHA-256 SPKI digest.
  /// - Throws: ``SPKIError/invalidDigestLength(expected:actual:)`` if `sha256Digest.count != 32`.
  public init(sha256Digest: Data) throws(SPKIError) {
    guard sha256Digest.count == Self.byteCount else {
      throw .invalidDigestLength(expected: Self.byteCount, actual: sha256Digest.count)
    }
    self.digest = sha256Digest
  }

  /// Parses a 64-character hexadecimal SHA-256 digest (case-insensitive; either contiguous or
  /// 32 colon-separated two-digit pairs).
  public init?(hex: String) {
    let contiguousHex: String
    if hex.contains(":") {
      let split = hex.split(separator: ":", omittingEmptySubsequences: false)
      guard split.count == Self.byteCount, split.allSatisfy({ $0.count == 2 }) else {
        return nil
      }
      contiguousHex = split.joined()
    } else {
      contiguousHex = hex
    }

    guard contiguousHex.utf8.count == Self.byteCount * 2,
          let parsed = Data(hexEncoded: contiguousHex),
          parsed.count == Self.byteCount
    else {
      return nil
    }
    self.digest = parsed
  }

  #if canImport(CryptoKit)
  /// Computes the SHA-256 fingerprint of a validated ``SubjectPublicKeyInfo``.
  public init(subjectPublicKeyInfo: SubjectPublicKeyInfo) {
    self.digest = Data(SHA256.hash(data: subjectPublicKeyInfo.der))
  }

  /// Computes the SHA-256 fingerprint from raw DER `SubjectPublicKeyInfo` bytes after validating DER structure.
  public init(subjectPublicKeyInfoDER: Data) throws(SPKIError) {
    let spki = try SubjectPublicKeyInfo(der: subjectPublicKeyInfoDER)
    self.init(subjectPublicKeyInfo: spki)
  }

  #if canImport(Security)
  /// Extracts the verbatim DER `SubjectPublicKeyInfo` from `certificate` and computes its SHA-256 fingerprint.
  public init(certificate: SecCertificate) throws(SPKIError) {
    let spki = try SubjectPublicKeyInfo(certificate: certificate)
    self.init(subjectPublicKeyInfo: spki)
  }

  /// Converts `publicKey` to canonical DER `SubjectPublicKeyInfo` and computes its SHA-256 fingerprint.
  public init(publicKey: SecKey) throws(SPKIError) {
    let spki = try SubjectPublicKeyInfo(publicKey: publicKey)
    self.init(subjectPublicKeyInfo: spki)
  }
  #endif
  #endif

  /// Lowercase 64-character hexadecimal representation of the 32-byte digest.
  public var hex: String {
    digest.hexEncodedString
  }

  /// A shortened `sha256/<16-hex-prefix>…` summary suitable for logs and diagnostics.
  public var description: String {
    "sha256/\(hex.prefix(16))…"
  }
}
