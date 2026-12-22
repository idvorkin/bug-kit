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
  private var onCommit: [[String]]
  private let stallCommit: Bool
  private let closeDelay: Duration
  private let stallClose: Bool
  private var commitWaiter: CheckedContinuation<Void, Never>?
  private var closeWaiter: CheckedContinuation<Void, Never>?

  init(
    ready: Bool = true, onCommit: [[String]] = [], stallCommit: Bool = false,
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
      if !onCommit.isEmpty { push(onCommit.removeFirst().map { .success(.string($0)) }) }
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
  var commitOffsets: [Int] {
    var bytes = 0
    var offsets: [Int] = []
    for message in sent {
      bytes += Data(base64Encoded: message["audio_base_64"] as? String ?? "")?.count ?? 0
      if message["commit"] as? Bool == true { offsets.append(bytes) }
    }
    return offsets
  }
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
    log: LogBox? = nil, captured: CapturedHandshake? = nil
  ) -> ScribeSpeechEngine {
    ScribeSpeechEngine(
      readyCap: readyCap, finishCap: finishCap, log: log.map { box in { box.append($0, $1) } },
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

  private func waitForCommits(_ socket: FakeScribe, count: Int) async throws {
    for _ in 0..<500 {
      if await socket.commits.filter({ $0 }).count >= count { return }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("commit not sent")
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
    let socket = FakeScribe(onCommit: [[committed("done")]])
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
    let socket = FakeScribe(onCommit: [[committed("Go on.")]])
    let engine = engine(socket)
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 3200))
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

  func testCommitsEvery25SecondsEvenWhenAudioCrossesTheBoundaryMidWord() async throws {
    let socket = FakeScribe(onCommit: [
      [partial("We meet tom"), committed("We meet")],
      [partial("tomorrow"), committed("tomorrow.")],
      [committed("At noon.")],
    ])
    let log = LogBox()
    let engine = engine(socket, log: log)
    let all = texts(try await engine.start { .accessToken(token) })
    let first = Data(repeating: 17, count: 799_000)
    let rest = Data(repeating: 23, count: 73 * 32_000 - first.count)
    try await engine.appendAudio(first)
    try await engine.appendAudio(rest)
    try await engine.finish()
    let offsets = await socket.commitOffsets
    XCTAssertEqual(offsets, [800_000, 1_600_000, 2_336_000])
    let sentAudio = await socket.audio
    XCTAssertEqual(sentAudio, first + rest)
    let transcript = try await all.value
    XCTAssertEqual(
      transcript,
      [
        "We meet tom", "We meet", "We meet tomorrow", "We meet tomorrow.", "We meet tomorrow. At noon.",
      ])
    let finish = log.all.last { $0.0 == "speech.finish" }?.1
    XCTAssertEqual(finish?["commits_sent"], .int(3))
    XCTAssertEqual(finish?["commit_answers"], .int(3))
  }

  func testStopBeforeDuringAndAfterTheRecordingCommitReply() async throws {
    enum Timing: CaseIterable { case before, during, after }
    for timing in Timing.allCases {
      let first = committed("First.")
      let socket = FakeScribe(onCommit: timing == .during ? [[], [first]] : [])
      let engine = engine(socket)
      let stream = try await engine.start { .accessToken(token) }
      var iterator = stream.makeAsyncIterator()
      var transcript = SpeechTranscript()
      try await engine.appendAudio(Data(count: 25 * 32_000))
      try await engine.appendAudio(Data(count: 3200))
      if timing == .after {
        await socket.say(first)
        let segment = try await iterator.next()
        XCTAssertEqual(transcript.update(try XCTUnwrap(segment)), "First.")
      }
      let stopping = Task { try await engine.finish() }
      try await waitForCommits(socket, count: 2)
      if timing == .before { await socket.say(first) }
      if timing != .after {
        let segment = try await iterator.next()
        XCTAssertEqual(transcript.update(try XCTUnwrap(segment)), "First.")
      }
      try await Task.sleep(for: .milliseconds(1300))
      let closed = await socket.closed
      XCTAssertFalse(closed)
      await socket.say(partial("Last"))
      let guess = try await iterator.next()
      XCTAssertEqual(transcript.update(try XCTUnwrap(guess)), "First. Last")
      await socket.say(committed("Last words."))
      let last = try await iterator.next()
      XCTAssertEqual(transcript.update(try XCTUnwrap(last)), "First. Last words.")
      try await stopping.value
      let end = try await iterator.next()
      XCTAssertNil(end)
    }
  }

  func testStopJustBeforeThe25SecondBoundaryWaitsForItsAnswer() async throws {
    let socket = FakeScribe()
    let engine = engine(socket)
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 800_000 - 2))
    let beforeStop = await socket.commitOffsets
    XCTAssertTrue(beforeStop.isEmpty)
    let stopping = Task { try await engine.finish() }
    try await waitForCommits(socket, count: 1)
    try await Task.sleep(for: .milliseconds(1300))
    let closed = await socket.closed
    XCTAssertFalse(closed)
    await socket.say(committed("All of it."))
    try await stopping.value
    let transcript = try await all.value
    XCTAssertEqual(transcript.last, "All of it.")
    let offsets = await socket.commitOffsets
    XCTAssertEqual(offsets, [799_998])
  }

  func testNoNewSoundAfterARecordingCommitNeverSendsAnother() async throws {
    for answered in [true, false] {
      let socket = FakeScribe()
      let engine = engine(socket)
      let stream = try await engine.start { .accessToken(token) }
      var iterator = stream.makeAsyncIterator()
      try await engine.appendAudio(Data(count: 800_000))
      if answered {
        await socket.say(committed(""))
        let segment = try await iterator.next()
        XCTAssertEqual(segment?.text, "")
      }
      let began = ContinuousClock.now
      let stopping = Task { try await engine.finish() }
      if !answered {
        try await Task.sleep(for: .milliseconds(1300))
        let closed = await socket.closed
        XCTAssertFalse(closed)
        await socket.say(committed(""))
        let segment = try await iterator.next()
        XCTAssertEqual(segment?.text, "")
      }
      try await stopping.value
      if answered { XCTAssertLessThan(ContinuousClock.now - began, .seconds(1)) }
      let offsets = await socket.commitOffsets
      XCTAssertEqual(offsets, [800_000])
    }
  }

  func testUnaskedCommitIsKeptAndDoesNotCountAgainstALaterStop() async throws {
    let socket = FakeScribe()
    let log = LogBox()
    let engine = engine(socket, log: log)
    let stream = try await engine.start { .accessToken(token) }
    var iterator = stream.makeAsyncIterator()
    var transcript = SpeechTranscript()
    try await engine.appendAudio(Data(count: 3200))
    await socket.say(committed("Unasked."))
    let unasked = try await iterator.next()
    XCTAssertEqual(transcript.update(try XCTUnwrap(unasked)), "Unasked.")
    let stopping = Task { try await engine.finish() }
    try await waitForCommits(socket, count: 1)
    try await Task.sleep(for: .milliseconds(1300))
    let closed = await socket.closed
    XCTAssertFalse(closed)
    await socket.say(committed("Last."))
    let last = try await iterator.next()
    XCTAssertEqual(transcript.update(try XCTUnwrap(last)), "Unasked. Last.")
    try await stopping.value
    XCTAssertEqual(log.all.filter { $0.0 == "speech.commit_unasked" }.count, 1)
    let finish = log.all.last { $0.0 == "speech.finish" }?.1
    XCTAssertEqual(finish?["commits_sent"], .int(1))
    XCTAssertEqual(finish?["commit_answers"], .int(2))
    XCTAssertFalse("\(log.all)".contains("Unasked."))
  }

  func testStopCommitThrottledOnceRetriesWithoutRepeatingAudio() async throws {
    let throttled = #"{"message_type":"commit_throttled","error":"private words"}"#
    for answers in [true, false] {
      let socket = FakeScribe(onCommit: [[throttled], [answers ? committed("Done.") : throttled]])
      let log = LogBox()
      let engine = engine(socket, log: log)
      let stream = try await engine.start { .accessToken(token) }
      let sound = Data(repeating: 42, count: 682)
      try await engine.appendAudio(sound)
      if answers {
        try await engine.finish()
        var heard: [String] = []
        for try await segment in stream { heard.append(segment.text) }
        XCTAssertEqual(heard, ["Done."])
      } else {
        do { try await engine.finish(); XCTFail("second refusal must fail") } catch {
          XCTAssertEqual(error as? SpeechEngineError, .serviceError)
        }
        let failure = log.all.last { $0.0 == "speech.error" }?.1
        XCTAssertEqual(failure?["reply"], .mode("commit_throttled"))
      }
      let offsets = await socket.commitOffsets
      XCTAssertEqual(offsets, [682, 682])
      let audio = await socket.audio
      XCTAssertEqual(audio, sound)
      let finish = log.all.last { $0.0 == "speech.finish" }?.1
      XCTAssertEqual(finish?["commits_sent"], .int(2))
      XCTAssertEqual(finish?["commit_answers"], .int(answers ? 1 : 0))
      XCTAssertFalse("\(log.all)".contains("private words"))
    }
  }

  func testStopRetryCannotOutliveTheFinishCap() async throws {
    let throttled = #"{"message_type":"commit_throttled","error":"private words"}"#
    let socket = FakeScribe(onCommit: [[throttled], [committed("Done.")]])
    let engine = engine(socket, finishCap: .milliseconds(300))
    _ = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 3200))
    do { try await engine.finish(); XCTFail("expected timeout") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    let offsets = await socket.commitOffsets
    XCTAssertEqual(offsets, [3200])
  }

  func testEarlierAnswerDuringStopRetryDelayDoesNotEndTheSession() async throws {
    let throttled = #"{"message_type":"commit_throttled","error":"private words"}"#
    let socket = FakeScribe(onCommit: [[], [throttled, committed("First.")], [committed("Last.")]])
    let engine = engine(socket)
    let all = texts(try await engine.start { .accessToken(token) })
    try await engine.appendAudio(Data(count: 803_200))
    try await engine.finish()
    let offsets = await socket.commitOffsets
    XCTAssertEqual(offsets, [800_000, 803_200, 803_200])
    let transcript = try await all.value
    XCTAssertEqual(transcript.last, "First. Last.")
  }

  func testThrottledRecordingCommitRemainsAnErrorWhenStopHasNoNewAudio() async throws {
    let socket = FakeScribe()
    let engine = engine(socket)
    _ = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 800_000))
    let stopping = Task { try await engine.finish() }
    await socket.say(#"{"message_type":"commit_throttled","error":"private words"}"#)
    do { try await stopping.value; XCTFail("expected failure") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .serviceError)
    }
    let offsets = await socket.commitOffsets
    XCTAssertEqual(offsets, [800_000])
  }

  func testACommitCannotSettleAStalledStopSend() async throws {
    let socket = FakeScribe(onCommit: [[committed("Done.")]], stallCommit: true)
    let engine = engine(socket, finishCap: .milliseconds(300))
    let stream = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 3200))
    do { try await engine.finish(); XCTFail("expected timeout") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    var heard: [String] = []
    do {
      for try await segment in stream { heard.append(segment.text) }
      XCTFail("expected timeout")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut) }
    XCTAssertEqual(heard, ["Done."])
  }

  func testARecordingCommitAnswerAloneCannotFinishWhenTheLastAnswerNeverComes() async throws {
    let socket = FakeScribe(onCommit: [[committed("First.")], [partial("Last")]])
    let log = LogBox()
    let engine = engine(socket, finishCap: .milliseconds(300), log: log)
    let stream = try await engine.start { .accessToken(token) }
    try await engine.appendAudio(Data(count: 801_000))
    do { try await engine.finish(); XCTFail("expected timeout") } catch {
      XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut)
    }
    var transcript = SpeechTranscript()
    var text = ""
    do {
      for try await segment in stream { text = transcript.update(segment) }
      XCTFail("expected timeout")
    } catch { XCTAssertEqual(error as? SpeechEngineError, .finishTimedOut) }
    XCTAssertEqual(text, "First. Last")
    let finish = log.all.last { $0.0 == "speech.finish" }?.1
    XCTAssertEqual(finish?["commits_sent"], .int(2))
    XCTAssertEqual(finish?["commit_answers"], .int(1))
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
    let socket = FakeScribe(onCommit: [[committed("Still here.")]])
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
