import Foundation

/// A `Sendable` WebSocket frame payload sent or received over a ``WebSocketConnection``.
public enum WebSocketMessage: Sendable, Equatable {
  /// A UTF-8 text WebSocket frame.
  case text(String)
  /// A binary WebSocket frame.
  case data(Data)

  /// Raw UTF-8 bytes for `.text` or raw payload bytes for `.data`.
  var utf8Data: Data {
    switch self {
    case .text(let string):
      return Data(string.utf8)
    case .data(let data):
      return data
    }
  }
}
