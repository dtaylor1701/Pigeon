import Foundation
import Testing
@testable import Pigeon

@Suite("Error Decoding Tests")
struct ErrorDecodingTests {
  struct APIErrorPayload: Codable, Error, Equatable, Sendable {
    let code: String
    let message: String
  }

  enum AppDomainError: Error, Equatable {
    case apiError(code: String, message: String)
  }

  struct CustomAPIErrorDecoder: HTTPErrorDecoder {
    func decodeError(from responseData: ResponseData) throws -> (any Error)? {
      guard let payload = try? responseData.decodeError(using: JSONDecoder()) as APIErrorPayload else {
        return nil
      }
      return AppDomainError.apiError(code: payload.code, message: payload.message)
    }
  }

  struct ExpectedModel: Decodable, Equatable {
    let id: Int
    let name: String
  }

  @Test("Custom HTTPErrorDecoder decodes domain-specific error payload on non-2xx status")
  func customErrorDecoder() async throws {
    let url = try #require(URL(string: "https://error-custom.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    let errorJson = #"{"code":"INVALID_CREDENTIALS","message":"Token expired"}"#
    StubURLProtocol.stub(url, status: 401, body: errorJson)

    let pigeon = Pigeon(host: "error-custom.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.errorDecoder = CustomAPIErrorDecoder()

    await #expect(throws: AppDomainError.apiError(code: "INVALID_CREDENTIALS", message: "Token expired")) {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    }
  }

  @Test("DecodableHTTPErrorDecoder automatically decodes conforming Error & Decodable models")
  func decodableHTTPErrorDecoder() async throws {
    let url = try #require(URL(string: "https://error-generic-decoder.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    let errorJson = #"{"code":"FORBIDDEN","message":"Access denied"}"#
    StubURLProtocol.stub(url, status: 403, body: errorJson)

    let pigeon = Pigeon(host: "error-generic-decoder.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.errorDecoder = DecodableHTTPErrorDecoder<APIErrorPayload>()

    await #expect(throws: APIErrorPayload(code: "FORBIDDEN", message: "Access denied")) {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
    }
  }

  @Test("ResponseData.decodeError directly deserializes typed error model")
  func responseDataDecodeError() throws {
    let url = try #require(URL(string: "https://error-direct.test/path"))
    let errorJson = #"{"code":"RATE_LIMITED","message":"Too many requests"}"#
    let response = try #require(
      HTTPURLResponse(
        url: url,
        statusCode: 429,
        httpVersion: nil,
        headerFields: nil
      )
    )
    let responseData = ResponseData(response: response, data: Data(errorJson.utf8))

    let decoded: APIErrorPayload = try responseData.decodeError()
    #expect(decoded == APIErrorPayload(code: "RATE_LIMITED", message: "Too many requests"))
  }

  @Test("ResponseData.decode throws DecodingError when raw data does not match model schema")
  func responseDataDecodeFailure() throws {
    let url = try #require(URL(string: "https://error-schema-fail.test/path"))
    let invalidJson = #"{"code": 12345, "message": false}"#
    let response = try #require(HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil))
    let responseData = ResponseData(response: response, data: Data(invalidJson.utf8))

    #expect(throws: DecodingError.self) {
      let _: APIErrorPayload = try responseData.decode()
    }
  }

  @Test("Pigeon falls back to PigeonError.responseError when custom decoder returns nil")
  func fallbackWhenDecoderReturnsNil() async throws {
    let url = try #require(URL(string: "https://error-fallback.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 404, body: "Raw Not Found HTML")

    let pigeon = Pigeon(host: "error-fallback.test")
    pigeon.session = StubURLProtocol.session()
    pigeon.errorDecoder = CustomAPIErrorDecoder()

    do {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
      Issue.record("Expected PigeonError.responseError to be thrown")
    } catch let PigeonError.responseError(response, body) {
      #expect(response.statusCode == 404)
      #expect(body == "Raw Not Found HTML")
    } catch {
      Issue.record("Unexpected error thrown: \(error)")
    }
  }

  @Test("DecodingError bubbles cleanly when 200 response JSON fails schema validation")
  func decodingErrorBubbling() async throws {
    let url = try #require(URL(string: "https://error-decoding.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stub(url, status: 200, body: #"{"id":"not-an-integer","name":"Test"}"#)

    let pigeon = Pigeon(host: "error-decoding.test")
    pigeon.session = StubURLProtocol.session()

    await #expect(throws: DecodingError.self) {
      let _: ExpectedModel = try await pigeon.request(.get, url: url, headers: [])
    }
  }

  @Test("Network URLError bubbles when host cannot be reached")
  func networkFailureBubbling() async throws {
    let url = try #require(URL(string: "https://error-network.test/path"))
    defer { StubURLProtocol.clear(url: url) }

    StubURLProtocol.stubError(url, error: URLError(.cannotConnectToHost))

    let pigeon = Pigeon(host: "error-network.test")
    pigeon.session = StubURLProtocol.session()

    do {
      let _: ResponseData = try await pigeon.request(.get, url: url, headers: [])
      Issue.record("Expected URLError to be thrown")
    } catch let urlError as URLError {
      #expect(urlError.code == .cannotConnectToHost)
    } catch {
      Issue.record("Unexpected error thrown: \(error)")
    }
  }
}
