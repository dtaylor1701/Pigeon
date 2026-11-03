import Foundation
import Testing
@testable import Pigeon

@Suite("HTTP Authorization and Header Injection Tests")
struct HTTPAuthorizationTests {
  @Test("HTTPAuthorization generates correct header values")
  func authorizationHeaderValues() {
    let bearer = HTTPAuthorization.bearer(token: "my-jwt-token")
    #expect(bearer.headerValue == "Bearer my-jwt-token")
    #expect(bearer.asHTTPHeader()?.field == "Authorization")
    #expect(bearer.asHTTPHeader()?.value == "Bearer my-jwt-token")

    let basic = HTTPAuthorization.basic(username: "admin", password: "secret")
    let expectedBasic = "Basic " + Data("admin:secret".utf8).base64EncodedString()
    #expect(basic.headerValue == expectedBasic)
    #expect(basic.asHTTPHeader()?.value == expectedBasic)

    let custom = HTTPAuthorization.other(value: "CustomScheme xyz")
    #expect(custom.headerValue == "CustomScheme xyz")
    #expect(custom.asHTTPHeader()?.value == "CustomScheme xyz")
  }

  @Test("Pigeon injects authorization, content type, and user agent into request")
  func pigeonHeaderInjection() async throws {
    let url = try #require(URL(string: "https://auth-injection.test/api/v1/profile"))
    StubURLProtocol.stub(url, status: 200, body: #"{"profile":"ok"}"#)

    let pigeon = Pigeon(host: "auth-injection.test", relativePath: ["api", "v1"])
    pigeon.session = StubURLProtocol.session()
    pigeon.authorization = .bearer(token: "token-abc-123")
    pigeon.contentType = .json
    pigeon.userAgent = "PigeonClient/2.2.0"

    let _: ResponseData = try await pigeon.request(.get, path: "profile")

    let requests = StubURLProtocol.recordedRequests(for: url)
    let recorded = try #require(requests.last)

    #expect(recorded.value(forHTTPHeaderField: "Authorization") == "Bearer token-abc-123")
    #expect(recorded.value(forHTTPHeaderField: "Content-Type") == "application/json")
    #expect(recorded.value(forHTTPHeaderField: "User-Agent") == "PigeonClient/2.2.0")
  }
}
