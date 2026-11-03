import Foundation

/// Represents the decision returned by an `HTTPRetryPolicy`.
public enum HTTPRetryDecision: Sendable, Equatable {
  /// The request should be retried after the specified delay in seconds.
  case retry(after: TimeInterval)

  /// The request should not be retried; bubble the error or response immediately.
  case doNotRetry
}
