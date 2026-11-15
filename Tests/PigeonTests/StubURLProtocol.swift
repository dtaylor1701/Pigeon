import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Serves canned responses to `URLSession` without touching the network.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
  enum StubResult: Sendable {
    case response(status: Int, body: Data, headers: [String: String]?)
    case error(URLError)
  }

  nonisolated(unsafe) private static var responses: [String: (status: Int, body: Data, headers: [String: String]?)] = [:]
  nonisolated(unsafe) private static var responseQueues: [String: [StubResult]] = [:]
  nonisolated(unsafe) private static var requests: [URLRequest] = []
  private static let lock = NSLock()

  static func stub(_ url: URL, status: Int, body: String, headers: [String: String]? = nil) {
    lock.withLock {
      responses[url.absoluteString] = (status, Data(body.utf8), headers)
    }
  }

  static func stubError(_ url: URL, error: URLError) {
    lock.withLock {
      responseQueues[url.absoluteString] = [.error(error)]
    }
  }

  static func stubSequence(_ url: URL, results: [StubResult]) {
    lock.withLock {
      responseQueues[url.absoluteString] = results
    }
  }

  static func recordedRequests(for url: URL? = nil) -> [URLRequest] {
    lock.withLock {
      if let url = url {
        return requests.filter { $0.url == url }
      }
      return requests
    }
  }

  static func clear(url: URL) {
    lock.withLock {
      responses.removeValue(forKey: url.absoluteString)
      responseQueues.removeValue(forKey: url.absoluteString)
      requests.removeAll { $0.url == url }
    }
  }

  static func resetAll() {
    lock.withLock {
      responses.removeAll()
      responseQueues.removeAll()
      requests.removeAll()
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var capturedRequest = request
    if capturedRequest.httpBody == nil, let stream = capturedRequest.httpBodyStream {
      stream.open()
      defer { stream.close() }
      var bodyData = Data()
      var buffer = [UInt8](repeating: 0, count: 4096)
      while stream.hasBytesAvailable {
        let bytesRead = stream.read(&buffer, maxLength: buffer.count)
        if bytesRead > 0 {
          bodyData.append(buffer, count: bytesRead)
        } else {
          break
        }
      }
      capturedRequest.httpBody = bodyData
    }
    Self.lock.withLock {
      Self.requests.append(capturedRequest)
    }

    guard let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }

    let nextResult: StubResult? = Self.lock.withLock {
      if var queue = Self.responseQueues[url.absoluteString], !queue.isEmpty {
        let result = queue.removeFirst()
        Self.responseQueues[url.absoluteString] = queue
        return result
      }
      if let staticStub = Self.responses[url.absoluteString] {
        return .response(status: staticStub.status, body: staticStub.body, headers: staticStub.headers)
      }
      return nil
    }

    guard let result = nextResult else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }

    switch result {
    case .error(let urlError):
      client?.urlProtocol(self, didFailWithError: urlError)
    case .response(let status, let body, let headers):
      guard let response = HTTPURLResponse(
        url: url,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: headers
      ) else {
        client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
        return
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}

  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
  }
}
