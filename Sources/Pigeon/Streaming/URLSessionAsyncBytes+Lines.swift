#if !canImport(FoundationNetworking)
  import Foundation

  extension URLSession.AsyncBytes {
    /// Splits the byte stream into UTF-8 lines, keeping blank lines.
    ///
    /// Unlike `URLSession.AsyncBytes.lines`, blank lines are kept so callers can detect
    /// Server-Sent Event boundaries. Lines are yielded without their terminator (`\n` or `\r\n`),
    /// and a final line without a terminator is still delivered.
    public func allLines() -> AsyncThrowingStream<String, Error> {
      AsyncThrowingStream { continuation in
        let task = Task {
          do {
            try await yieldLines(to: continuation)
            continuation.finish()
          } catch {
            continuation.finish(throwing: error)
          }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }

    /// Parses the byte stream as `text/event-stream` Server-Sent Events.
    public func serverSentEvents() -> AsyncThrowingStream<ServerSentEvent, Error> {
      allLines().serverSentEvents()
    }

    /// Reads the remaining bytes and decodes them as a UTF-8 string.
    public func utf8String() async throws -> String {
      var body = Data()
      for try await byte in self { body.append(byte) }
      return String(decoding: body, as: UTF8.self)
    }

    func yieldLines(to continuation: AsyncThrowingStream<String, Error>.Continuation) async throws {
      var buffer = Data()
      for try await byte in self {
        if byte == UInt8(ascii: "\n") {
          continuation.yield(Self.decodeLine(buffer))
          buffer.removeAll(keepingCapacity: true)
        } else {
          buffer.append(byte)
        }
      }
      if !buffer.isEmpty {
        continuation.yield(Self.decodeLine(buffer))
      }
    }

    private static func decodeLine(_ data: Data) -> String {
      var line = String(decoding: data, as: UTF8.self)
      if line.hasSuffix("\r") { line.removeLast() }
      return line
    }
  }
#endif
