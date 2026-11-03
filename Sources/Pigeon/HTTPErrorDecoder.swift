import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Decodes custom error types from failed HTTP responses (status >= 300).
public protocol HTTPErrorDecoder: Sendable {
  /// Attempts to decode a domain-specific error from the received response data.
  /// - Parameter responseData: The HTTP response and raw body data.
  /// - Returns: A decoded error if applicable, or `nil` to fallback to default error handling.
  func decodeError(from responseData: ResponseData) throws -> (any Error)?
}
