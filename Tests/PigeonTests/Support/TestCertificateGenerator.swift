#if canImport(Security) && canImport(CryptoKit)
import CryptoKit
import Foundation
import Security
@testable import Pigeon

/// Generates ephemeral in-memory keys and X.509 DER certificates for Pigeon TLS tests without Keychain items or
/// external dependencies.
enum TestCertificateGenerator {
  enum KeyKind {
    case p256
    case p384
    case p521
    case rsa1024
    case rsa2048
  }

  /// Generates an ephemeral in-memory private key.
  static func generatePrivateKey(_ kind: KeyKind = .p256, extractable: Bool = true) throws -> SecKey {
    let privateAttrs: [String: Any] = [
      kSecAttrIsPermanent as String: false,
      kSecAttrIsExtractable as String: extractable,
    ]
    let attributes: [String: Any]
    switch kind {
    case .p256:
      attributes = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits as String: 256,
        kSecPrivateKeyAttrs as String: privateAttrs,
      ]
    case .p384:
      attributes = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits as String: 384,
        kSecPrivateKeyAttrs as String: privateAttrs,
      ]
    case .p521:
      attributes = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeySizeInBits as String: 521,
        kSecPrivateKeyAttrs as String: privateAttrs,
      ]
    case .rsa1024:
      attributes = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeySizeInBits as String: 1024,
        kSecPrivateKeyAttrs as String: privateAttrs,
      ]
    case .rsa2048:
      attributes = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeySizeInBits as String: 2048,
        kSecPrivateKeyAttrs as String: privateAttrs,
      ]
    }
    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
      throw error?.takeRetainedValue() as Error? ?? NSError(domain: "TestCertificateGenerator", code: 1)
    }
    return key
  }

  /// Builds and signs a self-signed X.509 v3 leaf certificate for a P-256 private key, suitable for TLS 1.3.
  static func selfSignedP256CertificateDER(
    privateKey: SecKey,
    commonName: String = "localhost"
  ) throws -> Data {
    let spki = try SubjectPublicKeyInfo(publicKey: privateKey).der
    let sigAlg = sequence(oid([1, 2, 840, 10045, 4, 3, 2])) // ecdsa-with-SHA256
    return try buildAndSignV3Certificate(
      spki: spki,
      sigAlg: sigAlg,
      signingKey: privateKey,
      algorithm: .ecdsaSignatureMessageX962SHA256,
      commonName: commonName
    )
  }

  /// Builds and signs a self-signed X.509 v3 certificate for an RSA private key.
  static func selfSignedRSACertificateDER(
    privateKey: SecKey,
    commonName: String = "rsa-test"
  ) throws -> Data {
    let spki = try SubjectPublicKeyInfo(publicKey: privateKey).der
    // sha256WithRSAEncryption (1.2.840.113549.1.1.11) + NULL
    let sigAlg = sequence(oid([1, 2, 840, 113549, 1, 1, 11]) + [0x05, 0x00])
    return try buildAndSignV3Certificate(
      spki: spki,
      sigAlg: sigAlg,
      signingKey: privateKey,
      algorithm: .rsaSignatureMessagePKCS1v15SHA256,
      commonName: commonName
    )
  }

  /// Builds a minimal X.509 certificate (v1, v2, or v3) wrapping arbitrary SPKI DER bytes for parser tests.
  static func syntheticCertificateDER(spki: Data, version: Int = 3) -> Data {
    let sigAlg = sequence(oid([1, 2, 840, 10045, 4, 3, 2]))
    let name = sequence(set(sequence(oid([2, 5, 4, 3]) + tlv(0x0C, Array("test".utf8)))))
    let validity = sequence(tlv(0x17, Array("200101000000Z".utf8)) + tlv(0x17, Array("400101000000Z".utf8)))
    let versionField: [UInt8]
    switch version {
    case 1:
      versionField = []
    case 2:
      versionField = tlv(0xA0, tlv(0x02, [0x01]))
    default:
      versionField = tlv(0xA0, tlv(0x02, [0x02]))
    }
    let tbs = sequence(versionField + tlv(0x02, [0x01]) + sigAlg + name + validity + name + Array(spki))
    return Data(sequence(tbs + sigAlg + tlv(0x03, [0x00, 0x30, 0x06, 0x02, 0x01, 0x01, 0x02, 0x01, 0x01])))
  }

  /// Builds an EC SPKI with an arbitrary point payload (e.g., compressed point) for non-canonical tests.
  static func ecP256SPKI(point: Data) -> Data {
    Data(
      sequence(
        sequence(oid([1, 2, 840, 10045, 2, 1]) + oid([1, 2, 840, 10045, 3, 1, 7]))
          + tlv(0x03, [0x00] + Array(point))
      )
    )
  }

  #if os(macOS)
  static func makeSelfSignedIdentity(commonName: String = "localhost") throws -> (
    identity: SecIdentity,
    certificate: SecCertificate,
    privateKey: SecKey
  ) {
    let key = try generatePrivateKey(.p256)
    let certDER = try selfSignedP256CertificateDER(privateKey: key, commonName: commonName)
    guard let cert = SecCertificateCreateWithData(nil, certDER as CFData),
          let identity = SecIdentityCreate(nil, cert, key)
    else {
      throw NSError(domain: "TestCertificateGenerator", code: 4)
    }
    return (identity, cert, key)
  }
  #endif

  // MARK: - Minimal ASN.1 DER Helpers

  private static func buildAndSignV3Certificate(
    spki: Data,
    sigAlg: [UInt8],
    signingKey: SecKey,
    algorithm: SecKeyAlgorithm,
    commonName: String
  ) throws -> Data {
    let name = sequence(set(sequence(oid([2, 5, 4, 3]) + tlv(0x0C, Array(commonName.utf8)))))
    let validity = sequence(tlv(0x17, Array("200101000000Z".utf8)) + tlv(0x17, Array("400101000000Z".utf8)))
    let version = tlv(0xA0, tlv(0x02, [0x02])) // v3

    let basicConstraints = extensionDER(oid: [2, 5, 29, 19], critical: true, value: sequence([]))
    let keyUsage = extensionDER(oid: [2, 5, 29, 15], critical: true, value: tlv(0x03, [0x07, 0x80]))
    let eku = extensionDER(
      oid: [2, 5, 29, 37],
      critical: false,
      value: sequence(oid([1, 3, 6, 1, 5, 5, 7, 3, 1]) + oid([1, 3, 6, 1, 5, 5, 7, 3, 2]))
    )
    let san = extensionDER(
      oid: [2, 5, 29, 17],
      critical: false,
      value: sequence(tlv(0x82, Array("localhost".utf8)) + tlv(0x87, [127, 0, 0, 1]))
    )
    let extensions = tlv(0xA3, sequence(basicConstraints + keyUsage + eku + san))

    let serialBytes: [UInt8] = [0x01, UInt8.random(in: 1...127), UInt8.random(in: 0...255), UInt8.random(in: 1...255)]
    let tbs = sequence(version + tlv(0x02, serialBytes) + sigAlg + name + validity + name + Array(spki) + extensions)

    var signError: Unmanaged<CFError>?
    guard let signature = SecKeyCreateSignature(
      signingKey,
      algorithm,
      Data(tbs) as CFData,
      &signError
    ) as Data? else {
      throw signError?.takeRetainedValue() as Error? ?? NSError(domain: "TestCertificateGenerator", code: 3)
    }
    return Data(sequence(tbs + sigAlg + tlv(0x03, [0x00] + Array(signature))))
  }

  private static func extensionDER(oid oidArcs: [UInt], critical: Bool, value: [UInt8]) -> [UInt8] {
    var inner = oid(oidArcs)
    if critical {
      inner += tlv(0x01, [0xFF])
    }
    inner += tlv(0x04, value)
    return sequence(inner)
  }

  private static func sequence(_ content: [UInt8]) -> [UInt8] { tlv(0x30, content) }
  private static func set(_ content: [UInt8]) -> [UInt8] { tlv(0x31, content) }

  private static func oid(_ arcs: [UInt]) -> [UInt8] {
    var body: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
    for arc in arcs.dropFirst(2) {
      var chunk: [UInt8] = [UInt8(arc & 0x7F)]
      var rest = arc >> 7
      while rest > 0 {
        chunk.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
        rest >>= 7
      }
      body += chunk
    }
    return tlv(0x06, body)
  }

  private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
    let count = content.count
    let length: [UInt8]
    if count < 0x80 {
      length = [UInt8(count)]
    } else if count < 0x100 {
      length = [0x81, UInt8(count)]
    } else {
      length = [0x82, UInt8(count >> 8), UInt8(count & 0xFF)]
    }
    return [tag] + length + content
  }
}
#endif
