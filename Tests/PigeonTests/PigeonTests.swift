import Foundation
import Testing
@testable import Pigeon

@Suite("Pigeon Tests")
struct PigeonTests {
  let pigeon: Pigeon

  init() {
    pigeon = Pigeon(host: "pokeapi.co", relativePath: ["api", "v2"])
    pigeon.session = StubURLProtocol.session()
  }

  @Test func requestWithURL() async throws {
    let url = try #require(URL(string: "https://pokeapi.co/api/v2/pokemon/charmander-url"))
    StubURLProtocol.stub(
      url,
      status: 200,
      body: #"{"id":4,"name":"charmander","base_experience":62}"#
    )
    defer { StubURLProtocol.clear(url: url) }

    _ = try await pigeon.request(
      .get,
      url: url,
      headers: []
    )
  }

  @Test func requestWithPath() async throws {
    let url = try #require(URL(string: "https://pokeapi.co/api/v2/pokemon/charmander-path"))
    StubURLProtocol.stub(
      url,
      status: 200,
      body: #"{"id":4,"name":"charmander","base_experience":62}"#
    )
    defer { StubURLProtocol.clear(url: url) }

    _ = try await pigeon.request(
      .get,
      path: ["pokemon", "charmander-path"]
    )
  }

  @Test func requestTypedResponse() async throws {
    let url = try #require(URL(string: "https://pokeapi.co/api/v2/pokemon/charmander-typed"))
    let pokemonJson = """
    {
      "id": 4,
      "name": "charmander",
      "height": 6.0,
      "weight": 85.0,
      "species": {
        "name": "charmander",
        "url": "https://pokeapi.co/api/v2/pokemon-species/4/"
      },
      "abilities": []
    }
    """
    StubURLProtocol.stub(url, status: 200, body: pokemonJson)
    defer { StubURLProtocol.clear(url: url) }

    pigeon.decoder.keyDecodingStrategy = .convertFromSnakeCase
    let charmander: Pokemon = try await pigeon.request(
      .get,
      path: ["pokemon", "charmander-typed"]
    )
    #expect(charmander.name == "charmander")
    #expect(charmander.height == 6.0)
  }

  @Test func postWithBodyData() async throws {
    let url = try #require(URL(string: "https://httpbin.org/post-body-data"))
    StubURLProtocol.stub(url, status: 200, body: #"{"data":"ok"}"#)
    defer { StubURLProtocol.clear(url: url) }

    let user = User(name: "Test user", job: "dog walker")
    let data = try JSONEncoder().encode(user)

    let pigeon = Pigeon(host: "httpbin.org")
    pigeon.session = StubURLProtocol.session()
    pigeon.userAgent = "PigeonTests"

    _ = try await pigeon.request(.post, path: "post-body-data", body: data)
  }

  @Test func postWithTypedBody() async throws {
    let url = try #require(URL(string: "https://httpbin.org/post-typed-body"))
    StubURLProtocol.stub(
      url,
      status: 200,
      body: #"{"json":{"name":"Test user","job":"dog walker"}}"#
    )
    defer { StubURLProtocol.clear(url: url) }

    let user = User(name: "Test user", job: "dog walker")

    let pigeon = Pigeon(host: "httpbin.org")
    pigeon.session = StubURLProtocol.session()
    pigeon.userAgent = "PigeonTests"

    struct HttpBinResponse: Decodable {
      let json: User
    }

    let response: HttpBinResponse = try await pigeon.request(.post, path: "post-typed-body", body: user)

    #expect(response.json.name == "Test user")
  }
}
