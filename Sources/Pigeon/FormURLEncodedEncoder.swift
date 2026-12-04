import Foundation
import Goose

/// Encodes `[String: String]` dictionaries and `Encodable` values into
/// `application/x-www-form-urlencoded` UTF-8 bytes using `String.addingQueryValueEncoding()`.
public struct FormURLEncodedEncoder: Sendable {
  /// Creates a new `FormURLEncodedEncoder`.
  public init() {}

  /// Encodes a `[String: String]` dictionary into sorted `key=value&...` UTF-8 bytes.
  public func encode(_ fields: [String: String]) -> Data {
    let encodedString = fields.keys.sorted().map { key in
      let value = fields[key] ?? ""
      return "\(key.addingQueryValueEncoding())=\(value.addingQueryValueEncoding())"
    }.joined(separator: "&")
    return Data(encodedString.utf8)
  }

  /// Encodes an arbitrary `Encodable` value into sorted `key=value&...` UTF-8 bytes.
  public func encode<T: Encodable>(_ value: T, jsonEncoder: JSONEncoder = JSONEncoder()) throws -> Data {
    if let dict = value as? [String: String] {
      return encode(dict)
    }
    let jsonData = try jsonEncoder.encode(value)
    let jsonObject = try JSONSerialization.jsonObject(with: jsonData, options: [.fragmentsAllowed])
    guard let topLevelDict = jsonObject as? [String: Any] else {
      throw EncodingError.invalidValue(
        value,
        EncodingError.Context(
          codingPath: [],
          debugDescription: "FormURLEncodedEncoder requires a keyed object or dictionary at the top level."
        )
      )
    }
    var flattened: [String: String] = [:]
    Self.flatten(topLevelDict, prefix: nil, into: &flattened)
    return encode(flattened)
  }

  private static func flatten(_ value: Any, prefix: String?, into output: inout [String: String]) {
    if let dict = value as? [String: Any] {
      for (key, nestedValue) in dict {
        let nextPrefix = prefix.map { "\($0)[\(key)]" } ?? key
        flatten(nestedValue, prefix: nextPrefix, into: &output)
      }
      return
    }

    if let array = value as? [Any] {
      for (index, element) in array.enumerated() {
        let nextPrefix = prefix.map { "\($0)[\(index)]" } ?? "\(index)"
        flatten(element, prefix: nextPrefix, into: &output)
      }
      return
    }

    guard let key = prefix else { return }
    if value is NSNull {
      return
    } else if let stringValue = value as? String {
      output[key] = stringValue
    } else if let numberValue = value as? NSNumber {
      if Self.isBoolean(numberValue) {
        output[key] = numberValue.boolValue ? "true" : "false"
      } else {
        output[key] = numberValue.stringValue
      }
    } else {
      output[key] = "\(value)"
    }
  }

  private static func isBoolean(_ number: NSNumber) -> Bool {
    #if canImport(CoreFoundation) && !os(Linux)
      return CFGetTypeID(number) == CFBooleanGetTypeID()
    #else
      return type(of: number) == type(of: NSNumber(value: true))
    #endif
  }
}
