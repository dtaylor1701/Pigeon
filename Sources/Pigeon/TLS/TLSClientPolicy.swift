#if canImport(Security)
import Foundation
@preconcurrency import Security

/// Configures client identity presentation (mTLS) and server certificate verification for `URLSession`.
///
/// By default, ``serverTrust`` is `.pinnedSPKI([])` so trust evaluation fails closed until explicit pins,
/// `.system`, or `.custom` evaluation are configured.
public struct TLSClientPolicy: @unchecked Sendable {
  // @unchecked: `SecIdentity` is an immutable CoreFoundation reference safe to share across threads;
  // `serverTrust` is strictly `Sendable`.

  /// Optional client certificate and private key identity presented when a server requests a client certificate.
  public var clientIdentity: SecIdentity?

  /// Policy governing server certificate trust evaluation. Defaults to fail-closed `.pinnedSPKI([])`.
  public var serverTrust: ServerTrustPolicy

  /// Creates a TLS client policy.
  /// - Parameters:
  ///   - clientIdentity: Optional `SecIdentity` for mutual TLS client authentication.
  ///   - serverTrust: Server trust strategy (default: `.pinnedSPKI([])`, failing closed).
  public init(
    clientIdentity: SecIdentity? = nil,
    serverTrust: ServerTrustPolicy = .pinnedSPKI([])
  ) {
    self.clientIdentity = clientIdentity
    self.serverTrust = serverTrust
  }

  /// Creates a fail-closed `URLSessionDelegate` enforcing this policy.
  public func makeSessionDelegate() -> TLSSessionDelegate {
    TLSSessionDelegate(policy: self)
  }

  /// Creates a `URLSession` configured with a ``TLSSessionDelegate`` for this policy.
  ///
  /// - Note: `URLSession` strongly retains its delegate until `invalidateAndCancel()` or
  ///   `finishTasksAndInvalidate()` is called. Callers are responsible for invalidating sessions they create
  ///   directly (or using ``Pigeon/init(host:relativePath:tlsPolicy:configuration:)``, which invalidates on `deinit`).
  public func makeURLSession(
    configuration: URLSessionConfiguration = .ephemeral,
    delegateQueue: OperationQueue? = nil
  ) -> URLSession {
    URLSession(
      configuration: configuration,
      delegate: makeSessionDelegate(),
      delegateQueue: delegateQueue
    )
  }
}
#endif
