import Foundation
import Testing
@testable import Pigeon

@Suite("HTTP Retry Policy Tests")
struct HTTPRetryPolicyTests {
  @Test("ExponentialBackoffRetryPolicy calculates correct delays")
  func delayCalculation() async throws {
    let policy = ExponentialBackoffRetryPolicy(
      maxRetries: 3,
      initialDelay: 0.1,
      multiplier: 2.0,
      maxDelay: 5.0
    )

    let dummyURL = try #require(URL(string: "https://retry-delays.test"))
    let dummyRequest = URLRequest(url: dummyURL)
    let response500 = try #require(
      HTTPURLResponse(
        url: dummyURL,
        statusCode: 500,
        httpVersion: "HTTP/1.1",
        headerFields: nil
      )
    )

    let decision1 = await policy.shouldRetry(
      request: dummyRequest,
      response: response500,
      error: nil,
      attempt: 1
    )
    #expect(decision1 == .retry(after: 0.1))

    let decision2 = await policy.shouldRetry(
      request: dummyRequest,
      response: response500,
      error: nil,
      attempt: 2
    )
    #expect(decision2 == .retry(after: 0.2))

    let decision3 = await policy.shouldRetry(
      request: dummyRequest,
      response: response500,
      error: nil,
      attempt: 3
    )
    #expect(decision3 == .retry(after: 0.4))

    let decision4 = await policy.shouldRetry(
      request: dummyRequest,
      response: response500,
      error: nil,
      attempt: 4
    )
    #expect(decision4 == .doNotRetry)
  }

  @Test("ExponentialBackoffRetryPolicy clamps calculated delay to maxDelay")
  func maxDelayClamping() async throws {
    let policy = ExponentialBackoffRetryPolicy(
      maxRetries: 5,
      initialDelay: 1.0,
      multiplier: 10.0,
      maxDelay: 5.0
    )

    let dummyURL = try #require(URL(string: "https://retry-clamping.test"))
    let dummyRequest = URLRequest(url: dummyURL)
    let response503 = try #require(
      HTTPURLResponse(
        url: dummyURL,
        statusCode: 503,
        httpVersion: "HTTP/1.1",
        headerFields: nil
      )
    )

    let decision = await policy.shouldRetry(
      request: dummyRequest,
      response: response503,
      error: nil,
      attempt: 2 // 1.0 * 10^1 = 10.0, clamped to 5.0
    )
    #expect(decision == .retry(after: 5.0))
  }

  @Test("Retryable status codes trigger retries while non-retryable codes do not")
  func statusCodes() async throws {
    let policy = ExponentialBackoffRetryPolicy(
      maxRetries: 2,
      initialDelay: 0.05,
      retryableStatusCodes: [429, 503]
    )

    let url = try #require(URL(string: "https://retry-status.test"))
    let request = URLRequest(url: url)
    let response429 = try #require(HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: nil))
    let response404 = try #require(HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil))

    let retry429 = await policy.shouldRetry(request: request, response: response429, error: nil, attempt: 1)
    #expect(retry429 == .retry(after: 0.05))

    let retry404 = await policy.shouldRetry(request: request, response: response404, error: nil, attempt: 1)
    #expect(retry404 == .doNotRetry)
  }

  @Test("Transient URLErrors trigger retries")
  func urlErrors() async throws {
    let policy = ExponentialBackoffRetryPolicy(
      maxRetries: 2,
      initialDelay: 0.05,
      retryableURLErrorCodes: [.timedOut]
    )

    let url = try #require(URL(string: "https://retry-urlerrors.test"))
    let request = URLRequest(url: url)

    let timeoutDecision = await policy.shouldRetry(
      request: request,
      response: nil,
      error: URLError(.timedOut),
      attempt: 1
    )
    #expect(timeoutDecision == .retry(after: 0.05))

    let badURLDecision = await policy.shouldRetry(
      request: request,
      response: nil,
      error: URLError(.badURL),
      attempt: 1
    )
    #expect(badURLDecision == .doNotRetry)
  }

  @Test("Pigeon retries failed attempts and recovers upon eventual 200 response")
  func pigeonEventualSuccess() async throws {
    let url = try #require(URL(string: "https://retry-eventual.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stubSequence(url, results: [
      .response(status: 503, body: Data("Service Unavailable".utf8), headers: nil),
      .response(status: 503, body: Data("Service Unavailable".utf8), headers: nil),
      .response(status: 200, body: Data(#"{"message":"recovered"}"#.utf8), headers: nil),
    ])

    let pigeon = Pigeon(host: "retry-eventual.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.retryPolicy = ExponentialBackoffRetryPolicy(
      maxRetries: 3,
      initialDelay: 0.01,
      multiplier: 1.5
    )

    let response: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    #expect(response.response.statusCode == 200)

    let requests = StubURLProtocol.recordedRequests(for: url)
    #expect(requests.count == 3)
  }

  @Test("Pigeon bubbles error when retry attempts are exhausted")
  func pigeonExhaustsRetries() async throws {
    let url = try #require(URL(string: "https://retry-exhausted.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stubSequence(url, results: [
      .response(status: 500, body: Data("Internal Error 1".utf8), headers: nil),
      .response(status: 500, body: Data("Internal Error 2".utf8), headers: nil),
      .response(status: 500, body: Data("Internal Error 3".utf8), headers: nil),
    ])

    let pigeon = Pigeon(host: "retry-exhausted.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.retryPolicy = ExponentialBackoffRetryPolicy(
      maxRetries: 2,
      initialDelay: 0.01,
      multiplier: 1.0
    )

    await #expect(throws: PigeonError.self) {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    }

    let requests = StubURLProtocol.recordedRequests(for: url)
    #expect(requests.count == 3) // Initial attempt + 2 retries
  }

  @Test("Pigeon retries on transient network errors and recovers")
  func pigeonNetworkErrorRecovery() async throws {
    let url = try #require(URL(string: "https://retry-network.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stubSequence(url, results: [
      .error(URLError(.timedOut)),
      .response(status: 200, body: Data(#"{"status":"ok"}"#.utf8), headers: nil),
    ])

    let pigeon = Pigeon(host: "retry-network.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.retryPolicy = ExponentialBackoffRetryPolicy(
      maxRetries: 2,
      initialDelay: 0.01
    )

    let response: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    #expect(response.response.statusCode == 200)

    let requests = StubURLProtocol.recordedRequests(for: url)
    #expect(requests.count == 2)
  }

  @Test("Pigeon cancels retry sleep promptly when Task is cancelled")
  func taskCancellationDuringRetry() async throws {
    let url = try #require(URL(string: "https://retry-cancellation.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 503, body: "Unavailable")

    let pigeon = Pigeon(host: "retry-cancellation.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.retryPolicy = ExponentialBackoffRetryPolicy(
      maxRetries: 3,
      initialDelay: 5.0 // long delay to cancel during sleep
    )

    let task = Task {
      try await pigeon.request(.get, url: url, headers: []) as ResponseData
    }

    // Give task a moment to make the initial request and enter Task.sleep
    try await Task.sleep(nanoseconds: 50_000_000)
    task.cancel()

    let result = await task.result
    switch result {
    case .success:
      Issue.record("Expected task to be cancelled")
    case .failure(let error):
      #expect(error is CancellationError)
    }

    let requests = StubURLProtocol.recordedRequests(for: url)
    #expect(requests.count == 1) // Only first attempt executed
  }
}
