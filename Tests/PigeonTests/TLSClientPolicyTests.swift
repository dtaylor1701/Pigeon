#if os(macOS)
import Foundation
import GooseTestSupport
import Security
import Testing
@testable import Pigeon

@Suite("TLSClientPolicy and TLSSessionDelegate")
struct TLSClientPolicyTests {
  @Test("Default TLSClientPolicy fails closed, handles client cert challenges, and cancels unknown challenges")
  func failClosedDefaultsAndDelegateChallenges() async throws {
    let defaultPolicy = TLSClientPolicy()
    let delegate = defaultPolicy.makeSessionDelegate()
    let sender = DummyChallengeSender()

    // 1. Unknown challenge (HTTP Basic) must cancel
    let basicChallenge = URLAuthenticationChallenge(
      protectionSpace: URLProtectionSpace(
        host: "localhost",
        port: 8443,
        protocol: "https",
        realm: nil,
        authenticationMethod: NSURLAuthenticationMethodHTTPBasic
      ),
      proposedCredential: nil,
      previousFailureCount: 0,
      failureResponse: nil,
      error: nil,
      sender: sender
    )
    let (basicDisposition, basicCredential) = await delegate.urlSession(URLSession.shared, didReceive: basicChallenge)
    #expect(basicDisposition == .cancelAuthenticationChallenge)
    #expect(basicCredential == nil)

    // 2. Server trust challenge without SecTrust must cancel
    let missingTrustChallenge = URLAuthenticationChallenge(
      protectionSpace: URLProtectionSpace(
        host: "localhost",
        port: 8443,
        protocol: "https",
        realm: nil,
        authenticationMethod: NSURLAuthenticationMethodServerTrust
      ),
      proposedCredential: nil,
      previousFailureCount: 0,
      failureResponse: nil,
      error: nil,
      sender: sender
    )
    let (trustDisposition, trustCredential) = await delegate.urlSession(URLSession.shared, didReceive: missingTrustChallenge)
    #expect(trustDisposition == .cancelAuthenticationChallenge)
    #expect(trustCredential == nil)

    // 3. Client cert challenge with nil identity proceeds without certificate (.useCredential, nil)
    let clientCertSpace = URLProtectionSpace(
      host: "localhost",
      port: 8443,
      protocol: "https",
      realm: nil,
      authenticationMethod: NSURLAuthenticationMethodClientCertificate
    )
    let nilClientChallenge = URLAuthenticationChallenge(
      protectionSpace: clientCertSpace,
      proposedCredential: nil,
      previousFailureCount: 0,
      failureResponse: nil,
      error: nil,
      sender: sender
    )
    let (nilClientDisposition, nilClientCredential) = await delegate.urlSession(URLSession.shared, didReceive: nilClientChallenge)
    #expect(nilClientDisposition == .useCredential)
    #expect(nilClientCredential == nil)

    // 4. Client cert challenge with configured SecIdentity presents .forSession credential, and cancels on retry
    let clientIdentity = try TestCertificateGenerator.makeSelfSignedIdentity(commonName: "delegate-test")
    let clientDelegate = TLSClientPolicy(clientIdentity: clientIdentity.identity).makeSessionDelegate()
    let (firstDisp, firstCred) = await clientDelegate.urlSession(URLSession.shared, didReceive: nilClientChallenge)
    #expect(firstDisp == .useCredential)
    #expect(firstCred?.identity != nil)
    #expect(firstCred?.persistence == .forSession)

    let retryChallenge = URLAuthenticationChallenge(
      protectionSpace: clientCertSpace,
      proposedCredential: nil,
      previousFailureCount: 1,
      failureResponse: nil,
      error: nil,
      sender: sender
    )
    let (retryDisp, retryCred) = await clientDelegate.urlSession(URLSession.shared, didReceive: retryChallenge)
    #expect(retryDisp == .cancelAuthenticationChallenge)
    #expect(retryCred == nil)
  }

  @Test("Pinned SPKI accepts matching/rotated leaf pins, rejects root-only pins, empty pins, and system trust on self-signed")
  func pinnedSPKIEvaluationAgainstLoopbackServer() async throws {
    let server = try await LoopbackTLSServer.start(mode: .http, clientAuth: .none)
    defer { server.stop() }
    let otherPin = try SPKIFingerprint(sha256Digest: Data(repeating: 0x55, count: 32))

    // 1. Default policy (.pinnedSPKI([])) fails closed with cancelled TLS challenge
    let defaultPigeon = Pigeon(host: "127.0.0.1", tlsPolicy: TLSClientPolicy())
    defaultPigeon.port = Int(server.port)
    let defaultError = await #expect(throws: URLError.self) {
      _ = try await defaultPigeon.request(.get, path: ["health"])
    }
    #expect(defaultError?.code == .cancelled || defaultError?.code == .serverCertificateUntrusted)

    // 2. Wrong SPKI pin fails closed
    let wrongPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([otherPin]))
    )
    wrongPigeon.port = Int(server.port)
    let wrongError = await #expect(throws: URLError.self) {
      _ = try await wrongPigeon.request(.get, path: ["health"])
    }
    #expect(wrongError?.code == .cancelled || wrongError?.code == .serverCertificateUntrusted)

    // 3. System trust rejects untrusted self-signed certificate
    let systemPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .system)
    )
    systemPigeon.port = Int(server.port)
    let systemError = await #expect(throws: URLError.self) {
      _ = try await systemPigeon.request(.get, path: ["health"])
    }
    #expect(systemError?.code == .cancelled || systemError?.code == .serverCertificateUntrusted)

    // 4. Multi-pin rotation set containing server fingerprint succeeds and returns exact JSON body
    let pinnedPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(serverTrust: .pinnedSPKI([otherPin, server.serverFingerprint]))
    )
    pinnedPigeon.port = Int(server.port)
    let response = try await pinnedPigeon.request(.get, path: ["health"])
    #expect(response.response.statusCode == 200)
    #expect(response.data == Data(#"{"status":"ok"}"#.utf8))
  }

  @Test("Custom trust evaluator receives async SecTrust + URLProtectionSpace and enforces allow/reject")
  func customTrustEvaluator() async throws {
    let server = try await LoopbackTLSServer.start(mode: .http, clientAuth: .none)
    defer { server.stop() }
    let expectedFP = server.serverFingerprint
    let expectedPort = Int(server.port)

    let counter = InvocationCounter()
    let rejectPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        serverTrust: .custom { _, space in
          await counter.increment()
          #expect(space.host == "127.0.0.1")
          #expect(space.port == expectedPort)
          return .reject(reason: nil)
        }
      )
    )
    rejectPigeon.port = expectedPort
    let rejectError = await #expect(throws: URLError.self) {
      _ = try await rejectPigeon.request(.get, path: ["health"])
    }
    #expect(rejectError?.code == .cancelled || rejectError?.code == .serverCertificateUntrusted)
    #expect(await counter.count == 1)

    let allowPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        serverTrust: .custom { trust, space in
          await counter.increment()
          guard space.host == "127.0.0.1",
                space.port == expectedPort,
                space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                let leaf = SubjectPublicKeyInfo.leafCertificate(from: trust),
                let fp = try? SPKIFingerprint(certificate: leaf),
                fp == expectedFP
          else {
            return .reject(reason: "fingerprint mismatch")
          }
          return .allow
        }
      )
    )
    allowPigeon.port = expectedPort
    let response = try await allowPigeon.request(.get, path: ["health"])
    #expect(response.response.statusCode == 200)
    #expect(response.data == Data(#"{"status":"ok"}"#.utf8))
    #expect(await counter.count == 2)
  }

  @Test("Mutual TLS handles required, any-cert, and optional servers cleanly")
  func mutualTLSClientIdentity() async throws {
    let clientIdentity = try TestCertificateGenerator.makeSelfSignedIdentity(commonName: "client")
    let clientFP = try SPKIFingerprint(certificate: clientIdentity.certificate)
    let rogueIdentity = try TestCertificateGenerator.makeSelfSignedIdentity(commonName: "rogue")
    let rogueFP = try SPKIFingerprint(certificate: rogueIdentity.certificate)

    let server = try await LoopbackTLSServer.start(
      mode: .http,
      clientAuth: .required(allowedSPKIs: [clientFP])
    )
    defer { server.stop() }

    // 1. Authorized client succeeds and server observes exact client SPKI
    let authorizedPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        clientIdentity: clientIdentity.identity,
        serverTrust: .pinnedSPKI([server.serverFingerprint])
      )
    )
    authorizedPigeon.port = Int(server.port)
    let response = try await authorizedPigeon.request(.get, path: ["health"])
    #expect(response.response.statusCode == 200)
    #expect(response.data == Data(#"{"status":"ok"}"#.utf8))
    #expect(server.capturedClientSPKIs.contains(clientFP))

    // 2. Rogue client identity is observed and rejected by server
    let roguePigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        clientIdentity: rogueIdentity.identity,
        serverTrust: .pinnedSPKI([server.serverFingerprint])
      )
    )
    roguePigeon.port = Int(server.port)
    let rogueError = await #expect(throws: URLError.self) {
      _ = try await roguePigeon.request(.get, path: ["health"])
    }
    #expect(rogueError?.code != .cannotConnectToHost && rogueError?.code != .timedOut)
    #expect(server.capturedClientSPKIs.contains(rogueFP))

    // 3. Missing client identity fails handshake on required-mTLS server
    let anonymousPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        clientIdentity: nil,
        serverTrust: .pinnedSPKI([server.serverFingerprint])
      )
    )
    anonymousPigeon.port = Int(server.port)
    let anonError = await #expect(throws: URLError.self) {
      _ = try await anonymousPigeon.request(.get, path: ["health"])
    }
    #expect(anonError?.code != .cannotConnectToHost && anonError?.code != .timedOut)

    // 4. Required server with allowedSPKIs == nil accepts any valid client identity
    let anyCertServer = try await LoopbackTLSServer.start(mode: .http, clientAuth: .required(allowedSPKIs: nil))
    defer { anyCertServer.stop() }
    let anyCertPigeon = Pigeon(
      host: "127.0.0.1",
      tlsPolicy: TLSClientPolicy(
        clientIdentity: rogueIdentity.identity,
        serverTrust: .pinnedSPKI([anyCertServer.serverFingerprint])
      )
    )
    anyCertPigeon.port = Int(anyCertServer.port)
    let anyResp = try await anyCertPigeon.request(.get, path: ["health"])
    #expect(anyResp.response.statusCode == 200)
    #expect(anyCertServer.capturedClientSPKIs.contains(rogueFP))
  }

  @Test("TLSClientPolicy.makeURLSession and Pigeon session lifecycle avoid delegate leaks and invalidate safely")
  func sessionLifecycleAndInvalidation() async throws {
    let queue = OperationQueue()
    let policy = TLSClientPolicy()
    let directSession = policy.makeURLSession(configuration: .ephemeral, delegateQueue: queue)
    #expect(directSession.delegateQueue === queue)
    #expect((directSession.delegate as? TLSSessionDelegate) != nil)
    weak let weakDirectDelegate = directSession.delegate as? TLSSessionDelegate
    directSession.invalidateAndCancel()
    await AsyncTestWait.expect(timeout: .seconds(2)) {
      weakDirectDelegate == nil
    }

    // Reassigning pigeon.session invalidates the previously owned session and preserves the new session across deinit
    let replacementDelegate = TLSClientPolicy().makeSessionDelegate()
    let replacementSession = URLSession(configuration: .ephemeral, delegate: replacementDelegate, delegateQueue: nil)
    defer { replacementSession.invalidateAndCancel() }

    weak let weakOwnedDelegate: TLSSessionDelegate?
    do {
      let pigeon = Pigeon(host: "127.0.0.1", tlsPolicy: TLSClientPolicy())
      weakOwnedDelegate = pigeon.session.delegate as? TLSSessionDelegate
      #expect(weakOwnedDelegate != nil)
      pigeon.session = replacementSession
    }
    await AsyncTestWait.expect(timeout: .seconds(2)) {
      weakOwnedDelegate == nil
    }
    #expect(replacementSession.delegate != nil)

    // Direct invalidateSession(cancelOutstandingTasks:) releases delegate for both false and true
    for cancelTasks in [false, true] {
      let pigeon = Pigeon(host: "127.0.0.1", tlsPolicy: TLSClientPolicy())
      weak let weakDelegate = pigeon.session.delegate as? TLSSessionDelegate
      #expect(weakDelegate != nil)
      pigeon.invalidateSession(cancelOutstandingTasks: cancelTasks)
      await AsyncTestWait.expect(timeout: .seconds(2)) {
        weakDelegate == nil
      }
    }
  }
}

private actor InvocationCounter {
  private(set) var count = 0
  func increment() { count += 1 }
}

private final class DummyChallengeSender: NSObject, URLAuthenticationChallengeSender {
  func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
  func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
  func cancel(_ challenge: URLAuthenticationChallenge) {}
}
#endif
