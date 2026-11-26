import Foundation

/// Errors thrown by ``WebSocketConnection`` or ``Pigeon/openWebSocket(path:queryItems:headers:protocols:)``.
public enum WebSocketError: Error, LocalizedError, Sendable, Equatable {
  /// Attempted to send, receive, or ping on a WebSocket connection that has already been closed.
  case alreadyClosed
  /// The HTTP upgrade handshake was rejected by the server with a non-101 status code.
  case upgradeRejected(statusCode: Int)
  /// An `Encodable` payload could not be serialized to UTF-8 JSON text.
  case invalidJSONPayload
  /// The constructed WebSocket URL components could not form a valid `URL`.
  case invalidURL

  /// A human-readable description of the WebSocket error.
  public var errorDescription: String? {
    switch self {
    case .alreadyClosed:
      return "WebSocket connection is already closed."
    case .upgradeRejected(let statusCode):
      return "WebSocket upgrade rejected with HTTP status \(statusCode)."
    case .invalidJSONPayload:
      return "Encoded JSON payload is not valid UTF-8 text."
    case .invalidURL:
      return "Unable to construct a valid WebSocket URL."
    }
  }
}
