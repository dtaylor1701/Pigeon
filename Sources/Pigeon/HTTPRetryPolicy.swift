import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Defines a strategy for retrying failed HTTP requests.
public protocol HTTPRetryPolicy: Sendable {
  /// Evaluates whether a request should be retried.
  /// - Parameters:
  ///   - request: The URLRequest that was attempted.
  ///   - response: The HTTPURLResponse received, if any.
  ///   - error: The network error thrown during the request, if any.
  ///   - attempt: The current attempt count (1 for the initial attempt).
  /// - Returns: An `HTTPRetryDecision` indicating whether and when to retry.
  func shouldRetry(
    request: URLRequest,
    response: HTTPURLResponse?,
    error: (any Error)?,
    attempt: Int
  ) async -> HTTPRetryDecision
}
