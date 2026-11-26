#if canImport(Security)
import Foundation
@preconcurrency import Security

/// Strategy used by ``TLSSessionDelegate`` to evaluate server trust challenges (`NSURLAuthenticationMethodServerTrust`).
public enum ServerTrustPolicy: Sendable {
  /// Evaluates the server certificate chain against the operating system's trust store (`SecTrustEvaluateWithError`).
  case system

  /// Evaluates the server's leaf certificate against a set of allowed 32-byte SHA-256 SPKI fingerprints.
  ///
  /// Never falls back to the system trust store. An empty set, missing leaf certificate, or unparsable certificate
  /// fails closed and cancels the challenge.
  case pinnedSPKI(Set<SPKIFingerprint>)

  /// Delegates server trust evaluation to an application-supplied async evaluator (e.g., a dynamic peer ledger).
  ///
  /// Returning anything other than ``ServerTrustDecision/allow`` cancels the authentication challenge.
  case custom(@Sendable (_ trust: SecTrust, _ protectionSpace: URLProtectionSpace) async -> ServerTrustDecision)
}
#endif
