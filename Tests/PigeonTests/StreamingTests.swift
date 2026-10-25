import Foundation
import Testing
@testable import Pigeon

@Suite("Streaming")
struct StreamingTests {
  private func collect(_ stream: AsyncThrowingStream<String, Error>) async throws -> [String] {
    var lines: [String] = []
    for try await line in stream { lines.append(line) }
    return lines
  }

  @Test("Lines keep blanks, strip CRLF, handle multi-byte UTF-8, and deliver an unterminated final line")
  func lines() async throws {
    let url = try #require(URL(string: "https://stub.test/lines"))
    StubURLProtocol.stub(url, status: 200, body: "data: 🐦\r\n\r\ndata: café\nlast")
    let lines = try await collect(StubURLProtocol.session().lines(for: URLRequest(url: url)))
    #expect(lines == ["data: 🐦", "", "data: café", "last"])

    let emptyURL = try #require(URL(string: "https://stub.test/empty"))
    StubURLProtocol.stub(emptyURL, status: 200, body: "")
    let emptyLines = try await collect(StubURLProtocol.session().lines(for: URLRequest(url: emptyURL)))
    #expect(emptyLines.isEmpty)
  }

  @Test("Unsuccessful status throws with the response body")
  func unsuccessfulStatus() async throws {
    let url = try #require(URL(string: "https://stub.test/limited"))
    StubURLProtocol.stub(url, status: 429, body: #"{"error":"slow down"}"#)
    await #expect(throws: HTTPStreamError.unsuccessfulStatus(code: 429, body: #"{"error":"slow down"}"#)) {
      _ = try await collect(StubURLProtocol.session().lines(for: URLRequest(url: url)))
    }
  }

  @Test("SSE parser handles comments, multi-line data, ids, bare fields, and trailing events")
  func parser() {
    var parser = ServerSentEventParser()
    let lines = [
      ": keep-alive", "retry: 1000", "event: update", "id: 7", "data: {\"a\":1}", "",
      "data:first", "data: second", "", "data", "", "data: trailing",
    ]
    var events: [ServerSentEvent] = []
    for line in lines {
      if let event = parser.consume(line) { events.append(event) }
    }
    if let event = parser.finish() { events.append(event) }

    #expect(events == [
      ServerSentEvent(event: "update", data: "{\"a\":1}", id: "7"),
      ServerSentEvent(data: "first\nsecond", id: "7"),
      ServerSentEvent(data: "", id: "7"),
      ServerSentEvent(data: "trailing", id: "7"),
    ])
  }

  @Test("Line streams group into events")
  func eventStream() async throws {
    let url = try #require(URL(string: "https://stub.test/events"))
    StubURLProtocol.stub(url, status: 200, body: "event: ping\ndata: 1\n\ndata: 2\n\n")
    var events: [ServerSentEvent] = []
    for try await event in StubURLProtocol.session().lines(for: URLRequest(url: url)).serverSentEvents() {
      events.append(event)
    }
    #expect(events == [ServerSentEvent(event: "ping", data: "1"), ServerSentEvent(data: "2")])
  }

  @Test("AsyncBytes allLines, serverSentEvents, and utf8String preserve response access and blank lines")
  func asyncBytesLinesAndEvents() async throws {
    let linesURL = try #require(URL(string: "https://stub.test/bytes-lines"))
    StubURLProtocol.stub(linesURL, status: 200, body: "first\r\n\r\nsecond\ntrailing")
    let (lineBytes, lineResponse) = try await StubURLProtocol.session().bytes(for: URLRequest(url: linesURL))
    #expect((lineResponse as? HTTPURLResponse)?.statusCode == 200)
    let lines = try await collect(lineBytes.allLines())
    #expect(lines == ["first", "", "second", "trailing"])

    let eventsURL = try #require(URL(string: "https://stub.test/bytes-events"))
    StubURLProtocol.stub(eventsURL, status: 200, body: ": comment\r\nid: 42\r\nevent: update\r\ndata: hello\r\ndata: world\r\n\r\ndata: final")
    let (eventBytes, eventResponse) = try await StubURLProtocol.session().bytes(for: URLRequest(url: eventsURL))
    #expect((eventResponse as? HTTPURLResponse)?.statusCode == 200)
    var events: [ServerSentEvent] = []
    for try await event in eventBytes.serverSentEvents() {
      events.append(event)
    }
    #expect(events == [
      ServerSentEvent(event: "update", data: "hello\nworld", id: "42"),
      ServerSentEvent(data: "final", id: "42"),
    ])

    let bodyURL = try #require(URL(string: "https://stub.test/bytes-body"))
    StubURLProtocol.stub(bodyURL, status: 200, body: "full body text")
    let (bodyBytes, _) = try await StubURLProtocol.session().bytes(for: URLRequest(url: bodyURL))
    #expect(try await bodyBytes.utf8String() == "full body text")
  }
}
