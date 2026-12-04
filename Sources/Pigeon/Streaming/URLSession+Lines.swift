#if !canImport(FoundationNetworking)
  import Foundation

  extension URLSession {
    /// Streams a response body line by line.
    ///
    /// Lines are yielded without their terminator (`\n` or `\r\n`), and blank lines are kept so
    /// callers can detect Server-Sent Event boundaries. A final line without a terminator is
    /// still delivered. Responses with a status of 300 or above throw
    /// ``HTTPStreamError/unsuccessfulStatus(code:body:)`` once the body has been read.
    /// Cancelling iteration cancels the underlying request.
    public func lines(for request: URLRequest) -> AsyncThrowingStream<String, Error> {
      AsyncThrowingStream { continuation in
        let task = Task {
          do {
            let (bytes, response) = try await self.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200

            if status >= 300 {
              throw HTTPStreamError.unsuccessfulStatus(code: status, body: try await bytes.utf8String())
            }

            try await bytes.yieldLines(to: continuation)
            continuation.finish()
          } catch {
            continuation.finish(throwing: error)
          }
        }
        continuation.onTermination = { _ in task.cancel() }
      }
    }
  }
#endif
