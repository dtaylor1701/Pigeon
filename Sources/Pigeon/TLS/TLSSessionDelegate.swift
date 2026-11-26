#if canImport(Security)
import Crow
import Foundation
@preconcurrency import Security

/// Immutable, `Sendable` `URLSessionDelegate` enforcing a ``TLSClientPolicy``.
///
/// Evaluates server trust strictly according to ``TLSClientPolicy/serverTrust``, presents
/// ``TLSClientPolicy/clientIdentity`` (or explicitly no certificate when `nil`) for client certificate challenges,
/// and cancels every other authentication challenge so trust never fails open.
public final class TLSSessionDelegate: NSObject, URLSessionDelegate, Sendable {
  /// The TLS policy enforced by this delegate.
  public let policy: TLSClientPolicy

  /// Creates a delegate enforcing `policy`.
  public init(policy: TLSClientPolicy) {
    self.policy = policy
    super.init()
  }

  /// Evaluates session-level server trust and client certificate challenges according to ``policy``, cancelling any
  /// unknown or unhandled challenge so trust always fails closed.
  public func urlSession(
    _ session: URLSession,
    didReceive challenge: URLAuthenticationChallenge
  ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    switch challenge.protectionSpace.authenticationMethod {
    case NSURLAuthenticationMethodServerTrust:
      return await evaluateServerTrust(challenge: challenge)
    case NSURLAuthenticationMethodClientCertificate:
      return evaluateClientCertificate(for: challenge)
    default:
      Crow.warning(
        "Cancelling unexpected authentication challenge '\(challenge.protectionSpace.authenticationMethod)' for \(challenge.protectionSpace.host)"
      )
      return (.cancelAuthenticationChallenge, nil)
    }
  }

  private func evaluateServerTrust(
    challenge: URLAuthenticationChallenge
  ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    guard let trust = space.serverTrust else {
      Crow.warning("Cancelling server trust challenge without SecTrust for \(space.host)")
      return (.cancelAuthenticationChallenge, nil)
    }

    switch policy.serverTrust {
    case .system:
      var cfError: CFError?
      guard SecTrustEvaluateWithError(trust, &cfError) else {
        let reason = cfError.map { ($0 as Error).localizedDescription } ?? "unknown trust failure"
        Crow.warning("System trust evaluation rejected \(space.host): \(reason)")
        return (.cancelAuthenticationChallenge, nil)
      }
      Crow.debug("System trust accepted \(space.host)")
      return (.useCredential, URLCredential(trust: trust))

    case .pinnedSPKI(let allowedFingerprints):
      guard !allowedFingerprints.isEmpty else {
        Crow.warning("Cancelling server trust for \(space.host): pinned SPKI allow-list is empty")
        return (.cancelAuthenticationChallenge, nil)
      }
      guard let leaf = SubjectPublicKeyInfo.leafCertificate(from: trust),
            let fingerprint = try? SPKIFingerprint(certificate: leaf)
      else {
        Crow.warning("Cancelling server trust for \(space.host): missing or unparsable leaf certificate")
        return (.cancelAuthenticationChallenge, nil)
      }
      guard allowedFingerprints.contains(fingerprint) else {
        Crow.warning("Cancelling server trust for \(space.host): SPKI \(fingerprint) not in pin set")
        return (.cancelAuthenticationChallenge, nil)
      }
      Crow.debug("Pinned SPKI accepted \(space.host) (\(fingerprint))")
      return (.useCredential, URLCredential(trust: trust))

    case .custom(let evaluator):
      let decision = await evaluator(trust, space)
      switch decision {
      case .allow:
        Crow.debug("Custom trust evaluator accepted \(space.host)")
        return (.useCredential, URLCredential(trust: trust))
      case .reject(let reason):
        Crow.warning("Custom trust evaluator rejected \(space.host): \(reason ?? "no reason provided")")
        return (.cancelAuthenticationChallenge, nil)
      }
    }
  }

  private func evaluateClientCertificate(
    for challenge: URLAuthenticationChallenge
  ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    let space = challenge.protectionSpace
    guard challenge.previousFailureCount == 0 else {
      Crow.warning("Cancelling client certificate challenge for \(space.host) after prior rejection")
      return (.cancelAuthenticationChallenge, nil)
    }
    guard let identity = policy.clientIdentity else {
      Crow.info("Server \(space.host) requested client certificate; none configured, proceeding without one")
      return (.useCredential, nil)
    }
    Crow.debug("Presenting client certificate identity for \(space.host)")
    return (.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .forSession))
  }
}
#endif
