// Stories 057 and 058. The messages are ElevenLabs' documented ones (realtime API reference and event reference, read
// 2026-12-22), not anything VoiceKit produces.
import Foundation
import XCTest

@testable import VoiceKit

private let token = "sutkn_SECRET+token/1"

/// A Scribe that answers what it is sent, by the test's script, and says it is ready unless told not to.
private actor FakeScribe: SpeechSocket {
  private var replies: [Result<SpeechSocketMessage, Error>]
  private var waiter: CheckedContinuation<Void, Never>?
  private(set) var sent: [[String: Any]] = []
  private(set) var closed = false
  private let onCommit: [String]
  private let stallCommit: Bool
  private let closeDelay: Duration
  private let stallClose: Bool
  private var commitWaiter: CheckedContinuation<Void, Never>?
  private var closeWaiter: CheckedContinuation<Void, Never>?

  init(
    ready: Bool = true, onCommit: [String] = [], stallCommit: Bool = false,
    closeDelay: Duration = .zero, stallClose: Bool = false
  ) {
    replies = ready ? [.success(.string(started))] : []
    self.onCommit = onCommit
    self.stallCommit = stallCommit
    self.closeDelay = closeDelay
    self.stallClose = stallClose
  }

  nonisolated func open() {}
  func say(_ messages: String...) { push(messages.map { .success(.string($0)) }) }
  func drop(_ error: Error) { push([.failure(error)]) }
  private func push(_ more: [Result<SpeechSocketMessage, Error>]) {
    replies += more
    waiter?.resume(); waiter = nil
  }

  func send(_ message: SpeechSocketMessage) async throws {
    guard case .string(let text) = message,
      let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    else { return XCTFail("Scribe takes JSON text") }
    sent.append(json)
    if json["commit"] as? Bool == true {
      push(onCommit.map { .success(.string($0)) })
      if stallCommit {
        await withCheckedContinuation { commitWaiter = $0 }
        throw URLError(.cancelled)
      }
    }
  }

  func receive() async throws -> SpeechSocketMessage {
    while replies.isEmpty {
      if closed { throw URLError(.cancelled) }
      await withCheckedContinuation { waiter = $0 }
    }
    return try replies.removeFirst().get()
  }

  func close() async {
    if stallClose { await withCheckedContinuation { closeWaiter = $0 } }
    try? await Task.sleep(for: closeDelay)
    closed = true
    commitWaiter?.resume(); commitWaiter = nil
    waiter?.resume(); waiter = nil
  }

  func releaseClose() { closeWaiter?.resume(); closeWaiter = nil }

  var audio: Data {
    sent.reduce(into: Data()) { $0 += Data(base64Encoded: $1["audio_base_64"] as? String ?? "") ?? Data() }
  }
  var commits: [Bool] { sent.map { $0["commit"] as? Bool ?? false } }
}

private let started =
  #"{"message_type":"session_started","session_id":"s1","config":{"sample_rate":16000,"audio_format":"pcm_16000","model_id":"scribe_v3_live"}}"#
private func partial(_ text: String) -> String {
  #"{"message_type":"partial_transcript","text":"\#(text)","turn_probability":0.1}"#
}
private func committed(_ text: String) -> String { #"{"message_type":"committed_transcript","text":"\#(text)"}"# }

final class ScribeSpeechEngineTests: XCTestCase {
  private func engine(
    _ socket: FakeScribe, readyCap: Duration = .seconds(5), finishCap: Duration = .seconds(5),
    settle: Duration = .milliseconds(150), log: LogBox? = nil, captured: CapturedHandshake? = nil
  ) -> ScribeSpeechEngine {
    ScribeSpeechEngine(
      readyCap: readyCap, finishCap: finishCap, settle: settle, log: log.map { box in { box.append($0, $1) } },
      socketFactory: { url in
        captured?.set(url: url, credential: .accessToken(""))
        return socket
      })
  }

  /// The running text after each segment.
  private func texts(_ stream: AsyncThrowingStream<SpeechSegment, Error>) -> Task<[String], Error> {
    Task {
      var transcript = SpeechTranscript()
      var all: [String] = []
      for try await segment in stream { all.append(transcript.update(segment)) }
      return all
    }
  }

  private func waitForAudio(_ socket: FakeScribe, pieces: Int) async throws {
    for _ in 0..<500 {
      if await socket.sent.count >= pieces { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("audio not sent")
  }

  func testTheAddressIsTheDocumentedOneAndAsksForNoRetention() async throws {
    let captured = CapturedHandshake()
    _ = try await engine(FakeScribe(), captured: captured).start { .accessToken(token) }
    let url = try XCTUnwrap(captured.url)
    let parts = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
    XCTAssertEqual(url.scheme, "wss")
    XCTAssertEqual(url.host, "api.elevenlabs.io")
    XCTAssertEqual(url.path, "/v1/speech-to-text/realtime")
    let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(
      items,
      [
        "model_id": "scribe_v3_live", "audio_format": "pcm_16000", "commit_strategy": "manual",
        "enable_logging": "false", "keepalive_interval_ms": "5000", "language_code": "en", "token": token,
      ])
    XCTAssertFalse(url.absoluteString.contains("+"), "a server may read + as a space")
  }

  func testAKeyIsRefusedBeforeAnyConnection() async throws {
    let captured = CapturedHandshake()
    do {
      _ = try await engine(FakeScribe(), captured: captured).start { .apiKey("sk_key") }
      XCTFail("a key must never go in an address")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .missingCredential) }
    XCTAssertNil(captured.url)
  }

  func testSoundGoesInPiecesOfATenthOfASecondAndTheRestWithTheStop() async throws {
    let socket = FakeScribe(onCommit: [committed("done")])
    let engine = engine(socket)
    _ = try await engine.start { .accessToken(token) }
    var fed = Data()
    for step in 0..<12 {
      let chunk = Data(repeating: UInt8(step), count: 682)
      fed += chunk
      try await engine.appendAudio(chunk)
    }
    try await engine.finish()
    let commits = await socket.commits
    XCTAssertEqual(commits, [false, false, true])
    let audio = await socket.audio
    XCTAssertEqual(audio, fed, "every sample once, in order")
    let first = try await XCTUnwrapAsync(await socket.sent.first)
    XCTAssertEqual(first["message_type"] as? String, "input_audio_chunk")
    XCTAssertEqual(first["sample_rate"] as? Int, 16000)
  }

  func testGuessesReplaceAndSettledStretchesStayEvenWhenSaidTwice() async throws {
    // The service settles twice by itself, as it does about every 36 s of speech, the second time with no guess first.
    let socket = FakeScribe(onCommit: [committed("Go on.")])
    let engine = engine(socket)
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 3200))
    try await waitForAudio(socket, pieces: 1)
    await socket.say(
      partial("no"), partial("No, no"), committed("No, no."), committed("No, no."), partial(""), partial("go"),
      partial("go"))
    try await Task.sleep(for: .milliseconds(100))
    try await engine.finish()
    let texts = try await all.value
    XCTAssertEqual(
      texts,
      [
        "no", "No, no", "No, no.", "No, no. No, no.", "No, no. No, no.", "No, no. No, no. go", "No, no. No, no. go",
        "No, no. No, no. Go on.",
      ])
  }

  func testAStopThatCrossesTheServicesOwnSettlingWaitsForItsAnswer() async throws {
    let socket = FakeScribe(onCommit: [committed("A long stretch.")])
    let engine = engine(socket, settle: .seconds(3))
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 35 * 32_000))
    let stopping = Task { try await engine.finish() }
    try await waitForAudio(socket, pieces: 2)
    try await Task.sleep(for: .milliseconds(100))
    await socket.say(committed("The last words."))
    try await stopping.value
    let last = try await all.value.last
    XCTAssertEqual(last, "A long stretch. The last words.")
  }

  func testAStopAfterALongStretchEndsWhenTheServiceSaysNoMore() async throws {
    let socket = FakeScribe(onCommit: [committed("All of it.")])
    let engine = engine(socket)
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 35 * 32_000))
    let began = ContinuousClock.now
    try await engine.finish()
    XCTAssertLessThan(ContinuousClock.now - began, .seconds(2))
    let last = try await all.value.last
    XCTAssertEqual(last, "All of it.")
  }

  func testStopsBeforeDuringAndAfterEitherAutomaticCommit() async throws {
    enum Timing: CaseIterable { case before, during, after }
    for secondCommit in [false, true] {
      for timing in Timing.allCases {
        let automatic = committed("Automatic.")
        let socket = FakeScribe(onCommit: timing == .during ? [automatic] : [])
        let engine = engine(socket, settle: .milliseconds(300))
        let stream = try await engine.start { .accessToken(token) }
        var iterator = stream.makeAsyncIterator()
        var transcript = SpeechTranscript()
        var pieces = 1
        if secondCommit {
          try await engine.appendAudio(Data(count: 44 * 32_000))
          await socket.say(committed("First."))
          let first = try await iterator.next()
          XCTAssertEqual(transcript.update(try XCTUnwrap(first)), "First.")
          pieces += 1
        }
        try await engine.appendAudio(Data(count: (secondCommit ? 29 : 36) * 32_000))
        if timing == .after { await socket.say(automatic) }
        if timing == .after {
          let segment = try await iterator.next()
          _ = transcript.update(try XCTUnwrap(segment))
        }
        let stopping = Task { try await engine.finish() }
        try await waitForAudio(socket, pieces: pieces + 1)
        if timing == .before { await socket.say(automatic) }
        if timing != .after {
          let segment = try await iterator.next()
          _ = transcript.update(try XCTUnwrap(segment))
        }
        await socket.say(partial("Last"))
        let guess = try await iterator.next()
        let prefix = secondCommit ? "First. Automatic." : "Automatic."
        XCTAssertEqual(transcript.update(try XCTUnwrap(guess)), prefix + " Last")
        await socket.say(committed("Last words."))
        let last = try await iterator.next()
        XCTAssertEqual(transcript.update(try XCTUnwrap(last)), prefix + " Last words.")
        try await stopping.value
        let end = try await iterator.next()
        XCTAssertNil(end)
      }
    }
  }

  func testAPartialDuringGraceRequiresAnotherCommit() async throws {
    for answers in [true, false] {
      let socket = FakeScribe(onCommit: [committed("First.")])
      let engine = engine(socket, finishCap: .milliseconds(900), settle: .milliseconds(200))
      let stream = try await engine.start { .accessToken(token) }
      var iterator = stream.makeAsyncIterator()
      try await engine.appendAudio(Data(count: 36 * 32_000))
      let stopping = Task { try await engine.finish() }
      let first = try await iterator.next()
      XCTAssertEqual(first?.text, "First.")
      await socket.say(partial("Last"))
      let guess = try await iterator.next()
      XCTAssertEqual(guess?.text, "Last")
      try await Task.sleep(for: .milliseconds(300))
      let closed = await socket.closed
      XCTAssertFalse(closed)
      if answers {
        await socket.say(committed("Last words."))
        let last = try await iterator.next()
        XCTAssertEqual(last?.text, "Last words.")
        try await stopping.value
      } else {
        do { try await stopping.value; XCTFail("expected timeout") } catch {
          XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
        }
      }
    }
  }

  func testACommitCannotSettleAStalledStopSend() async throws {
    let socket = FakeScribe(onCommit: [committed("Automatic.")], stallCommit: true)
    let engine = engine(socket, finishCap: .milliseconds(300), settle: .milliseconds(50))
    let stream = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 36 * 32_000))
    do { try await engine.finish(); XCTFail("expected timeout") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    var heard: [String] = []
    do {
      for try await segment in stream { heard.append(segment.text) }
      XCTFail("expected timeout")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut) }
    XCTAssertEqual(heard, ["Automatic."])
  }

  func testLastWordsThatNeverSettleEndAtTheCapAndTheGuessWasGiven() async throws {
    let socket = FakeScribe()
    let log = LogBox()
    let engine = engine(socket, finishCap: .milliseconds(200), log: log)
    let stream = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 3200))
    await socket.say(partial("still a guess"))
    try await Task.sleep(for: .milliseconds(100))
    do { try await engine.finish(); XCTFail("expected a timeout") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    var heard: [String] = []
    do { for try await segment in stream { heard.append(segment.text) } } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    XCTAssertEqual(heard, ["still a guess"])
    let closed = await socket.closed
    XCTAssertTrue(closed)
  }

  func testAStopBeforeAnySoundEndsAtOnce() async throws {
    let socket = FakeScribe()
    let engine = engine(socket)
    _ = try await engine.start { .accessToken(token) }
    try await engine.finish()
    let sent = await socket.sent.count
    XCTAssertEqual(sent, 0)
  }

  func testStartWaitsForReadyAndGivesUpAtItsCap() async throws {
    let slow = FakeScribe(ready: false)
    let log = LogBox()
    let waiting = engine(slow, log: log)
    let start = Task { try await waiting.start { .accessToken(token) } }
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertFalse(log.all.contains { $0.0 == "speech.ready" })
    await slow.say(started)
    _ = try await start.value
    XCTAssertTrue(log.all.contains { $0.0 == "speech.ready" })

    let silent = FakeScribe(ready: false, closeDelay: .milliseconds(100))
    let failures = LogBox()
    do {
      _ = try await engine(silent, readyCap: .milliseconds(100), log: failures).start { .accessToken(token) }
      XCTFail("expected a failure")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .connectionLost) }
    let closed = await silent.closed
    XCTAssertTrue(closed)
    XCTAssertEqual(failures.all.last { $0.0 == "speech.error" }?.1["reply"], .mode("never_ready"))
  }

  func testACancelWhileStartingEndsTheStart() async throws {
    let socket = FakeScribe(ready: false)
    let engine = engine(socket)
    let start = Task { try await engine.start { .accessToken(token) } }
    try await Task.sleep(for: .milliseconds(50))
    await engine.cancel()
    do { _ = try await start.value; XCTFail("expected cancellation") } catch {
      XCTAssertTrue(error is CancellationError)
    }
  }

  func testCancellingTheStartTaskWaitsForSocketClosure() async throws {
    let socket = FakeScribe(ready: false, closeDelay: .milliseconds(100))
    let engine = engine(socket)
    let start = Task { try await engine.start { .accessToken(token) } }
    try await Task.sleep(for: .milliseconds(50))
    start.cancel()
    do { _ = try await start.value; XCTFail("expected cancellation") } catch {
      XCTAssertTrue(error is CancellationError)
    }
    let closed = await socket.closed
    XCTAssertTrue(closed)
  }

  func testStartStillEndsWhenTheSocketCloseStalls() async throws {
    let socket = FakeScribe(ready: false, stallClose: true)
    let engine = engine(socket, readyCap: .milliseconds(100))
    let began = ContinuousClock.now
    do { _ = try await engine.start { .accessToken(token) }; XCTFail("expected a failure") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }
    XCTAssertLessThan(ContinuousClock.now - began, .seconds(2))
    await socket.releaseClose()
  }

  func testServiceErrorsKeepTheirKindAndLoseTheirText() async throws {
    let body = "token \(token) private words"
    for (type, before, expected, reply) in [
      ("auth_error", true, SpeechEngineError.credentialRejected, "auth_error"),
      ("auth_error", false, .serviceError, "auth_error"),
      ("quota_exceeded", true, .serviceError, "quota_exceeded"),
      ("commit_throttled", false, .serviceError, "commit_throttled"),
      ("brand_new_private_error", false, .serviceError, "undocumented"),
    ] {
      let log = LogBox()
      let socket = FakeScribe(ready: !before)
      let message = #"{"message_type":"\#(type)","error":"\#(body)"}"#
      if before { await socket.say(message) }
      do {
        let stream = try await engine(socket, log: log).start { .accessToken(token) }
        await socket.say(message)
        for try await _ in stream {}
        XCTFail("expected an error for \(type)")
      } catch {
        XCTAssertEqual(error as? SpeechEngineError, expected, type)
        XCTAssertFalse("\(error) \(error.localizedDescription)".contains("SECRET"))
      }
      let errors = log.all.filter { $0.0 == "speech.error" }
      XCTAssertEqual(errors.map { $0.1["reply"] }, [.mode(reply)], type)
      for word in ["SECRET", "private"] { XCTAssertFalse("\(log.all)".contains(word), word) }
    }
  }

  func testAWarningOrAnUnknownMessageDoesNotEndTheSession() async throws {
    let socket = FakeScribe(onCommit: [committed("Still here.")])
    let log = LogBox()
    let engine = engine(socket, log: log)
    let all = texts(try await engine.start { .accessToken(token) })
    await socket.say(
      #"{"message_type":"warning","warning":"private text"}"#, #"{"message_type":"brand_new_event","text":"x"}"#)
    try await engine.appendAudio(Data(count: 3200))
    try await engine.finish()
    let texts = try await all.value
    XCTAssertEqual(texts, ["Still here."])
    XCTAssertEqual(log.all.first { $0.0 == "speech.retention" }?.1, ["zero": .bool(false)])
    XCTAssertFalse("\(log.all)".contains("private"))
  }

  func testAnUnreadableReplyAndADropEndTheSession() async throws {
    for (say, expected) in [("not json", SpeechEngineError.unreadableReply), (nil, .connectionLost)] as [(String?, _)] {
      let socket = FakeScribe()
      let engine = engine(socket)
      do { try await engine.appendAudio(Data(count: 3200)); XCTFail("expected an error") } catch {
        XCTAssertEqual(error as? SpeechEngineError, .notStarted)
      }
      let stream = try await engine.start { .accessToken(token) }
      if let say { await socket.say(say) } else { await socket.drop(URLError(.networkConnectionLost)) }
      do { for try await _ in stream {}; XCTFail("expected an error") } catch {
        XCTAssertEqual(error as? SpeechEngineError, expected)
      }
      do { try await engine.appendAudio(Data(count: 3200)); XCTFail("expected an error") } catch {
        XCTAssertEqual(error as? SpeechEngineError, expected)
      }
    }
  }

  private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }
}
