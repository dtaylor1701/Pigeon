/// Outcome returned by a custom server trust evaluator in ``ServerTrustPolicy/custom(_:)``.
///
/// Using an explicit decision type guarantees custom evaluators cannot accidentally return
/// `.performDefaultHandling` and bypass fail-closed trust enforcement.
public enum ServerTrustDecision: Sendable, Equatable {
  /// Accept the server's `SecTrust` for this challenge.
  case allow
  /// Reject the server's `SecTrust` and cancel the authentication challenge.
  case reject(reason: String? = nil)
}
