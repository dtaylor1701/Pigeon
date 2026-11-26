import Foundation

#if canImport(CryptoKit)
import CryptoKit
#endif

#if canImport(Security)
import Security
#endif

/// A validated DER-encoded X.509 `SubjectPublicKeyInfo` (RFC 5280 §4.1).
///
/// Extracting SPKI from a `SecCertificate` reads the certificate's `subjectPublicKeyInfo` bytes verbatim without
/// re-encoding, and deriving SPKI from a `SecKey` converts raw key representations (such as EC X9.63 points from
/// `SecKeyCopyExternalRepresentation`) into canonical DER `SubjectPublicKeyInfo`.
public struct SubjectPublicKeyInfo: Hashable, Sendable {
  /// The canonical DER-encoded `SubjectPublicKeyInfo` bytes.
  public let der: Data

  /// Wraps raw DER bytes after verifying they form a canonical `SubjectPublicKeyInfo` `SEQUENCE`
  /// (`SEQUENCE { algorithm SEQUENCE, subjectPublicKey BIT STRING }`).
  /// - Throws: ``SPKIError/invalidDER(reason:)`` when empty, malformed, indefinite-length, or containing trailing bytes.
  public init(der: Data) throws(SPKIError) {
    let element = try DERReader.parseSingleElement(der)
    try DERReader.validateSubjectPublicKeyInfo(element)
    self.der = der
  }

  /// Extracts the verbatim DER `SubjectPublicKeyInfo` from an X.509 v1/v2/v3 certificate.
  /// - Throws: ``SPKIError/invalidDER(reason:)`` when the certificate is malformed or lacks a valid `subjectPublicKeyInfo`.
  public init(certificateDER: Data) throws(SPKIError) {
    let certificate = try DERReader.parseSingleElement(certificateDER)
    guard certificate.tag == DERReader.sequenceTag else {
      throw .invalidDER(reason: "certificate root must be a SEQUENCE")
    }
    let topChildren = try DERReader.parseChildren(of: certificate)
    guard let tbs = topChildren.first, tbs.tag == DERReader.sequenceTag else {
      throw .invalidDER(reason: "missing tbsCertificate SEQUENCE")
    }
    var tbsFields = try DERReader.parseChildren(of: tbs)
    if tbsFields.first?.tag == DERReader.explicitVersionTag {
      tbsFields.removeFirst()
    }
    // RFC 5280 TBSCertificate after optional [0] version:
    // 0: serialNumber, 1: signature, 2: issuer, 3: validity, 4: subject, 5: subjectPublicKeyInfo
    guard tbsFields.count >= 6 else {
      throw .invalidDER(reason: "tbsCertificate has fewer than 6 fields")
    }
    let spkiField = tbsFields[5]
    try DERReader.validateSubjectPublicKeyInfo(spkiField)
    self.der = Data(spkiField.encodedBytes)
  }

  #if canImport(Security)
  /// Extracts the verbatim DER `SubjectPublicKeyInfo` from a `SecCertificate`.
  /// - Throws: ``SPKIError/invalidDER(reason:)`` when the certificate DER cannot be parsed.
  public init(certificate: SecCertificate) throws(SPKIError) {
    let data = SecCertificateCopyData(certificate) as Data
    try self.init(certificateDER: data)
  }

  /// Returns the leaf certificate from `trust`, if present.
  public static func leafCertificate(from trust: SecTrust) -> SecCertificate? {
    (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
  }

  #if canImport(CryptoKit)
  /// Derives the canonical DER `SubjectPublicKeyInfo` from a public or private `SecKey`.
  ///
  /// Unlike `SecKeyCopyExternalRepresentation` (which returns a raw X9.63 point for EC keys or PKCS#1 bytes for RSA),
  /// this produces the full `SubjectPublicKeyInfo` `SEQUENCE` matching `SecCertificate` and OpenSSL SPKI hashes.
  /// - Throws: ``SPKIError/unsupportedPublicKey(reason:)`` or ``SPKIError/invalidDER(reason:)``.
  public init(publicKey key: SecKey) throws(SPKIError) {
    guard let initialAttributes = SecKeyCopyAttributes(key) as? [String: Any] else {
      throw .unsupportedPublicKey(reason: "unable to read SecKey attributes")
    }

    let publicSecKey: SecKey
    let attributes: [String: Any]
    if initialAttributes[kSecAttrKeyClass as String] as? String == kSecAttrKeyClassPrivate as String {
      guard let derivedPublic = SecKeyCopyPublicKey(key),
            let derivedAttributes = SecKeyCopyAttributes(derivedPublic) as? [String: Any]
      else {
        throw .unsupportedPublicKey(reason: "unable to derive public SecKey from private key")
      }
      publicSecKey = derivedPublic
      attributes = derivedAttributes
    } else {
      publicSecKey = key
      attributes = initialAttributes
    }

    var cfError: Unmanaged<CFError>?
    guard let externalRep = SecKeyCopyExternalRepresentation(publicSecKey, &cfError) as Data? else {
      let detail = cfError?.takeRetainedValue().localizedDescription ?? "unknown error"
      throw .unsupportedPublicKey(reason: "public key is not exportable (\(detail))")
    }

    let keyType = attributes[kSecAttrKeyType as String] as? String
    let keyBits = (attributes[kSecAttrKeySizeInBits as String] as? NSNumber)?.intValue

    if keyType == kSecAttrKeyTypeECSECPrimeRandom as String {
      do {
        switch keyBits {
        case 256:
          self.der = try P256.Signing.PublicKey(x963Representation: externalRep).derRepresentation
        case 384:
          self.der = try P384.Signing.PublicKey(x963Representation: externalRep).derRepresentation
        case 521:
          self.der = try P521.Signing.PublicKey(x963Representation: externalRep).derRepresentation
        default:
          throw SPKIError.unsupportedPublicKey(reason: "unsupported EC key size \(keyBits ?? 0)")
        }
      } catch let error as SPKIError {
        throw error
      } catch {
        throw .unsupportedPublicKey(reason: "invalid EC X9.63 public key representation")
      }
    } else if keyType == kSecAttrKeyTypeRSA as String {
      // SecKeyCopyExternalRepresentation for RSA public keys returns PKCS#1 RSAPublicKey DER.
      let pkcs1 = try DERReader.parseSingleElement(externalRep)
      guard pkcs1.tag == DERReader.sequenceTag else {
        throw .unsupportedPublicKey(reason: "RSA external representation is not a DER SEQUENCE")
      }
      try DERReader.validateRecursively(pkcs1)
      self.der = DERWriter.rsaSubjectPublicKeyInfo(pkcs1PublicKey: externalRep)
    } else {
      throw .unsupportedPublicKey(reason: "unsupported key type \(keyType ?? "unknown")")
    }
  }
  #endif
  #endif

  #if canImport(CryptoKit)
  /// The SHA-256 fingerprint of this `SubjectPublicKeyInfo`.
  public var fingerprint: SPKIFingerprint {
    SPKIFingerprint(subjectPublicKeyInfo: self)
  }
  #endif
}

// MARK: - Minimal Canonical DER Reader & Writer

private enum DERReader {
  static let bitStringTag: UInt8 = 0x03
  static let sequenceTag: UInt8 = 0x30
  static let explicitVersionTag: UInt8 = 0xA0

  struct Element {
    let tag: UInt8
    let isConstructed: Bool
    let encodedBytes: ArraySlice<UInt8>
    let contentBytes: ArraySlice<UInt8>
  }

  static func parseSingleElement(_ data: Data) throws(SPKIError) -> Element {
    let bytes = Array(data)
    guard !bytes.isEmpty else {
      throw .invalidDER(reason: "empty input")
    }
    var offset = bytes.startIndex
    let element = try readElement(from: bytes[...], offset: &offset)
    guard offset == bytes.endIndex else {
      throw .invalidDER(reason: "trailing bytes after DER element")
    }
    return element
  }

  static func parseChildren(of element: Element) throws(SPKIError) -> [Element] {
    var offset = element.contentBytes.startIndex
    var children: [Element] = []
    while offset < element.contentBytes.endIndex {
      let child = try readElement(from: element.contentBytes, offset: &offset)
      children.append(child)
    }
    return children
  }

  static func validateSubjectPublicKeyInfo(_ element: Element) throws(SPKIError) {
    guard element.tag == sequenceTag else {
      throw .invalidDER(reason: "subjectPublicKeyInfo must be a SEQUENCE")
    }
    let children = try parseChildren(of: element)
    guard children.count == 2 else {
      throw .invalidDER(reason: "subjectPublicKeyInfo must have 2 elements (algorithm and subjectPublicKey)")
    }
    guard children[0].tag == sequenceTag else {
      throw .invalidDER(reason: "AlgorithmIdentifier must be a SEQUENCE")
    }
    guard children[1].tag == bitStringTag, !children[1].contentBytes.isEmpty else {
      throw .invalidDER(reason: "subjectPublicKey must be a non-empty BIT STRING")
    }
    try validateRecursively(children[0])
  }

  static func validateRecursively(_ element: Element) throws(SPKIError) {
    guard element.isConstructed else { return }
    let children = try parseChildren(of: element)
    for child in children {
      try validateRecursively(child)
    }
  }

  private static func readElement(
    from slice: ArraySlice<UInt8>,
    offset: inout Int
  ) throws(SPKIError) -> Element {
    let start = offset
    guard offset < slice.endIndex else {
      throw .invalidDER(reason: "unexpected end of DER input")
    }

    let firstTagByte = slice[offset]
    let isConstructed = (firstTagByte & 0x20) != 0
    offset += 1

    if (firstTagByte & 0x1F) == 0x1F {
      // High-tag-number form: keep advancing until the continuation bit clears.
      var tagOctets = 0
      while true {
        guard offset < slice.endIndex else {
          throw .invalidDER(reason: "truncated high-tag-number DER tag")
        }
        let byte = slice[offset]
        offset += 1
        tagOctets += 1
        if tagOctets > 4 {
          throw .invalidDER(reason: "DER tag exceeds supported size")
        }
        if (byte & 0x80) == 0 {
          break
        }
      }
    }

    guard offset < slice.endIndex else {
      throw .invalidDER(reason: "truncated DER length")
    }

    let lengthByte = slice[offset]
    offset += 1

    let contentLength: Int
    if lengthByte < 0x80 {
      contentLength = Int(lengthByte)
    } else if lengthByte == 0x80 {
      throw .invalidDER(reason: "indefinite-length BER encoding is not allowed")
    } else {
      let octets = Int(lengthByte & 0x7F)
      guard octets > 0, octets <= 4 else {
        throw .invalidDER(reason: "unsupported DER length octet count \(octets)")
      }
      guard offset + octets <= slice.endIndex else {
        throw .invalidDER(reason: "truncated multi-byte DER length")
      }
      if slice[offset] == 0x00 {
        throw .invalidDER(reason: "non-canonical leading zero in DER length")
      }
      var decoded: UInt64 = 0
      for _ in 0..<octets {
        decoded = (decoded << 8) | UInt64(slice[offset])
        offset += 1
      }
      if decoded < 0x80 {
        throw .invalidDER(reason: "non-canonical long-form DER length")
      }
      let remaining = UInt64(slice.endIndex - offset)
      guard decoded <= remaining, let exactLength = Int(exactly: decoded) else {
        throw .invalidDER(reason: "DER element extends beyond input bounds")
      }
      contentLength = exactLength
    }

    guard offset + contentLength <= slice.endIndex else {
      throw .invalidDER(reason: "DER element extends beyond input bounds")
    }

    let contentStart = offset
    let contentEnd = offset + contentLength
    offset = contentEnd

    return Element(
      tag: firstTagByte,
      isConstructed: isConstructed,
      encodedBytes: slice[start..<contentEnd],
      contentBytes: slice[contentStart..<contentEnd]
    )
  }
}

private enum DERWriter {
  // AlgorithmIdentifier ::= SEQUENCE { rsaEncryption (1.2.840.113549.1.1.1), NULL }
  private static let rsaAlgorithmIdentifier: [UInt8] = [
    0x30, 0x0D,
    0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01,
    0x05, 0x00,
  ]

  static func rsaSubjectPublicKeyInfo(pkcs1PublicKey: Data) -> Data {
    let bitString = tlv(tag: 0x03, content: [0x00] + Array(pkcs1PublicKey))
    return Data(tlv(tag: 0x30, content: rsaAlgorithmIdentifier + bitString))
  }

  private static func tlv(tag: UInt8, content: [UInt8]) -> [UInt8] {
    [tag] + encodedLength(content.count) + content
  }

  private static func encodedLength(_ count: Int) -> [UInt8] {
    if count < 0x80 {
      return [UInt8(count)]
    }
    var bytes: [UInt8] = []
    var remaining = count
    while remaining > 0 {
      bytes.insert(UInt8(remaining & 0xFF), at: 0)
      remaining >>= 8
    }
    return [0x80 | UInt8(bytes.count)] + bytes
  }
}
