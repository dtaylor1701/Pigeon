import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A lightweight, type-safe HTTP client providing request encoding, response decoding,
/// retry policies, and request/response interceptors over `URLSession`.
///
/// - Note: Configuration properties (`host`, `scheme`, `port`, `interceptors`, etc.) are intended to be set before
///   sharing an instance across concurrent tasks; session ownership transitions are synchronized internally.
open class Pigeon: @unchecked Sendable {
  /// The base host name for all relative requests (e.g. "api.example.com").
  public var host: String

  /// The base URL path prepended to all relative requests.
  public var relativePath: URLPath

  /// Optional port number for custom endpoints.
  public var port: Int?

  /// The HTTP scheme (default: `.https`).
  public var scheme: HTTPScheme = .https

  /// Optional default HTTP authorization attached via `defaultHeaders()`.
  public var authorization: HTTPAuthorization?

  /// Optional default Content-Type header (default: `.json`).
  public var contentType: HTTPContentType? = .json

  /// Optional default User-Agent string.
  public var userAgent: String?

  /// The underlying URLSession used for network transport.
  ///
  /// Assigning a new session automatically finishes and invalidates the previous session if it was owned by this
  /// `Pigeon` instance (created via ``init(host:relativePath:tlsPolicy:configuration:)``).
  public var session = URLSession(configuration: .default) {
    didSet {
      let ownedOld = sessionLock.withLock { () -> URLSession? in
        guard ownsSession else { return nil }
        ownsSession = false
        return oldValue
      }
      ownedOld?.finishTasksAndInvalidate()
    }
  }

  private let sessionLock = NSLock()
  private var ownsSession = false

  /// The JSONEncoder used to serialize JSON request bodies.
  public var encoder = JSONEncoder()

  /// The FormURLEncodedEncoder used to serialize `application/x-www-form-urlencoded` request bodies.
  public var formEncoder = FormURLEncodedEncoder()

  /// The JSONDecoder used to deserialize response bodies.
  public var decoder = JSONDecoder()

  /// Optional retry policy evaluated when requests fail or encounter transient status codes.
  public var retryPolicy: (any HTTPRetryPolicy)?

  /// Interceptors executed sequentially to adapt requests and process responses.
  public var interceptors: [any HTTPInterceptor] = []

  /// Optional error decoder to decode custom domain errors from failed responses.
  public var errorDecoder: (any HTTPErrorDecoder)?

  /// Initializes a new Pigeon client.
  /// - Parameters:
  ///   - host: The base hostname.
  ///   - relativePath: Optional base path components.
  public init(host: String, relativePath: URLPath = []) {
    self.host = host
    self.relativePath = relativePath
  }

  #if canImport(Security)
  /// Initializes a new Pigeon client backed by a `URLSession` configured with a ``TLSClientPolicy``.
  ///
  /// The created `URLSession` is owned by this `Pigeon` instance and automatically finished-and-invalidated in
  /// `deinit` (unless replaced by assigning ``session`` or invalidated early via ``invalidateSession(cancelOutstandingTasks:)``).
  /// - Parameters:
  ///   - host: The base hostname.
  ///   - relativePath: Optional base path components.
  ///   - tlsPolicy: Client identity and server trust policy for the underlying `URLSession`.
  ///   - configuration: `URLSessionConfiguration` for the delegated session (default: `.ephemeral`).
  public convenience init(
    host: String,
    relativePath: URLPath = [],
    tlsPolicy: TLSClientPolicy,
    configuration: URLSessionConfiguration = .ephemeral
  ) {
    self.init(host: host, relativePath: relativePath)
    let delegatedSession = tlsPolicy.makeURLSession(configuration: configuration)
    self.session = delegatedSession
    sessionLock.withLock {
      self.ownsSession = true
    }
  }
  #endif

  deinit {
    let owned = sessionLock.withLock { () -> Bool in
      defer { ownsSession = false }
      return ownsSession
    }
    if owned {
      session.finishTasksAndInvalidate()
    }
  }

  /// Invalidates the underlying ``session`` to release any retained `URLSessionDelegate`.
  /// - Parameter cancelOutstandingTasks: When `true`, cancels active tasks immediately (`invalidateAndCancel()`);
  ///   when `false`, allows active tasks to complete (`finishTasksAndInvalidate()`).
  public func invalidateSession(cancelOutstandingTasks: Bool = false) {
    sessionLock.withLock {
      ownsSession = false
    }
    if cancelOutstandingTasks {
      session.invalidateAndCancel()
    } else {
      session.finishTasksAndInvalidate()
    }
  }

  // MARK: - WebSocket Connections

  #if !canImport(FoundationNetworking)
  /// Opens a typed ``WebSocketConnection`` using this client's configured host, scheme (`https` → `wss`,
  /// `http` → `ws`), `relativePath`, `defaultHeaders()`, `interceptors`, and underlying ``session`` (including any
  /// configured ``TLSClientPolicy``).
  /// - Parameters:
  ///   - path: Endpoint path components appended to ``relativePath``.
  ///   - queryItems: Optional URL query items.
  ///   - headers: Additional HTTP headers merged after ``defaultHeaders()``.
  ///   - protocols: Optional WebSocket subprotocol identifiers (`Sec-WebSocket-Protocol`).
  /// - Returns: A started ``WebSocketConnection`` ready for `send` and `receive`.
  /// - Throws: ``WebSocketError/invalidURL`` if components cannot form a URL, or any error from interceptors/connect.
  public func openWebSocket(
    path: URLPath,
    queryItems: [URLQueryItem]? = nil,
    headers: [HTTPHeader] = [],
    protocols: [String] = []
  ) async throws -> WebSocketConnection {
    var components = self.components(path: path)
    components.scheme = scheme == .http ? "ws" : "wss"
    components.queryItems = queryItems
    guard let url = components.url else {
      throw WebSocketError.invalidURL
    }
    return try await openWebSocket(url: url, headers: defaultHeaders() + headers, protocols: protocols)
  }

  /// Opens a typed ``WebSocketConnection`` for an explicit `url` using this client's `interceptors` and ``session``.
  /// - Parameters:
  ///   - url: The explicit `ws://` or `wss://` WebSocket URL.
  ///   - headers: HTTP headers to attach to the upgrade request.
  ///   - protocols: Optional WebSocket subprotocol identifiers (`Sec-WebSocket-Protocol`).
  /// - Returns: A started ``WebSocketConnection`` ready for `send` and `receive`.
  /// - Throws: Any error thrown by `interceptors` or ``WebSocketConnection/connect()``.
  public func openWebSocket(
    url: URL,
    headers: [HTTPHeader] = [],
    protocols: [String] = []
  ) async throws -> WebSocketConnection {
    var request = URLRequest(url: url)
    request.add(headers: headers)
    if !protocols.isEmpty {
      request.setValue(
        protocols.joined(separator: ", "),
        forHTTPHeaderField: HTTPHeaderField.secWebSocketProtocol.rawValue
      )
    }
    for interceptor in interceptors {
      request = try await interceptor.adapt(request)
    }
    let connection = WebSocketConnection(session: session, request: request)
    try await connection.connect()
    return connection
  }
  #endif

  // MARK: - Performs request using service session.

  /// Performs an HTTP request with an optional Encodable body and returns raw ResponseData.
  public func request<Body: Encodable>(
    _ method: HTTPMethod,
    url: URL,
    headers: [HTTPHeader],
    body: Body?
  ) async throws -> ResponseData {
    var initialRequest = URLRequest(url: url)
    initialRequest.httpMethod = method.rawValue
    initialRequest.add(headers: headers)
    initialRequest.httpBody = try encodeBody(body, headers: headers)

    var attempt = 1
    while true {
      try Task.checkCancellation()

      var currentRequest = initialRequest
      for interceptor in interceptors {
        currentRequest = try await interceptor.adapt(currentRequest)
      }

      var responseResult: (Data, URLResponse)?
      var executionError: (any Error)?

      do {
        responseResult = try await session.data(for: currentRequest)
      } catch {
        executionError = error
      }

      var httpResponse: HTTPURLResponse?
      var data: Data?
      if let (responseData, rawResponse) = responseResult {
        if let http = rawResponse as? HTTPURLResponse {
          httpResponse = http
          data = responseData
        } else {
          executionError = URLError(.badServerResponse)
        }
      }

      if var currentHTTP = httpResponse, var currentData = data {
        for interceptor in interceptors {
          let (interceptedResponse, interceptedData) = try await interceptor.process(currentHTTP, data: currentData)
          currentHTTP = interceptedResponse
          currentData = interceptedData
        }
        httpResponse = currentHTTP
        data = currentData
      }

      var isError = false
      if executionError != nil {
        isError = true
      } else if let http = httpResponse, !(200...299).contains(http.statusCode) {
        isError = true
      }

      if isError, let policy = retryPolicy {
        let decision = await policy.shouldRetry(
          request: currentRequest,
          response: httpResponse,
          error: executionError,
          attempt: attempt
        )
        if case .retry(let delay) = decision {
          try Task.checkCancellation()
          if delay.isFinite && delay > 0 {
            let nanoseconds = min(delay * 1_000_000_000, Double(UInt64.max - 1))
            try await Task.sleep(nanoseconds: UInt64(nanoseconds))
          }
          attempt += 1
          continue
        }
      }

      if let error = executionError {
        throw error
      }

      guard let finalHTTP = httpResponse, let finalData = data else {
        throw URLError(.badServerResponse)
      }

      let responseData = ResponseData(response: finalHTTP, data: finalData)

      guard (200...299).contains(finalHTTP.statusCode) else {
        if let errorDecoder = errorDecoder,
          let customError = try errorDecoder.decodeError(from: responseData)
        {
          throw customError
        }
        throw PigeonError.responseError(responseData)
      }

      return responseData
    }
  }

  /// Performs an HTTP request without a body and returns raw ResponseData.
  public func request(
    _ method: HTTPMethod,
    url: URL,
    headers: [HTTPHeader]
  ) async throws -> ResponseData {
    try await request(method, url: url, headers: headers, body: Data?.none)
  }

  /// Performs an HTTP request with an Encodable body and decodes the response into a Decodable model.
  public func request<
    Body: Encodable,
    ResponseContent: Decodable
  >(
    _ method: HTTPMethod,
    url: URL,
    headers: [HTTPHeader],
    body: Body?
  ) async throws -> ResponseContent {
    let responseData = try await request(method, url: url, headers: headers, body: body)
    return try decoder.decode(ResponseContent.self, from: responseData.data)
  }

  /// Performs an HTTP request without a body and decodes the response into a Decodable model.
  public func request<ResponseContent: Decodable>(
    _ method: HTTPMethod,
    url: URL,
    headers: [HTTPHeader]
  ) async throws -> ResponseContent {
    try await request(method, url: url, headers: headers, body: Data?.none)
  }

  /// Performs an HTTP request using URLComponents.
  public func request<Body: Encodable>(
    _ method: HTTPMethod,
    components: URLComponents,
    headers: [HTTPHeader],
    body: Body? = nil
  ) async throws -> ResponseData {
    guard let url = components.url else {
      throw PigeonError.invalidURL
    }

    return try await request(method, url: url, headers: headers, body: body)
  }

  /// Performs an HTTP request using URLComponents and decodes the response into a Decodable model.
  public func request<
    Body: Encodable,
    ResponseContent: Decodable
  >(
    _ method: HTTPMethod,
    components: URLComponents,
    headers: [HTTPHeader],
    body: Body?
  ) async throws -> ResponseContent {
    guard let url = components.url else {
      throw PigeonError.invalidURL
    }

    return try await request(method, url: url, headers: headers, body: body)
  }

  /// Performs an HTTP request using URLComponents without a body.
  public func request(
    _ method: HTTPMethod,
    components: URLComponents,
    headers: [HTTPHeader]
  ) async throws -> ResponseData {
    try await request(method, components: components, headers: headers, body: Data?.none)
  }

  /// Performs an HTTP request using URLComponents without a body and decodes the response into a Decodable model.
  public func request<ResponseContent: Decodable>(
    _ method: HTTPMethod,
    components: URLComponents,
    headers: [HTTPHeader]
  ) async throws -> ResponseContent {
    try await request(method, components: components, headers: headers, body: Data?.none)
  }

  // MARK: - Uses service state.

  /// Performs an HTTP request using the client's host and configured default headers.
  public func request<Body: Encodable>(
    _ method: HTTPMethod,
    path: URLPath,
    queryItems: [URLQueryItem]? = nil,
    headers: [HTTPHeader] = [],
    body: Body?
  ) async throws -> ResponseData {
    var components = self.components(path: path)
    components.queryItems = queryItems

    return try await request(method, components: components, headers: defaultHeaders() + headers, body: body)
  }

  /// Performs an HTTP request using the client's host and configured default headers, decoding the response.
  public func request<
    Body: Encodable,
    ResponseContent: Decodable
  >(
    _ method: HTTPMethod,
    path: URLPath,
    queryItems: [URLQueryItem]? = nil,
    headers: [HTTPHeader] = [],
    body: Body?
  ) async throws -> ResponseContent {
    var components = self.components(path: path)
    components.queryItems = queryItems

    return try await request(method, components: components, headers: defaultHeaders() + headers, body: body)
  }

  /// Performs an HTTP request using the client's host and configured default headers without a body.
  public func request(
    _ method: HTTPMethod,
    path: URLPath,
    queryItems: [URLQueryItem]? = nil,
    headers: [HTTPHeader] = []
  ) async throws -> ResponseData {
    try await request(method, path: path, queryItems: queryItems, headers: headers, body: Data?.none)
  }

  /// Performs an HTTP request using the client's host and default headers without a body, decoding the response.
  public func request<ResponseContent: Decodable>(
    _ method: HTTPMethod,
    path: URLPath,
    queryItems: [URLQueryItem]? = nil,
    headers: [HTTPHeader] = []
  ) async throws -> ResponseContent {
    try await request(method, path: path, queryItems: queryItems, headers: headers, body: Data?.none)
  }

  /// Compiles the default headers from the client's configuration (ContentType, Authorization, UserAgent).
  open func defaultHeaders() -> [HTTPHeader] {
    var headers: [HTTPHeader] = []

    if let contentTypeHeader = self.contentType?.asHTTPHeader() {
      headers.append(contentTypeHeader)
    }

    if let authorizationHeader = self.authorization?.asHTTPHeader() {
      headers.append(authorizationHeader)
    }

    if let userAgent = self.userAgent {
      headers.append(HTTPHeader(field: .userAgent, value: userAgent))
    }

    return headers
  }

  private func encodeBody<Body: Encodable>(_ body: Body?, headers: [HTTPHeader]) throws -> Data? {
    guard let body = body else { return nil }
    if let data = body as? Data { return data }
    if isFormURLEncoded(headers: headers) {
      return try formEncoder.encode(body, jsonEncoder: encoder)
    }
    return try encoder.encode(body)
  }

  private func isFormURLEncoded(headers: [HTTPHeader]) -> Bool {
    if let explicitContentType = headers.last(where: {
      $0.field.caseInsensitiveCompare(HTTPHeaderField.contentType.rawValue) == .orderedSame
    })?.value {
      return explicitContentType.lowercased().hasPrefix(HTTPContentType.formURLEncoded.rawValue)
    }
    return contentType == .formURLEncoded
  }

  private func components(path: URLPath) -> URLComponents {
    var components = URLComponents()
    components.host = host
    components.port = port
    components.path = (relativePath + path).fullPath
    components.scheme = scheme.rawValue
    return components
  }
}
