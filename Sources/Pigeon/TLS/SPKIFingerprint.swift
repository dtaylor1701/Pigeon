import Foundation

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
    let pairs: [Substring]
    if hex.contains(":") {
      let split = hex.split(separator: ":", omittingEmptySubsequences: false)
      guard split.count == Self.byteCount, split.allSatisfy({ $0.count == 2 }) else {
        return nil
      }
      pairs = split
    } else {
      guard hex.count == Self.byteCount * 2 else {
        return nil
      }
      var chunks: [Substring] = []
      chunks.reserveCapacity(Self.byteCount)
      var idx = hex.startIndex
      while idx < hex.endIndex {
        let next = hex.index(idx, offsetBy: 2)
        chunks.append(hex[idx..<next])
        idx = next
      }
      pairs = chunks
    }

    var bytes: [UInt8] = []
    bytes.reserveCapacity(Self.byteCount)
    for pair in pairs {
      var iterator = pair.utf8.makeIterator()
      guard let hiChar = iterator.next(),
            let loChar = iterator.next(),
            iterator.next() == nil,
            let hi = Self.hexNibble(hiChar),
            let lo = Self.hexNibble(loChar)
      else {
        return nil
      }
      bytes.append((hi << 4) | lo)
    }
    self.digest = Data(bytes)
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
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Self.byteCount * 2)
    for byte in digest {
      bytes.append(Self.lowercaseHexDigits[Int(byte >> 4)])
      bytes.append(Self.lowercaseHexDigits[Int(byte & 0x0F)])
    }
    return String(decoding: bytes, as: UTF8.self)
  }

  /// A shortened `sha256/<16-hex-prefix>…` summary suitable for logs and diagnostics.
  public var description: String {
    "sha256/\(hex.prefix(16))…"
  }

  private static let lowercaseHexDigits: [UInt8] = Array("0123456789abcdef".utf8)

  private static func hexNibble(_ utf8Byte: UInt8) -> UInt8? {
    switch utf8Byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"):
      return utf8Byte - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"):
      return utf8Byte - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"):
      return utf8Byte - UInt8(ascii: "A") + 10
    default:
      return nil
    }
  }
}
