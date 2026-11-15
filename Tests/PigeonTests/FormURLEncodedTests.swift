import Foundation
import Testing
@testable import Pigeon

@Suite("Form URL-Encoded Request Tests")
struct FormURLEncodedTests {
  @Test("HTTPContentType.formURLEncoded sets application/x-www-form-urlencoded header and aliases urlEncodedForm")
  func contentTypeHeaderAndAlias() {
    #expect(HTTPContentType.formURLEncoded.rawValue == "application/x-www-form-urlencoded")
    #expect(HTTPContentType.urlEncodedForm == .formURLEncoded)
    let header = HTTPContentType.formURLEncoded.asHTTPHeader()
    #expect(header == HTTPHeader(field: .contentType, value: "application/x-www-form-urlencoded"))
  }

  @Test("Pigeon encodes [String: String] body as application/x-www-form-urlencoded when contentType is .formURLEncoded")
  func encodesStringDictionaryBody() async throws {
    let url = try #require(URL(string: "https://api.stripe.com/v1/checkout/sessions"))
    StubURLProtocol.stub(url, status: 200, body: #"{"id":"cs_test_123","url":"https://checkout.stripe.com/c/pay/cs_test_123"}"#)
    defer { StubURLProtocol.clear(url: url) }

    let client = Pigeon(host: "api.stripe.com", relativePath: ["v1"])
    client.session = StubURLProtocol.session()
    client.contentType = .formURLEncoded

    let formFields: [String: String] = [
      "mode": "payment",
      "automatic_tax[enabled]": "true",
      "success_url": "https://ramblelogicllc.com/purchase/success?session_id={CHECKOUT_SESSION_ID}",
      "metadata[product_slug]": "benches",
      "line_items[0][price_data][product_data][name]": "Benches + Pro & Tools = v1"
    ]

    _ = try await client.request(
      .post,
      path: ["checkout", "sessions"],
      body: formFields
    )

    let recorded = try #require(StubURLProtocol.recordedRequests(for: url).last)
    #expect(recorded.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
    let bodyData = try #require(recorded.httpBody)
    let bodyString = try #require(String(data: bodyData, encoding: .utf8))
    let expected = [
      "automatic_tax%5Benabled%5D=true",
      "line_items%5B0%5D%5Bprice_data%5D%5Bproduct_data%5D%5Bname%5D=Benches%20%2B%20Pro%20%26%20Tools%20%3D%20v1",
      "metadata%5Bproduct_slug%5D=benches",
      "mode=payment",
      "success_url=https://ramblelogicllc.com/purchase/success%3Fsession_id%3D%7BCHECKOUT_SESSION_ID%7D"
    ].joined(separator: "&")
    #expect(bodyString == expected)
  }

  @Test("Pigeon encodes typed Encodable struct as application/x-www-form-urlencoded when header overrides Content-Type")
  func encodesTypedStructBodyWithHeaderOverride() async throws {
    let url = try #require(URL(string: "https://oauth2.googleapis.com/token"))
    StubURLProtocol.stub(url, status: 200, body: #"{"access_token":"tok_123"}"#)
    defer { StubURLProtocol.clear(url: url) }

    struct TokenRequest: Encodable {
      let grant_type: String
      let code: String
      let expires_in: Int
      let active: Bool
    }

    let client = Pigeon(host: "oauth2.googleapis.com")
    client.session = StubURLProtocol.session()
    client.contentType = .json

    let header = try #require(HTTPContentType.formURLEncoded.asHTTPHeader())
    _ = try await client.request(
      .post,
      path: ["token"],
      headers: [header],
      body: TokenRequest(grant_type: "authorization_code", code: "a+b&c=d", expires_in: 3600, active: true)
    )

    let recorded = try #require(StubURLProtocol.recordedRequests(for: url).last)
    let bodyData = try #require(recorded.httpBody)
    let bodyString = try #require(String(data: bodyData, encoding: .utf8))
    #expect(bodyString == "active=true&code=a%2Bb%26c%3Dd&expires_in=3600&grant_type=authorization_code")
  }

  @Test("FormURLEncodedEncoder flattens nested objects, arrays, false booleans, omits nil optionals, and rejects top-level scalars/arrays")
  func flattensNestedStructuresAndRejectsNonObjects() throws {
    struct NestedPayload: Encodable {
      struct TaxConfig: Encodable {
        let enabled: Bool
      }
      let mode: String
      let automatic_tax: TaxConfig
      let items: [String]
      let coupon: String?

      func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(automatic_tax, forKey: .automatic_tax)
        try container.encode(items, forKey: .items)
        try container.encodeNil(forKey: .coupon)
      }

      enum CodingKeys: String, CodingKey {
        case mode
        case automatic_tax
        case items
        case coupon
      }
    }

    let formEncoder = FormURLEncodedEncoder()
    let data = try formEncoder.encode(
      NestedPayload(
        mode: "payment",
        automatic_tax: .init(enabled: false),
        items: ["benches", "roost"],
        coupon: nil
      )
    )
    let encodedString = try #require(String(data: data, encoding: .utf8))
    #expect(encodedString == "automatic_tax%5Benabled%5D=false&items%5B0%5D=benches&items%5B1%5D=roost&mode=payment")

    #expect(throws: EncodingError.self) {
      _ = try formEncoder.encode("scalar-string")
    }
    #expect(throws: EncodingError.self) {
      _ = try formEncoder.encode(["array-item-1", "array-item-2"])
    }
  }
}
