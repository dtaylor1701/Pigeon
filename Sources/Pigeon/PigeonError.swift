import Foundation

#if canImport(FoundationNetworking)
  @preconcurrency import FoundationNetworking
#endif

/// Errors thrown by `Pigeon` when constructing or executing HTTP requests.
public enum PigeonError: Error, @unchecked Sendable {
  /// The request `URLComponents` could not be converted into a valid `URL`.
  case invalidURL
  /// The server returned a non-2xx HTTP status code.
  case responseError(response: HTTPURLResponse, body: String?)
  static func responseError(_ responseData: ResponseData) -> PigeonError {
    return .responseError(
      response: responseData.response, body: String(data: Data(responseData.data), encoding: .utf8))
  }
}
