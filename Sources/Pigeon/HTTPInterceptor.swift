import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Intercepts outgoing HTTP requests and incoming HTTP responses.
public protocol HTTPInterceptor: Sendable {
  /// Adapts or enriches the outgoing `URLRequest` before transmission (e.g. injecting headers or auth tokens).
  func adapt(_ request: URLRequest) async throws -> URLRequest

  /// Inspects or processes the incoming response and data before it is returned or decoded.
  func process(_ response: HTTPURLResponse, data: Data) async throws -> (HTTPURLResponse, Data)
}

extension HTTPInterceptor {
  public func adapt(_ request: URLRequest) async throws -> URLRequest {
    request
  }

  public func process(_ response: HTTPURLResponse, data: Data) async throws -> (HTTPURLResponse, Data) {
    (response, data)
  }
}
