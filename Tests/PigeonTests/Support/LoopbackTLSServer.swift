#if os(macOS)
import Foundation
import Goose
import Network
import Security
@testable import Pigeon

/// An ephemeral loopback TLS 1.3 server built on `Network.framework` (`NWListener`) for `PigeonTests`.
///
/// Supports HTTP/1.1 (`mode == .http`), WebSocket (`mode == .webSocket`), and upgrade rejections with configurable
/// client certificate requirements, capturing observed client SPKI fingerprints, HTTP request heads, and WebSocket
/// frames for assertions.
///
/// `@unchecked Sendable` invariant: `port` is written once during `start` before returning; all mutable collections
/// (`listener`, `connections`, `observedClientSPKIs`, `receivedHTTPRequests`, `receivedWebSocketMessages`) are
/// synchronized via `lock`.
final class LoopbackTLSServer: @unchecked Sendable {
  enum Mode: Sendable {
    case http
    case webSocket(greeting: String? = nil, replyToPing: Bool = true)
    case rejectWebSocketUpgrade(statusCode: Int, reasonPhrase: String = "Forbidden")
  }

  enum ClientAuth: Sendable {
    case none
    case required(allowedSPKIs: Set<SPKIFingerprint>? = nil)
  }

  enum CapturedMessage: Equatable, Sendable {
    case text(String)
    case data(Data)
  }

  struct CapturedHTTPRequest: Equatable, Sendable {
    let method: String
    let target: String
    let headers: [String: String]
  }

  private(set) var port: UInt16 = 0
  let serverIdentity: SecIdentity
  let serverCertificate: SecCertificate
  let serverFingerprint: SPKIFingerprint

  private let queue = DispatchQueue(label: "pigeon.tests.loopback-tls-server")
  private let lock = NSLock()
  private var listener: NWListener?
  private var connections: [NWConnection] = []
  private var observedClientSPKIs: [SPKIFingerprint?] = []
  private var receivedHTTPRequests: [CapturedHTTPRequest] = []
  private var receivedWebSocketMessages: [CapturedMessage] = []

  var capturedClientSPKIs: [SPKIFingerprint?] {
    lock.withLock { observedClientSPKIs }
  }

  var capturedHTTPRequests: [CapturedHTTPRequest] {
    lock.withLock { receivedHTTPRequests }
  }

  var capturedWebSocketMessages: [CapturedMessage] {
    lock.withLock { receivedWebSocketMessages }
  }

  private init(
    serverIdentity: SecIdentity,
    serverCertificate: SecCertificate,
    serverFingerprint: SPKIFingerprint
  ) {
    self.serverIdentity = serverIdentity
    self.serverCertificate = serverCertificate
    self.serverFingerprint = serverFingerprint
  }

  deinit {
    stop()
  }

  func stop() {
    let activeListener = lock.withLock {
      let current = listener
      listener = nil
      return current
    }
    activeListener?.cancel()
    let active = lock.withLock {
      let current = connections
      connections.removeAll()
      return current
    }
    for connection in active {
      connection.cancel()
    }
  }

  /// Sends a text frame to every currently connected WebSocket client.
  func broadcastWebSocketText(_ text: String) {
    let active = lock.withLock { connections }
    for connection in active {
      sendWebSocketText(text, on: connection)
    }
  }

  /// Initiates a WebSocket close frame with `code` and `reason` on every active connection.
  func closeActiveWebSockets(
    code: NWProtocolWebSocket.CloseCode = .protocolCode(.goingAway),
    reason: Data? = nil
  ) {
    let active = lock.withLock { connections }
    for connection in active {
      let closeMeta = NWProtocolWebSocket.Metadata(opcode: .close)
      closeMeta.closeCode = code
      let closeContext = NWConnection.ContentContext(identifier: "close", metadata: [closeMeta])
      connection.send(content: reason, contentContext: closeContext, isComplete: true, completion: .contentProcessed { _ in
        connection.cancel()
      })
    }
  }

  /// Starts a loopback TLS 1.3 server on `127.0.0.1` with an OS-assigned ephemeral port.
  static func start(
    mode: Mode = .http,
    clientAuth: ClientAuth = .none
  ) async throws -> LoopbackTLSServer {
    let generated = try TestCertificateGenerator.makeSelfSignedIdentity(commonName: "localhost")
    let fingerprint = try SPKIFingerprint(certificate: generated.certificate)
    let server = LoopbackTLSServer(
      serverIdentity: generated.identity,
      serverCertificate: generated.certificate,
      serverFingerprint: fingerprint
    )

    let tlsOptions = NWProtocolTLS.Options()
    let secOptions = tlsOptions.securityProtocolOptions
    if let secIdentity = sec_identity_create(generated.identity) {
      sec_protocol_options_set_local_identity(secOptions, secIdentity)
    }
    sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv13)
    sec_protocol_options_set_max_tls_protocol_version(secOptions, .TLSv13)
    sec_protocol_options_add_tls_application_protocol(secOptions, "http/1.1")

    switch clientAuth {
    case .none:
      break
    case .required(let allowed):
      sec_protocol_options_set_peer_authentication_required(secOptions, true)
      sec_protocol_options_set_verify_block(
        secOptions,
        { [weak server] _, secTrust, complete in
          let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
          let leaf = SubjectPublicKeyInfo.leafCertificate(from: trust)
          let clientFP = leaf.flatMap { try? SPKIFingerprint(certificate: $0) }
          server?.recordObservedClientSPKI(clientFP)
          guard let clientFP else {
            complete(false)
            return
          }
          if let allowed {
            complete(allowed.contains(clientFP))
          } else {
            complete(true)
          }
        },
        server.queue
      )
    }

    let parameters = NWParameters(tls: tlsOptions)
    parameters.allowLocalEndpointReuse = true
    if case .webSocket = mode {
      let wsOptions = NWProtocolWebSocket.Options()
      wsOptions.autoReplyPing = false
      wsOptions.setClientRequestHandler(server.queue) { [weak server] subprotocols, headers in
        var capturedHeaders: [String: String] = [:]
        for header in headers {
          capturedHeaders[header.name.lowercased()] = header.value
        }
        if !subprotocols.isEmpty {
          capturedHeaders["sec-websocket-protocol"] = subprotocols.joined(separator: ", ")
        }
        server?.recordHTTPRequest(CapturedHTTPRequest(method: "GET", target: "/", headers: capturedHeaders))
        return NWProtocolWebSocket.Response(status: .accept, subprotocol: subprotocols.first)
      }
      parameters.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
    }

    let listener = try NWListener(using: parameters, on: .any)
    server.lock.withLock {
      server.listener = listener
    }

    let startResult: Result<UInt16, any Error> = await withCheckedContinuation { continuation in
      let resumeOnce = ResumeOnce<Result<UInt16, any Error>>(continuation)
      listener.stateUpdateHandler = { [weak listener] state in
        switch state {
        case .ready:
          resumeOnce.resume(.success(listener?.port?.rawValue ?? 0))
        case .failed(let error):
          resumeOnce.resume(.failure(error))
        case .cancelled:
          resumeOnce.resume(.failure(CancellationError()))
        default:
          break
        }
      }
      listener.newConnectionHandler = { [weak server] connection in
        server?.accept(connection, mode: mode)
      }
      listener.start(queue: server.queue)
    }

    server.port = try startResult.get()
    return server
  }

  private func recordObservedClientSPKI(_ fingerprint: SPKIFingerprint?) {
    lock.withLock {
      observedClientSPKIs.append(fingerprint)
    }
  }

  private func recordHTTPRequest(_ request: CapturedHTTPRequest) {
    lock.withLock {
      receivedHTTPRequests.append(request)
    }
  }

  private func recordWebSocketMessage(_ message: CapturedMessage) {
    lock.withLock {
      receivedWebSocketMessages.append(message)
    }
  }

  private func accept(_ connection: NWConnection, mode: Mode) {
    lock.withLock {
      connections.append(connection)
    }
    connection.stateUpdateHandler = { [weak self] state in
      if case .ready = state {
        switch mode {
        case .http:
          self?.handleHTTP(on: connection)
        case .webSocket(let greeting, let replyToPing):
          self?.handleWebSocketStart(on: connection, greeting: greeting, replyToPing: replyToPing)
        case .rejectWebSocketUpgrade(let statusCode, let reasonPhrase):
          self?.handleHTTPRejection(on: connection, statusCode: statusCode, reasonPhrase: reasonPhrase)
        }
      }
    }
    connection.start(queue: queue)
  }

  private func handleHTTP(on connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, error in
      guard error == nil, let data, !data.isEmpty else {
        connection.cancel()
        return
      }
      if let parsed = Self.parseHTTPRequest(data) {
        self?.recordHTTPRequest(parsed)
      }
      let body = Data(#"{"status":"ok"}"#.utf8)
      let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      var payload = Data(header.utf8)
      payload.append(body)
      connection.send(content: payload, completion: .contentProcessed { _ in
        connection.cancel()
      })
    }
  }

  private func handleHTTPRejection(on connection: NWConnection, statusCode: Int, reasonPhrase: String) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
      if let data, let parsed = Self.parseHTTPRequest(data) {
        self?.recordHTTPRequest(parsed)
      }
      let body = Data(reasonPhrase.lowercased().utf8)
      let header = "HTTP/1.1 \(statusCode) \(reasonPhrase)\r\nContent-Type: text/plain\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
      var payload = Data(header.utf8)
      payload.append(body)
      connection.send(content: payload, completion: .contentProcessed { _ in
        connection.cancel()
      })
    }
  }

  private func handleWebSocketStart(on connection: NWConnection, greeting: String?, replyToPing: Bool) {
    if let greeting {
      sendWebSocketText(greeting, on: connection)
    }
    receiveNextWebSocketMessage(on: connection, replyToPing: replyToPing)
  }

  private func receiveNextWebSocketMessage(on connection: NWConnection, replyToPing: Bool) {
    connection.receiveMessage { [weak self] content, context, _, error in
      guard let self, error == nil else {
        connection.cancel()
        return
      }
      if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
        switch metadata.opcode {
        case .text:
          let text = String(decoding: content ?? Data(), as: UTF8.self)
          self.recordWebSocketMessage(.text(text))
          self.sendWebSocketText("echo:\(text)", on: connection)
        case .binary:
          let data = content ?? Data()
          self.recordWebSocketMessage(.data(data))
          self.sendWebSocketBinary(data, on: connection)
        case .ping:
          if replyToPing {
            let pongMeta = NWProtocolWebSocket.Metadata(opcode: .pong)
            let pongContext = NWConnection.ContentContext(identifier: "pong", metadata: [pongMeta])
            connection.send(content: content, contentContext: pongContext, isComplete: true, completion: .contentProcessed { _ in })
          }
        case .close:
          let closeMeta = NWProtocolWebSocket.Metadata(opcode: .close)
          closeMeta.closeCode = metadata.closeCode
          let closeContext = NWConnection.ContentContext(identifier: "close", metadata: [closeMeta])
          connection.send(content: content, contentContext: closeContext, isComplete: true, completion: .contentProcessed { _ in
            connection.cancel()
          })
          return
        default:
          break
        }
      }
      self.receiveNextWebSocketMessage(on: connection, replyToPing: replyToPing)
    }
  }

  private func sendWebSocketText(_ text: String, on connection: NWConnection) {
    let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
    let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
    connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
  }

  private func sendWebSocketBinary(_ data: Data, on connection: NWConnection) {
    let metadata = NWProtocolWebSocket.Metadata(opcode: .binary)
    let context = NWConnection.ContentContext(identifier: "binary", metadata: [metadata])
    connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
  }

  private static func parseHTTPRequest(_ data: Data) -> CapturedHTTPRequest? {
    let raw = String(decoding: data, as: UTF8.self)
    let lines = raw.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count >= 2 else { return nil }
    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      if line.isEmpty { break }
      if let colon = line.firstIndex(of: ":") {
        let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        headers[name] = value
      }
    }
    return CapturedHTTPRequest(method: String(parts[0]), target: String(parts[1]), headers: headers)
  }
}
#endif
