import Foundation

/// Serves canned responses to `URLSession` without touching the network.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var responses: [String: (status: Int, body: Data)] = [:]
  private static let lock = NSLock()

  static func stub(_ url: URL, status: Int, body: String) {
    lock.withLock { responses[url.absoluteString] = (status, Data(body.utf8)) }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard
      let url = request.url,
      let stub = Self.lock.withLock({ Self.responses[url.absoluteString] }),
      let response = HTTPURLResponse(url: url, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: nil)
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: stub.body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}

  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
  }
}
