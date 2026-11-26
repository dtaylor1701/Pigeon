#if !canImport(FoundationNetworking)
import Crow
import Foundation
import Goose

/// An actor-isolated, typed WebSocket connection built on `URLSessionWebSocketTask`.
///
/// Supports concurrent `send` and `receive` operations (because actor reentrancy allows `send` and `close` to
/// execute while `receive` awaits network I/O), typed `Codable` JSON serialization outside actor isolation,
/// `AsyncThrowingStream` message iteration, and deterministic task cancellation in ``close(code:reason:)`` and
/// `deinit`.
public actor WebSocketConnection {
  private let task: URLSessionWebSocketTask
  private var isStarted = false
  private var isClosed = false

  /// Wraps an existing `URLSessionWebSocketTask`.
  public init(task: URLSessionWebSocketTask) {
    self.task = task
  }

  /// Creates a WebSocket connection for `url` on `session`.
  public init(session: URLSession, url: URL, protocols: [String] = []) {
    if protocols.isEmpty {
      self.task = session.webSocketTask(with: url)
    } else {
      self.task = session.webSocketTask(with: url, protocols: protocols)
    }
  }

  /// Creates a WebSocket connection for `request` on `session`.
  public init(session: URLSession, request: URLRequest) {
    self.task = session.webSocketTask(with: request)
  }

  deinit {
    task.cancel(with: .normalClosure, reason: nil)
  }

  /// The HTTP upgrade response received for the underlying WebSocket task, if available.
  public var httpResponse: HTTPURLResponse? {
    task.response as? HTTPURLResponse
  }

  /// The WebSocket close code reported by the underlying task.
  public var closeCode: URLSessionWebSocketTask.CloseCode {
    task.closeCode
  }

  /// The WebSocket close reason reported by the underlying task.
  public var closeReason: Data? {
    task.closeReason
  }

  /// Starts the underlying `URLSessionWebSocketTask` if it has not yet been started and is not closed.
  public func connect() throws {
    guard !isClosed else {
      throw WebSocketError.alreadyClosed
    }
    if !isStarted {
      isStarted = true
      task.resume()
    }
  }

  /// Sends a raw ``WebSocketMessage`` frame.
  public func send(_ message: WebSocketMessage) async throws {
    try ensureOpenAndStarted()
    let rawMessage: URLSessionWebSocketTask.Message
    switch message {
    case .text(let string):
      rawMessage = .string(string)
    case .data(let data):
      rawMessage = .data(data)
    }
    do {
      try await task.send(rawMessage)
    } catch {
      throw mapTaskError(error)
    }
  }

  /// Sends a UTF-8 text frame.
  public func send(text: String) async throws {
    try await send(.text(text))
  }

  /// Sends a binary data frame.
  public func send(data: Data) async throws {
    try await send(.data(data))
  }

  /// Encodes `value` as a UTF-8 JSON text frame outside actor isolation and sends it.
  public nonisolated func send<Body: Encodable>(
    _ value: Body,
    encoder: JSONEncoder = JSONEncoder()
  ) async throws {
    let encoded = try encoder.encode(value)
    guard let jsonText = String(data: encoded, encoding: .utf8) else {
      throw WebSocketError.invalidJSONPayload
    }
    try await send(text: jsonText)
  }

  /// Awaits and returns the next ``WebSocketMessage`` from the server.
  public func receive() async throws -> WebSocketMessage {
    try ensureOpenAndStarted()
    do {
      let rawMessage = try await task.receive()
      switch rawMessage {
      case .string(let text):
        return .text(text)
      case .data(let data):
        return .data(data)
      @unknown default:
        Crow.warning("Received unknown URLSessionWebSocketTask.Message case; dropping frame")
        return try await receive()
      }
    } catch {
      throw mapTaskError(error)
    }
  }

  /// Awaits the next message and decodes its UTF-8 text or binary payload as `Response` outside actor isolation.
  public nonisolated func receive<Response: Decodable>(
    _ type: Response.Type = Response.self,
    decoder: JSONDecoder = JSONDecoder()
  ) async throws -> Response {
    let message = try await receive()
    return try decoder.decode(Response.self, from: message.utf8Data)
  }

  /// Streams incoming ``WebSocketMessage`` frames until the connection closes, fails, or iteration is cancelled.
  ///
  /// - Note: Designed for a single consumer; concurrent calls to ``messages()`` or ``receive()`` compete for
  ///   individual frames from the underlying `URLSessionWebSocketTask`. Cancelling iteration closes the connection.
  public nonisolated func messages() -> AsyncThrowingStream<WebSocketMessage, Error> {
    AsyncThrowingStream { continuation in
      let readerTask = Task {
        do {
          while !Task.isCancelled {
            let message = try await self.receive()
            continuation.yield(message)
          }
          continuation.finish()
        } catch WebSocketError.alreadyClosed {
          continuation.finish()
        } catch is CancellationError {
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in
        readerTask.cancel()
        Task { await self.close() }
      }
    }
  }

  /// Streams incoming JSON frames decoded as `Response` until the connection closes, fails, or is cancelled.
  ///
  /// - Note: Designed for a single consumer. Cancelling iteration closes the connection.
  /// - Parameter makeDecoder: `@Sendable` factory returning the `JSONDecoder` used inside the stream task.
  public nonisolated func decodedMessages<Response: Decodable & Sendable>(
    _ type: Response.Type = Response.self,
    makeDecoder: @escaping @Sendable () -> JSONDecoder = { JSONDecoder() }
  ) -> AsyncThrowingStream<Response, Error> {
    let rawStream = messages()
    return AsyncThrowingStream { continuation in
      let readerTask = Task {
        let decoder = makeDecoder()
        do {
          for try await message in rawStream {
            let decoded = try decoder.decode(Response.self, from: message.utf8Data)
            continuation.yield(decoded)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in
        readerTask.cancel()
      }
    }
  }

  /// Sends a WebSocket protocol-level ping and awaits the peer's pong.
  ///
  /// Respects Swift `Task` cancellation and maps connection/upgrade errors identically to ``send(_:)`` and ``receive()``.
  public func ping() async throws {
    try ensureOpenAndStarted()
    try Task.checkCancellation()

    let box = PingContinuationBox()
    let result: Result<Void, any Error> = await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        guard box.install(continuation) else { return }
        task.sendPing { error in
          if let error {
            box.resume(.failure(error))
          } else {
            box.resume(.success(()))
          }
        }
      }
    } onCancel: {
      box.resume(.failure(CancellationError()))
    }

    do {
      try result.get()
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw mapTaskError(error)
    }
  }

  /// Closes the WebSocket connection with `code` and optional `reason`. Idempotent.
  public func close(
    code: URLSessionWebSocketTask.CloseCode = .normalClosure,
    reason: Data? = nil
  ) {
    guard !isClosed else { return }
    isClosed = true
    Crow.debug("Closing WebSocketConnection with code \(code.rawValue)")
    task.cancel(with: code, reason: reason)
  }

  private func ensureOpenAndStarted() throws {
    if isClosed {
      throw WebSocketError.alreadyClosed
    }
    if !isStarted {
      isStarted = true
      task.resume()
    }
  }

  private func mapTaskError(_ error: any Error) -> any Error {
    if isClosed {
      return WebSocketError.alreadyClosed
    }
    if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
      return WebSocketError.upgradeRejected(statusCode: status)
    }
    return error
  }
}

/// Synchronizes `withTaskCancellationHandler` and `URLSessionWebSocketTask.sendPing` so the wrapped continuation is
/// resumed exactly once even if cancellation fires before or after `install(_:)`.
private final class PingContinuationBox: @unchecked Sendable {
  // @unchecked: all mutable state (`continuation`, `pendingResult`) is guarded by `lock`.
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Result<Void, any Error>, Never>?
  private var pendingResult: Result<Void, any Error>?

  func install(_ continuation: CheckedContinuation<Result<Void, any Error>, Never>) -> Bool {
    let early = lock.withLock { () -> Result<Void, any Error>? in
      if let pendingResult {
        self.pendingResult = nil
        return pendingResult
      }
      self.continuation = continuation
      return nil
    }
    if let early {
      continuation.resume(returning: early)
      return false
    }
    return true
  }

  func resume(_ result: Result<Void, any Error>) {
    let pending = lock.withLock { () -> CheckedContinuation<Result<Void, any Error>, Never>? in
      guard let continuation else {
        if pendingResult == nil {
          pendingResult = result
        }
        return nil
      }
      self.continuation = nil
      return continuation
    }
    pending?.resume(returning: result)
  }
}
#endif
