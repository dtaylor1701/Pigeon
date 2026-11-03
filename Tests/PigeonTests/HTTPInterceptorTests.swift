import Foundation
import Testing
@testable import Pigeon

@Suite("HTTP Interceptor Tests")
struct HTTPInterceptorTests {
  struct AuthBearerInterceptor: HTTPInterceptor {
    let token: String

    func adapt(_ request: URLRequest) async throws -> URLRequest {
      var req = request
      req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      return req
    }
  }

  struct CustomHeaderInterceptor: HTTPInterceptor {
    let headerName: String
    let headerValue: String

    func adapt(_ request: URLRequest) async throws -> URLRequest {
      var req = request
      req.setValue(headerValue, forHTTPHeaderField: headerName)
      return req
    }
  }

  struct ResponseHeaderInterceptor: HTTPInterceptor {
    let key: String
    let value: String

    func process(_ response: HTTPURLResponse, data: Data) async throws -> (HTTPURLResponse, Data) {
      var headers = response.allHeaderFields as? [String: String] ?? [:]
      headers[key] = value
      let newResponse = HTTPURLResponse(
        url: response.url ?? URL(fileURLWithPath: "/"),
        statusCode: response.statusCode,
        httpVersion: "HTTP/1.1",
        headerFields: headers
      ) ?? response
      return (newResponse, data)
    }
  }

  struct FailingRequestInterceptor: HTTPInterceptor {
    enum InterceptorError: Error, Equatable {
      case blockedRequest
    }

    func adapt(_ request: URLRequest) async throws -> URLRequest {
      throw InterceptorError.blockedRequest
    }
  }

  struct FailingResponseInterceptor: HTTPInterceptor {
    enum InterceptorError: Error, Equatable {
      case blockedResponse
    }

    func process(_ response: HTTPURLResponse, data: Data) async throws -> (HTTPURLResponse, Data) {
      throw InterceptorError.blockedResponse
    }
  }

  @Test("Request interceptors adapt outgoing URLRequest with headers")
  func requestAdaptation() async throws {
    let url = try #require(URL(string: "https://interceptor-request.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 200, body: #"{"status":"success"}"#)

    let pigeon = Pigeon(host: "interceptor-request.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.interceptors = [
      AuthBearerInterceptor(token: "secret-token-123"),
      CustomHeaderInterceptor(headerName: "X-App-Version", headerValue: "1.2.3"),
    ]

    let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])

    let requests = StubURLProtocol.recordedRequests(for: url)
    let lastRequest = try #require(requests.last)
    #expect(lastRequest.value(forHTTPHeaderField: "Authorization") == "Bearer secret-token-123")
    #expect(lastRequest.value(forHTTPHeaderField: "X-App-Version") == "1.2.3")
  }

  @Test("Response interceptors chain state sequentially")
  func responseProcessingChain() async throws {
    let url = try #require(URL(string: "https://interceptor-response-chain.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 200, body: #"{"hello":"world"}"#)

    let pigeon = Pigeon(host: "interceptor-response-chain.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.interceptors = [
      ResponseHeaderInterceptor(key: "X-First", value: "1"),
      ResponseHeaderInterceptor(key: "X-Second", value: "2"),
    ]

    let response: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    #expect(response.response.value(forHTTPHeaderField: "X-First") == "1")
    #expect(response.response.value(forHTTPHeaderField: "X-Second") == "2")
  }

  @Test("Throwing request interceptor halts execution before transmission")
  func throwingRequestInterceptor() async throws {
    let url = try #require(URL(string: "https://interceptor-failing-req.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 200, body: "ok")

    let pigeon = Pigeon(host: "interceptor-failing-req.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.interceptors = [FailingRequestInterceptor()]

    await #expect(throws: FailingRequestInterceptor.InterceptorError.blockedRequest) {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    }

    let recorded = StubURLProtocol.recordedRequests(for: url)
    #expect(recorded.isEmpty)
  }

  @Test("Throwing response interceptor bubbles error immediately")
  func throwingResponseInterceptor() async throws {
    let url = try #require(URL(string: "https://interceptor-failing-resp.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 200, body: "ok")

    let pigeon = Pigeon(host: "interceptor-failing-resp.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.interceptors = [FailingResponseInterceptor()]

    await #expect(throws: FailingResponseInterceptor.InterceptorError.blockedResponse) {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    }

    let recorded = StubURLProtocol.recordedRequests(for: url)
    #expect(recorded.count == 1)
  }
}
