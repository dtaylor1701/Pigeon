import Foundation

/// Represents an HTTP `Authorization` header credential.
public enum HTTPAuthorization: Sendable, Equatable {
  /// Basic authentication with a username and password.
  case basic(username: String, password: String)
  /// Bearer token authentication.
  case bearer(token: String)
  /// Custom authorization header value.
  case other(value: String)

  /// The formatted value for the `Authorization` HTTP header.
  public var headerValue: String? {
    switch self {
    case .basic(let username, let password):
      let data = String(format: "%@:%@", username, password).data(using: String.Encoding.utf8)
      guard let encoded = data?.base64EncodedString() else { return nil }
      return "Basic \(encoded)"
    case .bearer(let token):
      return "Bearer \(token)"
    case .other(let value):
      return value
    }
  }
}

extension HTTPAuthorization: HTTPHeaderConvertable {
  /// Converts this authorization value into an `HTTPHeader`.
  public func asHTTPHeader() -> HTTPHeader? {
    guard let value = headerValue else { return nil }
    return HTTPHeader(field: .authorization, value: value)
  }
}
