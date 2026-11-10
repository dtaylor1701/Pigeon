import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Represents a structured URL path composed of path segments.
public struct URLPath: ExpressibleByArrayLiteral, ExpressibleByStringLiteral, Sendable, Equatable {
  /// The individual path segments.
  public var components: [String]

  /// The joined path string prefixed with `/`.
  public var fullPath: String {
    return "/\(components.joined(separator: "/"))"
  }

  /// Creates a URL path from an array of path segments.
  public init(components: [String]) {
    self.components = components
  }

  /// Creates a URL path from variadic path segments.
  public init(_ components: String...) {
    self.init(components: components)
  }

  /// Creates a URL path from an array literal of path segments.
  public init(arrayLiteral elements: String...) {
    self.init(components: elements)
  }

  /// Creates a URL path from a single string literal segment.
  public init(stringLiteral value: String) {
    self.init(components: [value])
  }
}

extension URLPath {
  /// Concatenates two `URLPath` values.
  public static func + (left: URLPath, right: URLPath) -> URLPath {
    URLPath(components: left.components + right.components)
  }
}
