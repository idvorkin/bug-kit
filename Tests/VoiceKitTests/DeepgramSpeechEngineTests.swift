import Foundation
import XCTest

@testable import VoiceKit

/// Replays Deepgram frames in order and records what the engine sent. The frames follow Deepgram's documented
/// Listen replies (type Results with channel.alternatives[0].transcript/words, is_final; Metadata after
/// CloseStream; Error with err_msg), not anything VoiceKit produces.
actor FakeSpeechSocket: SpeechSocket {
  private var replies: [Result<SpeechSocketMessage, Error>]
  private(set) var sent: [SpeechSocketMessage] = []
  private(set) var closed = false
  private var waiter: CheckedContinuation<Void, Never>?
  /// Hold the last read open (no reply, no error) until close: a service that never answers.
  private let hangAtEnd: Bool
  /// Replies only once this many CloseStream/messages arrive: a reply that follows a send.
  private let afterClose: [SpeechSocketMessage]
  private let failAfterClose: Bool
  private let failSends: Bool
  private let stallSends: Bool
  private var stalled: [CheckedContinuation<Void, Never>] = []

  init(
    replies: [SpeechSocketMessage] = [], afterClose: [SpeechSocketMessage] = [], failAtEnd: Error? = nil,
    hangAtEnd: Bool = true, failAfterClose: Bool = false, failSends: Bool = false, stallSends: Bool = false
  ) {
    self.replies = replies.map { .success($0) } + (failAtEnd.map { [.failure($0)] } ?? [])
    self.afterClose = afterClose
    self.hangAtEnd = hangAtEnd
    self.failAfterClose = failAfterClose
    self.failSends = failSends
    self.stallSends = stallSends
  }

  nonisolated func open() {}

  func send(_ message: SpeechSocketMessage) async throws {
    if failSends { throw URLError(.networkConnectionLost) }
    if stallSends {
      if !closed { await withCheckedContinuation { stalled.append($0) } }
      throw URLError(.cancelled)
    }
    sent.append(message)
    if message == .string(#"{"type":"CloseStream"}"#) {
      replies += afterClose.map { .success($0) }
      if failAfterClose { replies.append(.failure(URLError(.networkConnectionLost))) }
      waiter?.resume(); waiter = nil
    }
  }

  func receive() async throws -> SpeechSocketMessage {
    while replies.isEmpty {
      if closed { throw URLError(.networkConnectionLost) }
      if !hangAtEnd { throw URLError(.networkConnectionLost) }
      await withCheckedContinuation { waiter = $0 }
    }
    return try replies.removeFirst().get()
  }

  func close() async {
    closed = true
    for send in stalled { send.resume() }
    stalled = []
    waiter?.resume(); waiter = nil
  }

  var finalizeCount: Int { sent.filter { $0 == .string(#"{"type":"Finalize"}"#) }.count }
}

/// A Deepgram Results frame. Words are (word, start, end); punctuation as Deepgram's smart_format gives it.
func results(
  _ words: [(String, Double, Double)], final: Bool, transcript: String? = nil, start: Double = 0
)
  -> SpeechSocketMessage
{
  let wordJSON = words.map {
    #"{"word":"\#($0.0.lowercased().trimmingCharacters(in: .punctuationCharacters))","start":\#($0.1),"end":\#($0.2),"confidence":0.99,"punctuated_word":"\#($0.0)"}"#
  }
  let text = transcript ?? words.map(\.0).joined(separator: " ")
  return .string(
    #"{"type":"Results","channel_index":[0,1],"duration":1.0,"start":\#(start),"is_final":\#(final),"speech_final":\#(final),"channel":{"alternatives":[{"transcript":"\#(text)","confidence":0.99,"words":[\#(wordJSON.joined(separator: ","))]}]},"metadata":{"request_id":"r1"}}"#
  )
}

let metadata = SpeechSocketMessage.string(#"{"type":"Metadata","request_id":"r1","duration":2.0,"channels":1}"#)
let secretKey = "dg-test-SECRET-key-123"

final class LogBox: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [(String, [String: SpeechLogValue])] = []
  func append(_ event: String, _ fields: [String: SpeechLogValue]) { lock.withLock { lines.append((event, fields)) } }
  var all: [(String, [String: SpeechLogValue])] { lock.withLock { lines } }
}

final class DeepgramSpeechEngineTests: XCTestCase {
  private func engine(
    _ socket: FakeSpeechSocket, finalization: DeepgramSpeechEngine.Finalization = .service,
    cap: Duration = .seconds(2), log: LogBox? = nil, captured: CapturedHandshake? = nil
  ) -> DeepgramSpeechEngine {
    var options = DeepgramSpeechEngine.Options()
    options.finalization = finalization
    return DeepgramSpeechEngine(
      options: options, finishCap: cap,
      log: log.map { box in { box.append($0, $1) } },
      socketFactory: { url, credential in
        captured?.set(url: url, credential: credential)
        return socket
      })
  }

  func testTheKeyIsNeverInTheURLAndTheQueryAsksForLinear16At16kHz() async throws {
    let captured = CapturedHandshake()
    let socket = FakeSpeechSocket(afterClose: [metadata])
    let engine = engine(socket, captured: captured)
    _ = try await engine.start { .apiKey(secretKey) }
    let url = try XCTUnwrap(captured.url)
    XCTAssertFalse(url.absoluteString.contains(secretKey))
    let items = Dictionary(
      uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map {
        ($0.name, $0.value ?? "")
      })
    XCTAssertEqual(items["encoding"], "linear16")
    XCTAssertEqual(items["sample_rate"], "16000")
    XCTAssertEqual(items["channels"], "1")
    XCTAssertEqual(items["model"], "nova-3")
    XCTAssertEqual(items["interim_results"], "true")
    if case .apiKey(let key) = captured.credential { XCTAssertEqual(key, secretKey) } else { XCTFail("no key") }
    try await engine.finish()
  }

  func testServiceModeReportsInterimThenFinalWithWordTimes() async throws {
    let socket = FakeSpeechSocket(
      replies: [
        results([("hello", 0.1, 0.4)], final: false),
        results([("Hello,", 0.1, 0.4), ("world.", 0.5, 0.9)], final: true),
      ], afterClose: [metadata])
    let engine = engine(socket)
    let stream = try await engine.start { .apiKey(secretKey) }
    try await engine.appendAudio(Data(count: 3200))
    var got: [SpeechSegment] = []
    for try await segment in stream {
      got.append(segment)
      if got.count == 2 { break }
    }
    XCTAssertEqual(got.map(\.isFinal), [false, true])
    XCTAssertEqual(got.last?.text, "Hello, world.")
    XCTAssertEqual(
      got.last?.words,
      [SpeechWord(text: "Hello,", start: 0.1, end: 0.4), SpeechWord(text: "world.", start: 0.5, end: 0.9)])
    try await engine.finish()
    let sent = await socket.sent
    XCTAssertEqual(sent.first, .data(Data(count: 3200)))
    XCTAssertEqual(sent.last, .string(#"{"type":"CloseStream"}"#))
  }

  func testFinishEndsOnMetadataAfterTheLastFinals() async throws {
    let socket = FakeSpeechSocket(afterClose: [results([("Done.", 0.1, 0.3)], final: true), metadata])
    let engine = engine(socket)
    let stream = try await engine.start { .apiKey(secretKey) }
    let collector = Task {
      var all: [SpeechSegment] = []; for try await s in stream { all.append(s) }; return all
    }
    try await engine.finish()
    let all = try await collector.value
    XCTAssertEqual(all.map(\.text), ["Done."])
  }

  func testFinishThatNeverHearsBackTimesOutAndSaysSo() async throws {
    let socket = FakeSpeechSocket(afterClose: [])
    let engine = engine(socket, cap: .milliseconds(150))
    _ = try await engine.start { .apiKey(secretKey) }
    do {
      try await engine.finish()
      XCTFail("expected a timeout")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut) }
    let closed = await socket.closed
    XCTAssertTrue(closed)
  }

  func testAServiceErrorEndsOnceWithNoBodyOrKey() async throws {
    let body = "Bad request: token \(secretKey) transcript was secret words"
    let socket = FakeSpeechSocket(replies: [.string(#"{"type":"Error","err_code":"BAD","err_msg":"\#(body)"}"#)])
    let log = LogBox()
    let engine = engine(socket, log: log)
    let stream = try await engine.start { .apiKey(secretKey) }
    do {
      for try await _ in stream {}
      XCTFail("expected an error")
    } catch {
      XCTAssertEqual(error as? SpeechEngineError, .serviceError)
      let text = "\(error) \(error.localizedDescription)"
      XCTAssertFalse(text.contains(secretKey))
      XCTAssertFalse(text.contains("secret words"))
    }
    assertNothingPrivate(in: log, words: ["secret words"])
  }

  func testAnUnreadableReplyAndADroppedSocketEachEndTheSession() async throws {
    let unreadable = FakeSpeechSocket(replies: [.string("not json")])
    // engine not kept: the stream must still end
    let stream1 = try await engine(unreadable).start { .apiKey(secretKey) }
    do { for try await _ in stream1 {}; XCTFail() } catch {
      XCTAssertEqual(error as? SpeechEngineError, .unreadableReply)
    }
    let dropped = FakeSpeechSocket(replies: [], failAtEnd: URLError(.networkConnectionLost), hangAtEnd: false)
    let stream2 = try await engine(dropped).start { .apiKey(secretKey) }
    do { for try await _ in stream2 {}; XCTFail() } catch {
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }
  }

  func testARefusedKeyAndNoNetworkReachTheStreamAndTheLogByName() async throws {
    for expected in [SpeechEngineError.credentialRejected, .noNetwork] {
      let log = LogBox()
      let socket = FakeSpeechSocket(failAtEnd: expected)
      let stream = try await engine(socket, log: log).start { .apiKey(secretKey) }
      do { for try await _ in stream {}; XCTFail() } catch { XCTAssertEqual(error as? SpeechEngineError, expected) }
      let logged = log.all.filter { $0.0 == "speech.error" }
      XCTAssertEqual(logged.count, 1)
      XCTAssertEqual(logged.first?.1["kind"], .mode("\(expected)"))
      assertNothingPrivate(in: log, words: [])
    }
  }

  func testForcedModeInterleavesFinalizeWithAudioAndStopsAtCloseStream() async throws {
    let finalize = SpeechSocketMessage.string(#"{"type":"Finalize"}"#)
    let socket = FakeSpeechSocket(afterClose: [metadata])
    let engine = engine(socket, finalization: .forced(every: .milliseconds(40)))
    XCTAssertEqual(engine.name, "deepgram-forced")
    _ = try await engine.start { .apiKey(secretKey) }
    for round in 0..<3 {
      try await engine.appendAudio(Data(repeating: UInt8(round), count: 320))
      let before = await socket.finalizeCount
      for _ in 0..<500 {
        if await socket.finalizeCount > before { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      let after = await socket.finalizeCount
      XCTAssertGreaterThan(after, before, "no Finalize after audio chunk \(round)")
    }
    try await engine.finish()
    try await Task.sleep(for: .milliseconds(120))
    let sent = await socket.sent
    let closeIndex = try XCTUnwrap(sent.firstIndex(of: .string(#"{"type":"CloseStream"}"#)))
    for round in 0..<3 {
      let chunk = try XCTUnwrap(sent.firstIndex(of: .data(Data(repeating: UInt8(round), count: 320))))
      let next = sent.firstIndex(of: .data(Data(repeating: UInt8(round + 1), count: 320))) ?? closeIndex
      XCTAssertTrue(sent[chunk..<next].contains(finalize), "no Finalize between chunk \(round) and the next")
    }
    XCTAssertEqual(closeIndex, sent.count - 1)
  }

  func testLiveModeCommitsAllButTheNewestWord() async throws {
    let socket = FakeSpeechSocket(
      replies: [
        results([("I", 0.1, 0.2), ("am", 0.3, 0.5)], final: false),
        results([("I", 0.1, 0.2), ("am", 0.3, 0.5), ("here.", 0.6, 0.9)], final: true),
      ], afterClose: [metadata])
    let engine = engine(socket, finalization: .live)
    let stream = try await engine.start { .apiKey(secretKey) }
    let collector = Task {
      var all: [SpeechSegment] = []; for try await s in stream { all.append(s) }; return all
    }
    try await Task.sleep(for: .milliseconds(100))
    try await engine.finish()
    let finals = try await collector.value.filter(\.isFinal).map(\.text)
    XCTAssertEqual(finals, ["I", "am here."])
  }

  func testLogLinesCarryOnlyCountsDurationsAndModes() async throws {
    let socket = FakeSpeechSocket(
      replies: [results([("Private", 0.1, 0.3), ("sentence.", 0.4, 0.8)], final: true)], afterClose: [metadata])
    let log = LogBox()
    let engine = engine(socket, log: log)
    let stream = try await engine.start { .apiKey(secretKey) }
    for try await segment in stream where segment.isFinal { break }
    try await engine.finish()
    XCTAssertTrue(log.all.contains { $0.0 == "speech.start" })
    XCTAssertTrue(log.all.contains { $0.0 == "speech.finish" })
    assertNothingPrivate(in: log, words: ["Private", "sentence"])
  }

  private func assertFinishAndStreamFail(
    _ socket: FakeSpeechSocket, cap: Duration = .seconds(2), with expected: SpeechEngineError,
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let log = LogBox()
    let engine = engine(socket, cap: cap, log: log)
    let stream = try await engine.start { .apiKey(secretKey) }
    do {
      try await engine.finish()
      XCTFail("finish succeeded", file: file, line: line)
    } catch { XCTAssertEqual(error as? SpeechEngineError, expected, file: file, line: line) }
    do {
      for try await _ in stream {}
      XCTFail("stream ended normally", file: file, line: line)
    } catch { XCTAssertEqual(error as? SpeechEngineError, expected, file: file, line: line) }
    let closed = await socket.closed
    XCTAssertTrue(closed, file: file, line: line)
    XCTAssertEqual(log.all.filter { $0.0 == "speech.error" }.count, 1, file: file, line: line)
  }

  func testAFailureWhileStoppingReachesFinishAndTheStream() async throws {
    try await assertFinishAndStreamFail(FakeSpeechSocket(failAfterClose: true), with: .connectionLost)
    try await assertFinishAndStreamFail(
      FakeSpeechSocket(afterClose: [.string(#"{"type":"Error","err_msg":"x"}"#)]), with: .serviceError)
    try await assertFinishAndStreamFail(FakeSpeechSocket(afterClose: [.string("not json")]), with: .unreadableReply)
    try await assertFinishAndStreamFail(FakeSpeechSocket(failSends: true), with: .connectionLost)
  }

  func testAStalledCloseStreamStillEndsAtTheDeadline() async throws {
    let began = ContinuousClock.now
    try await assertFinishAndStreamFail(
      FakeSpeechSocket(stallSends: true), cap: .milliseconds(150), with: .finishTimedOut)
    XCTAssertLessThan(ContinuousClock.now - began, .seconds(2))
  }

  func testACancelledFinishClosesTheSocket() async throws {
    let socket = FakeSpeechSocket()
    let engine = engine(socket, cap: .seconds(60))
    _ = try await engine.start { .apiKey(secretKey) }
    let finishing = Task { try await engine.finish() }
    try await Task.sleep(for: .milliseconds(50))
    finishing.cancel()
    do { try await finishing.value; XCTFail("expected cancellation") } catch {
      XCTAssertTrue(error is CancellationError)
    }
    let closed = await socket.closed
    XCTAssertTrue(closed)
  }

  func testAFailedAudioSendEndsTheSession() async throws {
    let socket = FakeSpeechSocket(failSends: true)
    let engine = engine(socket)
    let stream = try await engine.start { .apiKey(secretKey) }
    do { try await engine.appendAudio(Data(count: 2)); XCTFail("expected a failure") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }
    do { for try await _ in stream {}; XCTFail("stream ended normally") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }
    do { try await engine.finish(); XCTFail("finish succeeded") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }
  }

  func testOnlyWholeNonEmptyAudioFramesAreSent() async throws {
    let socket = FakeSpeechSocket(afterClose: [metadata])
    let engine = engine(socket)
    _ = try await engine.start { .apiKey(secretKey) }
    try await engine.appendAudio(Data())
    do { try await engine.appendAudio(Data(count: 3)); XCTFail("expected invalid audio") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .invalidAudio)
    }
    try await engine.finish()
    let sent = await socket.sent
    XCTAssertEqual(sent, [.string(#"{"type":"CloseStream"}"#)])
  }

  func testACredentialFailureCarriesNoKey() async throws {
    struct KeyStoreError: LocalizedError { var errorDescription: String? { "bad key \(secretKey)" } }
    let engine = engine(FakeSpeechSocket())
    do {
      _ = try await engine.start { throw KeyStoreError() }
      XCTFail("expected a failure")
    } catch {
      XCTAssertEqual(error as? SpeechEngineError, .missingCredential)
      XCTAssertFalse("\(error) \(error.localizedDescription)".contains(secretKey))
    }
  }

  func testAnUnreadStreamKeepsItsFinalAndReportsOverflow() async throws {
    let interim = results([("later", 2.1, 2.4)], final: false, start: 2)
    let socket = FakeSpeechSocket(
      replies: [results([("Kept.", 0.1, 0.4)], final: true)] + Array(repeating: interim, count: 80))
    let engine = engine(socket)
    let stream = try await engine.start { .apiKey(secretKey) }
    for _ in 0..<200 {
      if await socket.closed { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    var finals: [String] = []
    do {
      for try await segment in stream where segment.isFinal { finals.append(segment.text) }
      XCTFail("expected overflow")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .segmentOverflow) }
    XCTAssertEqual(finals, ["Kept."])
  }

  func testTheTranscriptFollowsServiceResultsAcrossRevisedWordTimes() async throws {
    for mode in [DeepgramSpeechEngine.Finalization.service, .live] {
      let socket = FakeSpeechSocket(afterClose: [
        results([("hello", 0.1, 0.4)], final: false),
        results([("hello", 0.2, 0.4), ("there", 0.5, 0.8)], final: false),
        results([("hello", 0.2, 0.4), ("there", 0.5, 0.8)], final: true),
        results([("next", 2.1, 2.4)], final: false, start: 2),
        results([("next", 2.2, 2.4)], final: true, start: 2),
        results([("next", 2.2, 2.4)], final: true, start: 2),
        metadata,
      ])
      let engine = engine(socket, finalization: mode)
      let stream = try await engine.start { .apiKey(secretKey) }
      try await engine.finish()
      var transcript = SpeechTranscript()
      var text = ""
      for try await segment in stream { text = transcript.update(segment) }
      XCTAssertEqual(text, "hello there next", "\(mode)")
    }
  }

  private func assertNothingPrivate(in log: LogBox, words: [String], file: StaticString = #filePath, line: UInt = #line)
  {
    for (event, fields) in log.all {
      let text = event + fields.map { "\($0.key)=\($0.value)" }.joined()
      XCTAssertFalse(text.contains(secretKey), "key in \(event)", file: file, line: line)
      for word in words { XCTAssertFalse(text.contains(word), "words in \(event)", file: file, line: line) }
    }
  }
}

final class CapturedHandshake: @unchecked Sendable {
  private let lock = NSLock()
  private var _url: URL?
  private var _credential: SpeechCredential?
  func set(url: URL, credential: SpeechCredential) {
    lock.withLock {
      _url = url; _credential = credential
    }
  }
  var url: URL? { lock.withLock { _url } }
  var credential: SpeechCredential? { lock.withLock { _credential } }
}
