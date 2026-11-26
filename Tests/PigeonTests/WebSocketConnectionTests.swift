#if os(macOS)
import Foundation
import GooseTestSupport
import Testing
@testable import Pigeon

@Suite("WebSocketConnection")
struct WebSocketConnectionTests {
  private struct Envelope: Codable, Equatable, Sendable {
    let kind: String
    let sequence: Int
  }

  private struct SnakeCaseEnvelope: Codable, Equatable, Sendable {
    let eventKind: String
  }

  private struct TestHeaderInterceptor: HTTPInterceptor {
    let headerName: String
    let headerValue: String

    func adapt(_ request: URLRequest) async throws -> URLRequest {
      var updated = request
      updated.setValue(headerValue, forHTTPHeaderField: headerName)
      return updated
    }
  }

  private struct ThrowingInterceptor: HTTPInterceptor {
    struct SentinelError: Error, Equatable {}
    func adapt(_ request: URLRequest) async throws -> URLRequest {
      throw SentinelError()
    }
  }

  @Test("Sends and receives text, binary, and typed Codable messages over mTLS wss:// with upgrade headers")
  func mTLSTextBinaryAndCodableRoundTrip() async throws {
    let clientIdentity = try TestCertificateGenerator.makeSelfSignedIdentity(commonName: "ws-client")
    let clientFP = try SPKIFingerprint(certificate: clientIdentity.certificate)

    let server = try await LoopbackTLSServer.start(
      mode: .webSocket(greeting: "hello-mtls"),
      clientAuth: .required(allowedSPKIs: [clientFP])
    )
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      relativePath: ["api", "v1"],
      tlsPolicy: TLSClientPolicy(
        clientIdentity: clientIdentity.identity,
        serverTrust: .pinnedSPKI([server.serverFingerprint])
      )
    )
    pigeon.port = Int(server.port)
    pigeon.authorization = .bearer(token: "ws-token")
    pigeon.interceptors = [TestHeaderInterceptor(headerName: "X-Custom-Trace", headerValue: "trace-99")]

    let connection = try await pigeon.openWebSocket(
      path: ["events"],
      queryItems: [URLQueryItem(name: "since", value: "7")],
      headers: [HTTPHeader(field: "X-Client-Header", value: "v2")],
      protocols: ["homerack.v1"]
    )

    // Receive initial greeting text frame from server
    let greeting = try await connection.receive()
    #expect(greeting == .text("hello-mtls"))
    #expect(await connection.httpResponse?.statusCode == 101)
    #expect(server.capturedClientSPKIs.contains(clientFP))

    let capturedReq = try #require(server.capturedHTTPRequests.first)
    #expect(capturedReq.headers["authorization"] == "Bearer ws-token")
    #expect(capturedReq.headers["x-custom-trace"] == "trace-99")
    #expect(capturedReq.headers["x-client-header"] == "v2")
    #expect(capturedReq.headers["sec-websocket-protocol"] == "homerack.v1")

    // Send & receive raw text
    try await connection.send(text: "ping-text")
    let textEcho = try await connection.receive()
    #expect(textEcho == .text("echo:ping-text"))

    // Send & receive binary data
    let binaryPayload = Data([0x01, 0x02, 0x03, 0xFE])
    try await connection.send(data: binaryPayload)
    let binaryEcho = try await connection.receive()
    #expect(binaryEcho == .data(binaryPayload))

    // Send & receive typed Codable JSON with custom encoder/decoder
    let outbound = Envelope(kind: "heartbeat", sequence: 42)
    try await connection.send(outbound)
    let echoedRaw = try await connection.receive()
    guard case .text(let echoedText) = echoedRaw else {
      Issue.record("Expected echoed text frame, got \(echoedRaw)")
      return
    }
    #expect(echoedText.hasPrefix("echo:"))
    let decoded = try JSONDecoder().decode(Envelope.self, from: Data(echoedText.dropFirst("echo:".count).utf8))
    #expect(decoded == outbound)

    let expectedOutboundText = String(echoedText.dropFirst("echo:".count))
    #expect(server.capturedWebSocketMessages == [
      .text("ping-text"),
      .data(binaryPayload),
      .text(expectedOutboundText),
    ])

    // Ping succeeds over active connection
    try await connection.ping()

    // Idempotent close
    await connection.close()
    await connection.close()
  }

  @Test("Decodes typed Codable JSON payloads via receive(_:decoder:) and decodedMessages(_:makeDecoder:) including binary JSON and DecodingError")
  func typedReceiveAndStreams() async throws {
    let server = try await LoopbackTLSServer.start(
      mode: .webSocket(greeting: #"{"kind":"welcome","sequence":1}"#),
      clientAuth: .none
    )
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
    )
    pigeon.port = Int(server.port)

    // Auto-starts via receive() without explicit connect() when using init(session:url:protocols:)
    let wsURL = try #require(URL(string: "wss://127.0.0.1:\(server.port)/stream"))
    let directConn = WebSocketConnection(session: pigeon.session, url: wsURL)
    let first: Envelope = try await directConn.receive(Envelope.self)
    #expect(first == Envelope(kind: "welcome", sequence: 1))

    // Binary JSON frame decodes cleanly via receive(_:)
    let binaryJSON = try JSONEncoder().encode(Envelope(kind: "bin", sequence: 2))
    try await directConn.send(data: binaryJSON)
    let decodedBinary: Envelope = try await directConn.receive(Envelope.self)
    #expect(decodedBinary == Envelope(kind: "bin", sequence: 2))

    // Invalid JSON throws DecodingError
    try await directConn.send(text: "not-json")
    await #expect(throws: DecodingError.self) {
      let _: Envelope = try await directConn.receive(Envelope.self)
    }

    // Cancelling consumer Task closes the connection via onTermination
    let stream = directConn.messages()
    let consumerTask = Task {
      for try await _ in stream {}
    }
    consumerTask.cancel()
    _ = try? await consumerTask.value
    await AsyncTestWait.expect(timeout: .seconds(2)) {
      do {
        try await directConn.send(text: "should-fail")
        return false
      } catch WebSocketError.alreadyClosed {
        return true
      } catch {
        return false
      }
    }

    // decodedMessages(_:makeDecoder:) with custom snake-case decoder + clean termination on close()
    let server2 = try await LoopbackTLSServer.start(
      mode: .webSocket(greeting: #"{"event_kind":"snake_case_ok"}"#),
      clientAuth: .none
    )
    defer { server2.stop() }
    let pigeon2 = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server2.serverFingerprint]))
    )
    pigeon2.port = Int(server2.port)
    let conn2 = try await pigeon2.openWebSocket(path: ["stream"])
    var collected: [SnakeCaseEnvelope] = []
    for try await item in conn2.decodedMessages(SnakeCaseEnvelope.self, makeDecoder: {
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return decoder
    }) {
      collected.append(item)
      await conn2.close()
    }
    #expect(collected == [SnakeCaseEnvelope(eventKind: "snake_case_ok")])
  }

  @Test("Concurrent send() succeeds while receive() is awaiting a frame")
  func concurrentSendWhileReceiving() async throws {
    let server = try await LoopbackTLSServer.start(mode: .webSocket(greeting: nil), clientAuth: .none)
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
    )
    pigeon.port = Int(server.port)

    let connection = try await pigeon.openWebSocket(path: ["duplex"])
    let receiveTask = Task {
      try await connection.receive()
    }
    // Yield so receiveTask enters `connection.receive()` before `send` runs, without wall-clock sleep.
    await Task.yield()
    try await connection.send(text: "concurrent")
    let received = try await receiveTask.value
    #expect(received == .text("echo:concurrent"))
    await connection.close()
  }

  @Test("Post-close connect, send, receive, and ping fail with WebSocketError.alreadyClosed")
  func operationsAfterCloseFail() async throws {
    let server = try await LoopbackTLSServer.start(mode: .webSocket(greeting: nil), clientAuth: .none)
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
    )
    pigeon.port = Int(server.port)

    let connection = try await pigeon.openWebSocket(path: ["events"])
    // Double connect() is idempotent
    try await connection.connect()
    await connection.close()

    await #expect(throws: WebSocketError.alreadyClosed) {
      try await connection.connect()
    }
    await #expect(throws: WebSocketError.alreadyClosed) {
      try await connection.send(text: "after-close")
    }
    await #expect(throws: WebSocketError.alreadyClosed) {
      _ = try await connection.receive()
    }
    await #expect(throws: WebSocketError.alreadyClosed) {
      try await connection.ping()
    }
  }

  @Test("Server-initiated close populates closeCode and closeReason")
  func serverInitiatedClosePopulatesCloseMetadata() async throws {
    let server = try await LoopbackTLSServer.start(mode: .webSocket(greeting: "hi"), clientAuth: .none)
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
    )
    pigeon.port = Int(server.port)

    let connection = try await pigeon.openWebSocket(path: ["events"])
    _ = try await connection.receive()
    server.closeActiveWebSockets(code: .protocolCode(.goingAway), reason: Data("shutdown".utf8))

    do {
      _ = try await connection.receive()
      Issue.record("Expected receive() to throw after server-initiated close")
    } catch {
      // Expected close termination
    }
    #expect(await connection.closeCode == .goingAway)
    #expect(await connection.closeReason == Data("shutdown".utf8))
    await connection.close()
  }

  @Test("HTTP upgrade rejection surfaces WebSocketError.upgradeRejected across receive, ping, and messages()")
  func upgradeRejectionSurfacesStatusCode() async throws {
    for status in [403, 503] {
      let server = try await LoopbackTLSServer.start(
        mode: .rejectWebSocketUpgrade(statusCode: status, reasonPhrase: status == 403 ? "Forbidden" : "Unavailable"),
        clientAuth: .none
      )
      defer { server.stop() }

      let pigeon = Pigeon(
        host: "127.0.0.1",
        tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
      )
      pigeon.port = Int(server.port)

      let conn1 = try await pigeon.openWebSocket(path: ["events"], queryItems: [URLQueryItem(name: "since", value: "7")])
      await #expect(throws: WebSocketError.upgradeRejected(statusCode: status)) {
        _ = try await conn1.receive()
      }
      #expect(await conn1.httpResponse?.statusCode == status)
      #expect(server.capturedHTTPRequests.first?.target == "/events?since=7")
      await conn1.close()

      let conn2 = try await pigeon.openWebSocket(path: ["events"])
      await #expect(throws: WebSocketError.upgradeRejected(statusCode: status)) {
        try await conn2.ping()
      }
      await conn2.close()

      let conn3 = try await pigeon.openWebSocket(path: ["events"])
      await #expect(throws: WebSocketError.upgradeRejected(statusCode: status)) {
        for try await _ in conn3.messages() {}
      }
      await conn3.close()
    }
  }

  @Test("WebSocket rejects untrusted server certificate when server SPKI pin mismatches")
  func untrustedServerFailsTLSHandshake() async throws {
    let server = try await LoopbackTLSServer.start(mode: .webSocket(greeting: "hello"), clientAuth: .none)
    defer { server.stop() }

    let wrongPin = try SPKIFingerprint(sha256Digest: Data(repeating: 0xAA, count: 32))
    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([wrongPin]))
    )
    pigeon.port = Int(server.port)

    let connection = try await pigeon.openWebSocket(path: ["events"])
    let error = await #expect(throws: URLError.self) {
      _ = try await connection.receive()
    }
    #expect(error?.code == .cancelled || error?.code == .serverCertificateUntrusted)
    await connection.close()
  }

  @Test("Pigeon.openWebSocket handles http->ws scheme, invalid URL, throwing interceptor, EncodingError, and errorDescriptions")
  func openWebSocketURLBuildingAndErrorPaths() async throws {
    let pigeon = Pigeon(host: "127.0.0.1")
    pigeon.scheme = .http
    pigeon.port = 9999
    let wsConnection = try await pigeon.openWebSocket(path: ["socket"])
    await wsConnection.close()

    // Invalid URL components (unclosed IPv6 host bracket produces nil URL)
    let badPigeon = Pigeon(host: "[invalid")
    await #expect(throws: WebSocketError.invalidURL) {
      _ = try await badPigeon.openWebSocket(path: ["ws"])
    }

    // Throwing interceptor prevents opening
    let interceptedPigeon = Pigeon(host: "127.0.0.1")
    interceptedPigeon.interceptors = [ThrowingInterceptor()]
    await #expect(throws: ThrowingInterceptor.SentinelError.self) {
      _ = try await interceptedPigeon.openWebSocket(path: ["ws"])
    }

    // EncodingError bubbles from send(_:encoder:)
    let encodingPigeon = Pigeon(host: "127.0.0.1")
    let conn = try await encodingPigeon.openWebSocket(url: try #require(URL(string: "wss://127.0.0.1:9999/ws")))
    await #expect(throws: EncodingError.self) {
      try await conn.send(["bad": Double.nan])
    }
    await conn.close()

    #expect(WebSocketError.alreadyClosed.errorDescription?.isEmpty == false)
    #expect(WebSocketError.upgradeRejected(statusCode: 403).errorDescription?.contains("403") == true)
    #expect(WebSocketError.invalidJSONPayload.errorDescription?.isEmpty == false)
    #expect(WebSocketError.invalidURL.errorDescription?.isEmpty == false)
  }

  @Test("Cancelling Task suspended in ping() unblocks promptly with CancellationError")
  func pingTaskCancellationUnblocksPromptly() async throws {
    let server = try await LoopbackTLSServer.start(
      mode: .webSocket(greeting: "ready", replyToPing: false),
      clientAuth: .none
    )
    defer { server.stop() }

    let pigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([server.serverFingerprint]))
    )
    pigeon.port = Int(server.port)
    let connection = try await pigeon.openWebSocket(path: ["events"])
    #expect(try await connection.receive() == .text("ready"))

    let pingTask = Task {
      try await connection.ping()
    }
    await Task.yield()
    pingTask.cancel()

    await #expect(throws: CancellationError.self) {
      try await pingTask.value
    }
    await connection.close()
  }
}
#endif
