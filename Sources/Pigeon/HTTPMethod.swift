import Foundation

/// Standard HTTP request methods.
public enum HTTPMethod: String, Sendable {
  /// HTTP `GET` method.
  case get = "GET"
  /// HTTP `POST` method.
  case post = "POST"
  /// HTTP `DELETE` method.
  case delete = "DELETE"
  /// HTTP `PUT` method.
  case put = "PUT"
  /// HTTP `PATCH` method.
  case patch = "PATCH"
}
