import Foundation

/// Standard HTTP header field names.
public enum HTTPHeaderField: String, Sendable {
  /// The `Content-Type` header field.
  case contentType = "Content-Type"
  /// The `Authorization` header field.
  case authorization = "Authorization"
  /// The `User-Agent` header field.
  case userAgent = "User-Agent"
  /// The `Accept` header field.
  case accept = "Accept"
  /// The `Sec-WebSocket-Protocol` header field.
  case secWebSocketProtocol = "Sec-WebSocket-Protocol"
}
