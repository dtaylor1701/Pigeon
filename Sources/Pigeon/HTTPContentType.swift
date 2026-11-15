import Foundation

/// Standard HTTP `Content-Type` media types.
public enum HTTPContentType: String, Sendable {
  /// JSON payload (`application/json`).
  case json = "application/json"
  /// URL-encoded form payload (`application/x-www-form-urlencoded`).
  case formURLEncoded = "application/x-www-form-urlencoded"

  /// Alias for `.formURLEncoded` (`application/x-www-form-urlencoded`).
  public static let urlEncodedForm: HTTPContentType = .formURLEncoded
}

extension HTTPContentType: HTTPHeaderConvertable {
  /// Converts this content type into a `Content-Type` `HTTPHeader`.
  public func asHTTPHeader() -> HTTPHeader? {
    HTTPHeader(field: .contentType, value: self.rawValue)
  }
}
