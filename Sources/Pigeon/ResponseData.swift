import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Encapsulates the HTTP response metadata and raw body data received from a request.
public struct ResponseData: Sendable {
  /// The HTTP response metadata containing status code and header fields.
  public let response: HTTPURLResponse

  /// The raw payload bytes received in the response body.
  public let data: Data

  /// Initializes a new response data container.
  /// - Parameters:
  ///   - response: The HTTP URL response.
  ///   - data: The raw data bytes.
  public init(response: HTTPURLResponse, data: Data) {
    self.response = response
    self.data = data
  }

  /// Decodes a Decodable model from the response data body.
  /// - Parameter decoder: The JSONDecoder instance to use (defaults to a standard JSONDecoder).
  /// - Returns: The decoded model.
  public func decode<T: Decodable>(using decoder: JSONDecoder = JSONDecoder()) throws -> T {
    try decoder.decode(T.self, from: data)
  }

  /// Decodes a custom error payload from the response data body.
  /// - Parameter decoder: The JSONDecoder instance to use (defaults to a standard JSONDecoder).
  /// - Returns: The decoded error model.
  public func decodeError<T: Decodable>(using decoder: JSONDecoder = JSONDecoder()) throws -> T {
    try decode(using: decoder)
  }
}
