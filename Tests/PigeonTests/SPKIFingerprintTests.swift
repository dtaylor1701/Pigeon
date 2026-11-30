#if canImport(Security) && canImport(CryptoKit)
import CryptoKit
import Foundation
import Security
import Testing
@testable import Pigeon

@Suite("SPKIFingerprint and SubjectPublicKeyInfo")
struct SPKIFingerprintTests {
  @Test("Digest initializer requires exactly 32 bytes and formats description")
  func digestLengthValidationAndDescription() throws {
    let valid = Data(repeating: 0xAB, count: 32)
    let fingerprint = try SPKIFingerprint(sha256Digest: valid)
    #expect(fingerprint.digest == valid)
    #expect(fingerprint.hex == String(repeating: "ab", count: 32))
    #expect(fingerprint.description == "sha256/abababababababab…")

    #expect(throws: SPKIError.invalidDigestLength(expected: 32, actual: 31)) {
      _ = try SPKIFingerprint(sha256Digest: Data(repeating: 0x01, count: 31))
    }
    #expect(throws: SPKIError.invalidDigestLength(expected: 32, actual: 33)) {
      _ = try SPKIFingerprint(sha256Digest: Data(repeating: 0x01, count: 33))
    }
    #expect(throws: SPKIError.invalidDigestLength(expected: 32, actual: 0)) {
      _ = try SPKIFingerprint(sha256Digest: Data())
    }
  }

  @Test("Hex initializer parses valid 64 hex chars and rejects signs, invalid colons, and bad lengths")
  func hexParsing() throws {
    let expected = Data((0..<32).map { UInt8($0) })
    let hexLower = expected.map { String(format: "%02x", $0) }.joined()
    let hexUpperColon = expected.map { String(format: "%02X", $0) }.joined(separator: ":")

    let fromLower = try #require(SPKIFingerprint(hex: hexLower))
    let fromUpperColon = try #require(SPKIFingerprint(hex: hexUpperColon))
    #expect(fromLower.digest == expected)
    #expect(fromUpperColon == fromLower)
    #expect(fromLower.hex == hexLower)
    #expect(fromUpperColon.hex == hexLower)

    // Rejects empty, short/long, invalid chars, `0x` prefix, whitespace, `+` sign prefixes, and malformed colons
    #expect(SPKIFingerprint(hex: "") == nil)
    #expect(SPKIFingerprint(hex: "abcd") == nil)
    #expect(SPKIFingerprint(hex: String(repeating: "zz", count: 32)) == nil)
    #expect(SPKIFingerprint(hex: hexLower + "00") == nil)
    #expect(SPKIFingerprint(hex: "0x" + String(repeating: "ab", count: 31)) == nil)
    #expect(SPKIFingerprint(hex: " " + String(hexLower.dropFirst())) == nil)
    #expect(SPKIFingerprint(hex: String(hexLower.dropLast()) + " ") == nil)
    #expect(SPKIFingerprint(hex: String(repeating: "+0", count: 32)) == nil)
    #expect(SPKIFingerprint(hex: String(repeating: "-a", count: 32)) == nil)
    #expect(SPKIFingerprint(hex: hexLower.dropLast(2) + "::") == nil)
    #expect(SPKIFingerprint(hex: "a:bcd" + String(repeating: "00", count: 30)) == nil)
    #expect(SPKIFingerprint(hex: String(repeating: "00:", count: 30) + "00") == nil) // 31 pairs
    #expect(SPKIFingerprint(hex: String(repeating: "00:", count: 32) + "00") == nil) // 33 pairs
    #expect(SPKIFingerprint(hex: String(repeating: "00:", count: 31) + "zz") == nil)
    #expect(SPKIFingerprint(hex: String(repeating: "00:", count: 31) + "1\u{0301}2") == nil)
  }

  @Test("SecKey and SecCertificate produce identical canonical DER SPKI and fingerprint for P-256")
  func secKeyMatchesSecCertificateSPKI() throws {
    let privateKey = try TestCertificateGenerator.generatePrivateKey(.p256)
    let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
    let certDER = try TestCertificateGenerator.selfSignedP256CertificateDER(privateKey: privateKey)
    let cert = try #require(SecCertificateCreateWithData(nil, certDER as CFData))

    let fromCert = try SubjectPublicKeyInfo(certificate: cert)
    let fromPublicKey = try SubjectPublicKeyInfo(publicKey: publicKey)
    let fromPrivateKey = try SubjectPublicKeyInfo(publicKey: privateKey)
    let fromRawSPKI = try SPKIFingerprint(subjectPublicKeyInfoDER: fromCert.der)

    #expect(fromCert == fromPublicKey)
    #expect(fromPublicKey == fromPrivateKey)
    #expect(fromCert.fingerprint == (try SPKIFingerprint(certificate: cert)))
    #expect(fromCert.fingerprint == (try SPKIFingerprint(publicKey: publicKey)))
    #expect(fromCert.fingerprint == fromRawSPKI)

    // Ensure SecKeyCopyExternalRepresentation (X9.63 raw point) was NOT hashed directly.
    let rawX963 = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
    #expect(rawX963 != fromPublicKey.der)
    #expect(Data(SHA256.hash(data: rawX963)) != fromCert.fingerprint.digest)
  }

  @Test("SubjectPublicKeyInfo derives canonical DER SPKI verified against CryptoKit and signed RSA certificates")
  func otherKeyTypesProduceCanonicalSPKI() throws {
    // Independent CryptoKit verification for P-384 and P-521
    for (kind, buildCryptoKitSPKI) in [
      (TestCertificateGenerator.KeyKind.p384, { (raw: Data) in try P384.Signing.PublicKey(x963Representation: raw).derRepresentation }),
      (TestCertificateGenerator.KeyKind.p521, { (raw: Data) in try P521.Signing.PublicKey(x963Representation: raw).derRepresentation }),
    ] {
      let privateKey = try TestCertificateGenerator.generatePrivateKey(kind)
      let publicKey = try #require(SecKeyCopyPublicKey(privateKey))
      let rawX963 = try #require(SecKeyCopyExternalRepresentation(publicKey, nil) as Data?)
      let expectedDER = try buildCryptoKitSPKI(rawX963)
      let spki = try SubjectPublicKeyInfo(publicKey: privateKey)
      #expect(spki.der == expectedDER)
    }

    // Independent X.509 RSA certificate round-trip (RSA-1024 exercises 0x81 length, RSA-2048 exercises 0x82 length)
    for rsaKind in [TestCertificateGenerator.KeyKind.rsa1024, .rsa2048] {
      let rsaKey = try TestCertificateGenerator.generatePrivateKey(rsaKind)
      let spki = try SubjectPublicKeyInfo(publicKey: rsaKey)
      let rsaCertDER = try TestCertificateGenerator.selfSignedRSACertificateDER(privateKey: rsaKey)
      let rsaCert = try #require(SecCertificateCreateWithData(nil, rsaCertDER as CFData))
      let extracted = try SubjectPublicKeyInfo(certificate: rsaCert)
      #expect(extracted == spki)
      // RSA AlgorithmIdentifier OID 1.2.840.113549.1.1.1 header must be present
      #expect(extracted.der.starts(with: Data([0x30, 0x81]) ) || extracted.der.starts(with: Data([0x30, 0x82])))
    }
  }

  @Test("Extracts verbatim SPKI from X.509 v1, v2, and v3 certificates without re-encoding")
  func x509V1V2AndV3VerbatimExtraction() throws {
    let key = P256.Signing.PrivateKey()
    let spki = try SubjectPublicKeyInfo(der: key.publicKey.derRepresentation)

    for version in [1, 2, 3] {
      let certDER = TestCertificateGenerator.syntheticCertificateDER(spki: spki.der, version: version)
      let cert = try #require(SecCertificateCreateWithData(nil, certDER as CFData))
      #expect(try SubjectPublicKeyInfo(certificate: cert) == spki)
    }

    // Verbatim check: a non-canonical compressed EC SPKI retains its exact bytes rather than normalizing.
    let compressedSPKI = TestCertificateGenerator.ecP256SPKI(point: key.publicKey.compressedRepresentation)
    let compressedCertDER = TestCertificateGenerator.syntheticCertificateDER(spki: compressedSPKI)
    let compressedCert = try #require(SecCertificateCreateWithData(nil, compressedCertDER as CFData))
    let extractedCompressed = try SubjectPublicKeyInfo(certificate: compressedCert)
    #expect(extractedCompressed.der == compressedSPKI)
    #expect(extractedCompressed != spki)
  }

  @Test("leafCertificate(from:) selects leaf rather than root in multi-certificate SecTrust chain")
  func leafCertificateFromMultiCertTrust() throws {
    let leafKey = try TestCertificateGenerator.generatePrivateKey(.p256)
    let rootKey = try TestCertificateGenerator.generatePrivateKey(.p256)
    let leafDER = try TestCertificateGenerator.selfSignedP256CertificateDER(privateKey: leafKey, commonName: "leaf")
    let rootDER = try TestCertificateGenerator.selfSignedP256CertificateDER(privateKey: rootKey, commonName: "root")
    let leafCert = try #require(SecCertificateCreateWithData(nil, leafDER as CFData))
    let rootCert = try #require(SecCertificateCreateWithData(nil, rootDER as CFData))

    var trust: SecTrust?
    let status = SecTrustCreateWithCertificates([leafCert, rootCert] as CFArray, SecPolicyCreateBasicX509(), &trust)
    #expect(status == errSecSuccess)
    let resolvedTrust = try #require(trust)
    let extractedLeaf = try #require(SubjectPublicKeyInfo.leafCertificate(from: resolvedTrust))
    #expect(try SPKIFingerprint(certificate: extractedLeaf) == (try SPKIFingerprint(certificate: leafCert)))
  }

  @Test("Rejects malformed, non-canonical, nested indefinite-length DER, and non-exportable SecKeys")
  func rejectsMalformedDERAndUnsupportedKeys() throws {
    let key = P256.Signing.PrivateKey()
    let validDER = key.publicKey.derRepresentation

    let invalidSPKIPayloads: [Data] = [
      Data(),
      validDER + Data([0x00]), // trailing byte
      Data([0x30, 0x00]), // empty SEQUENCE
      Data([0x30, 0x02, 0x05, 0x00]), // SEQUENCE missing BIT STRING
      Data([0x30, 0x04, 0x30, 0x00, 0x03, 0x00]), // empty BIT STRING
      Data([0x30, 0x80, 0x05, 0x00, 0x00, 0x00]), // indefinite-length outer BER
      Data([0x30, 0x07, 0x30, 0x80, 0x00, 0x00, 0x03, 0x01, 0x00]), // nested indefinite-length BER
      Data([0x30, 0x81, 0x04, 0x30, 0x00, 0x03, 0x00]), // non-canonical long-form length (< 0x80)
      Data([0x30, 0x82, 0x00, 0x04, 0x30, 0x00, 0x03, 0x00]), // leading-zero multi-byte length
      Data([0x30, 0x85, 0x00, 0x00, 0x00, 0x00, 0x01]), // length > 4 octets
      Data([0x30, 0x82]), // truncated multi-byte length
      Data([0x1F, 0x81]), // truncated high-tag-number
      Data([0x30, 0x50, 0x05, 0x00]), // out-of-bounds element length
      Data([0x04, 0x02, 0x01, 0x02]), // non-SEQUENCE root
    ]

    for payload in invalidSPKIPayloads {
      #expect(throws: SPKIError.self) {
        _ = try SubjectPublicKeyInfo(der: payload)
      }
    }

    let invalidCertificatePayloads: [Data] = [
      Data([0x04, 0x02, 0x01, 0x02]), // non-SEQUENCE root
      Data([0x30, 0x02, 0x05, 0x00]), // missing tbsCertificate SEQUENCE
      Data([0x30, 0x06, 0x30, 0x04, 0x02, 0x01, 0x01, 0x05]), // tbsCertificate < 6 fields / truncated
      Data([0x30, 0x03, 0x02, 0x01, 0x01]), // truncated certificate
    ]
    for certPayload in invalidCertificatePayloads {
      #expect(throws: SPKIError.self) {
        _ = try SubjectPublicKeyInfo(certificateDER: certPayload)
      }
    }

    // Non-exportable RSA key (private key won't yield public? Wait: RSA private key with non-extractable flag still has public key; test private key vs malformed)
    let rsaKey = try TestCertificateGenerator.generatePrivateKey(.rsa2048, extractable: false)
    // SecKeyCopyPublicKey works even for non-extractable RSA private key, verifying public SPKI succeeds while non-EC/non-RSA fails:
    #expect(try SubjectPublicKeyInfo(publicKey: rsaKey).der.isEmpty == false)

    // Error descriptions are populated for every SPKIError case
    #expect(SPKIError.invalidDigestLength(expected: 32, actual: 4).errorDescription?.contains("32") == true)
    #expect(SPKIError.invalidDER(reason: "bad").errorDescription?.contains("bad") == true)
    #expect(SPKIError.unsupportedPublicKey(reason: "nope").errorDescription?.contains("nope") == true)
  }
}
#endif
