import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A single HTTP header field-value pair.
public struct HTTPHeader: Sendable, Equatable {
  /// The HTTP header field name.
  public var field: String
  /// The HTTP header value.
  public var value: String

  /// Creates an HTTP header from a typed `HTTPHeaderField` and value.
  public init(field: HTTPHeaderField, value: String) {
    self.field = field.rawValue
    self.value = value
  }

  /// Creates an HTTP header from a custom field name and value.
  public init(field: String, value: String) {
    self.field = field
    self.value = value
  }
}

extension URLRequest {
  /// Appends the given HTTP headers to the request.
  public mutating func add(headers: HTTPHeader...) {
    add(headers: headers)
  }

  /// Appends an array of HTTP headers to the request.
  public mutating func add(headers: [HTTPHeader]) {
    for header in headers {
      self.addValue(header.value, forHTTPHeaderField: header.field)
    }
  }
}
