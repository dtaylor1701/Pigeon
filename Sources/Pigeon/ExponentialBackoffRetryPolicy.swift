import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A standard retry policy using exponential backoff for transient HTTP status codes and network errors.
public struct ExponentialBackoffRetryPolicy: HTTPRetryPolicy, Sendable {
  /// Maximum number of retry attempts permitted before failing.
  public var maxRetries: Int

  /// The baseline delay in seconds for the initial retry attempt.
  public var initialDelay: TimeInterval

  /// The exponential backoff multiplier applied to subsequent retry attempts.
  public var multiplier: Double

  /// The ceiling delay in seconds preventing exponential delays from growing indefinitely.
  public var maxDelay: TimeInterval

  /// Set of HTTP status codes that trigger a retry attempt (e.g. 408, 429, 500, 502, 503, 504).
  public var retryableStatusCodes: Set<Int>

  /// Set of URLError codes that trigger a retry attempt (e.g. .timedOut, .networkConnectionLost).
  public var retryableURLErrorCodes: Set<URLError.Code>

  /// Initializes an exponential backoff retry policy with configurable parameters.
  /// - Parameters:
  ///   - maxRetries: Maximum retry attempts before giving up (default: 3).
  ///   - initialDelay: Initial delay in seconds (default: 0.5).
  ///   - multiplier: Multiplier applied per attempt (default: 2.0).
  ///   - maxDelay: Upper bound on delay in seconds (default: 30.0).
  ///   - retryableStatusCodes: HTTP status codes to retry (default: 408, 429, 500, 502, 503, 504).
  ///   - retryableURLErrorCodes: URLError codes to retry (default: transient network errors).
  public init(
    maxRetries: Int = 3,
    initialDelay: TimeInterval = 0.5,
    multiplier: Double = 2.0,
    maxDelay: TimeInterval = 30.0,
    retryableStatusCodes: Set<Int> = [408, 429, 500, 502, 503, 504],
    retryableURLErrorCodes: Set<URLError.Code> = [
      .timedOut,
      .networkConnectionLost,
      .cannotConnectToHost,
      .cannotFindHost,
      .dnsLookupFailed,
      .notConnectedToInternet,
    ]
  ) {
    self.maxRetries = maxRetries
    self.initialDelay = initialDelay
    self.multiplier = multiplier
    self.maxDelay = maxDelay
    self.retryableStatusCodes = retryableStatusCodes
    self.retryableURLErrorCodes = retryableURLErrorCodes
  }

  public func shouldRetry(
    request: URLRequest,
    response: HTTPURLResponse?,
    error: (any Error)?,
    attempt: Int
  ) async -> HTTPRetryDecision {
    guard attempt <= maxRetries else {
      return .doNotRetry
    }

    var isRetryable = false

    if let response = response, retryableStatusCodes.contains(response.statusCode) {
      isRetryable = true
    }

    if let urlError = error as? URLError, retryableURLErrorCodes.contains(urlError.code) {
      isRetryable = true
    }

    guard isRetryable else {
      return .doNotRetry
    }

    let exponent = max(0, attempt - 1)
    let calculatedDelay = initialDelay * pow(multiplier, Double(exponent))
    guard calculatedDelay.isFinite else {
      return .retry(after: max(0, maxDelay))
    }
    let delay = max(0, min(calculatedDelay, maxDelay))

    return .retry(after: delay)
  }
}
