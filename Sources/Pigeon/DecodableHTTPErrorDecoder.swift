import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A ready-to-use HTTPErrorDecoder that automatically decodes JSON error responses conforming to `Decodable & Error`.
public struct DecodableHTTPErrorDecoder<E: Error & Decodable & Sendable>: HTTPErrorDecoder, Sendable {
  public var decoder: JSONDecoder

  public init(decoder: JSONDecoder = JSONDecoder()) {
    self.decoder = decoder
  }

  public func decodeError(from responseData: ResponseData) throws -> (any Error)? {
    try? responseData.decode(using: decoder) as E
  }
}
