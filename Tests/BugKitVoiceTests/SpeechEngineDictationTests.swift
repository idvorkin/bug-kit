// Stories 058 and 059: a VoiceKit engine as BugKit's dictation, with the real NoteDictation, and a real URLSession
// WebSocket to a local server that refuses or drops: the token is in the address, so what URLSession and the server
// say must not reach the log or the copyable state.
#if canImport(Network) && os(macOS)
  import Foundation
  import Network
  import XCTest

  @testable import BugKit
  @testable import BugKitVoice
  @testable import VoiceKit

  private let token = "sutkn_SECRET_token"

  @MainActor
  final class SpeechEngineDictationTests: XCTestCase {
    private let events = LogBox<JSONValue>()
    private let speechLog = LogBox<SpeechLogValue>()

    private func dictation(
      _ engine: any SpeechEngine,
      credential: @escaping @Sendable () async throws -> SpeechCredential = { .accessToken(token) },
      capture: SilentCapture? = nil
    ) -> NoteDictation {
      let events = events
      return NoteDictation(
        logger: { events.append($0, $1) },
        providerFactory: { SpeechEngineDictationProvider(name: "Scribe", engine: engine, credential: credential) },
        capture: capture ?? SilentCapture(), permissions: DictationPermissions(speech: { true }, microphone: { true }),
        defaults: UserDefaults(suiteName: "SpeechEngineDictationTests")!)
    }

    private func wait(_ what: String, until done: () -> Bool) async throws {
      for _ in 0..<500 {
        if done() { return }
        try await Task.sleep(for: .milliseconds(10))
      }
      XCTFail("never: \(what)")
    }

    func testWordsFollowWhatWasTypedAndTheStopWaitsForTheLast() async throws {
      let engine = FakeEngine(lastWords: "Hello there.")
      let dictation = dictation(engine)
      var note = "Typed."
      dictation.toggle(note: note) { note = $0 }
      try await wait("listening") { dictation.listening }
      await engine.say("hello")
      try await wait("a guess") { note == "Typed. hello" }
      let finished = await dictation.finish(why: "tap")
      XCTAssertTrue(finished)
      XCTAssertEqual(note, "Typed. Hello there.")
      XCTAssertNil(dictation.problem)
    }

    func testLastWordsThatNeverComeKeepTheGuessAndSaySoOnce() async throws {
      let engine = FakeEngine(lastWords: nil)
      let dictation = dictation(engine)
      var note = ""
      dictation.toggle(note: note) { note = $0 }
      try await wait("listening") { dictation.listening }
      await engine.say("words so far")
      try await wait("a guess") { note == "words so far" }
      let finished = await dictation.finish(why: "tap")
      XCTAssertFalse(finished)
      XCTAssertEqual(note, "words so far")
      XCTAssertEqual(dictation.problemState["where"], .string("finish"))
      XCTAssertEqual(dictation.problemState["error"], .string(SpeechEngineError.finishTimedOut.localizedDescription))
      XCTAssertEqual(events.all.filter { $0.0 == "dictation_error" }.count, 1)
    }

    func testAFinishFailureCopiesTheErrorKindWithoutTheFailingAddress() async throws {
      let address = URL(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime?token=\(token)")!
      let error = URLError(
        .networkConnectionLost,
        userInfo: [NSURLErrorFailingURLErrorKey: address, NSURLErrorFailingURLStringErrorKey: address.absoluteString])
      let dictation = dictation(FakeEngine(lastWords: nil, finishError: error))
      dictation.toggle(note: "") { _ in }
      try await wait("listening") { dictation.listening }
      let finished = await dictation.finish(why: "tap")
      XCTAssertFalse(finished)
      XCTAssertEqual(dictation.problem, "Speech recognition could not finish. Your note is still here.")
      XCTAssertEqual(dictation.problemState["where"], .string("finish"))
      XCTAssertEqual(dictation.problemState["error"], .string(error.localizedDescription))
      XCTAssertEqual(dictation.problemState["domain"], .string(NSURLErrorDomain))
      XCTAssertEqual(dictation.problemState["code"], .int(URLError.networkConnectionLost.rawValue))
      assertNothingPrivate(dictation)
    }

    func testASlowTokenIsStartingNotListeningAndTheMicrophoneStaysShut() async throws {
      let gate = Gate()
      let capture = SilentCapture()
      let dictation = dictation(
        FakeEngine(lastWords: ""),
        credential: {
          await gate.wait()
          return .accessToken(token)
        }, capture: capture)
      dictation.toggle(note: "") { _ in }
      try await Task.sleep(for: .milliseconds(100))
      XCTAssertTrue(dictation.starting)
      XCTAssertFalse(dictation.listening)
      XCTAssertEqual(capture.starts, 0)
      await gate.open()
      try await wait("listening") { dictation.listening }
      XCTAssertEqual(capture.starts, 1)
      dictation.stop(why: "test")
    }

    func testAStopDuringASlowTokenNeverStartsTheEngine() async throws {
      let gate = Gate()
      let engine = FakeEngine(lastWords: "")
      let provider = SpeechEngineDictationProvider(name: "Scribe", engine: engine) {
        await gate.wait()
        return .accessToken(token)
      }
      let start = Task { try await provider.start() }
      try await Task.sleep(for: .milliseconds(50))
      await provider.cancel()
      await gate.open()
      do { _ = try await start.value; XCTFail("expected cancellation") } catch {
        XCTAssertTrue(error is CancellationError)
      }
      let starts = await engine.starts
      XCTAssertEqual(starts, 0)
    }

    func testTheAppsOwnReasonForNoTokenIsKept() async throws {
      struct NoToken: LocalizedError { var errorDescription: String? { "Pair with the server first." } }
      let dictation = dictation(FakeEngine(lastWords: ""), credential: { throw NoToken() })
      dictation.toggle(note: "") { _ in }
      try await wait("a problem") { dictation.problem != nil }
      XCTAssertEqual(dictation.problemState["error"], .string("Pair with the server first."))
      XCTAssertEqual(dictation.problemState["stage"], .string("provider"))
    }

    // MARK: - the token, over a real URLSession WebSocket

    private func scribe(at server: LocalServer) -> ScribeSpeechEngine {
      let log = speechLog
      return ScribeSpeechEngine(
        log: { log.append($0, $1) },
        socketFactory: { url in
          // The engine's own address, query included, sent to this Mac.
          var local = URLComponents(url: url, resolvingAgainstBaseURL: false)!
          local.scheme = "ws"; local.host = "127.0.0.1"; local.port = Int(server.port)
          return URLSessionSpeechSocket(url: local.url!)
        })
    }

    private func assertNothingPrivate(_ dictation: NoteDictation, file: StaticString = #filePath, line: UInt = #line) {
      let all = "\(events.all) \(dictation.problem ?? "") \(dictation.problemState) \(speechLog.all)"
      for secret in [
        token, "SECRET", "token=", "model_id", "127.0.0.1", "elevenlabs.io", "ws://", "wss:", "server words",
      ] {
        XCTAssertFalse(all.contains(secret), "\(secret) in \(all)", file: file, line: line)
      }
    }

    func testARefusedTokenSaysSoWithItsStatusAndNothingPrivate() async throws {
      let server = try await LocalServer.start(.refuse)
      defer { server.stop() }
      let dictation = dictation(scribe(at: server))
      dictation.toggle(note: "") { _ in }
      try await wait("a problem") { dictation.problem != nil }
      XCTAssertEqual(
        dictation.problemState["error"], .string(SpeechEngineError.credentialRejected.localizedDescription))
      let error = try XCTUnwrap(speechLog.all.last { $0.0 == "speech.error" }?.1)
      XCTAssertEqual(error["kind"], .mode("credentialRejected"))
      XCTAssertEqual(error["http"], .int(401))
      XCTAssertEqual(error["opened"], .bool(false))
      assertNothingPrivate(dictation)
      let asked = server.request
      XCTAssertTrue(asked.contains(token), "the check means nothing unless the token was sent")
    }

    func testADropLogsItsCloseCodeAndNothingPrivate() async throws {
      let server = try await LocalServer.start(.readyThenClose)
      defer { server.stop() }
      let dictation = dictation(scribe(at: server))
      dictation.toggle(note: "") { _ in }
      try await wait("a problem") { dictation.problem != nil }
      let error = try XCTUnwrap(speechLog.all.last { $0.0 == "speech.error" }?.1)
      XCTAssertEqual(error["kind"], .mode("connectionLost"))
      XCTAssertEqual(error["opened"], .bool(true))
      XCTAssertEqual(error["close"], .int(1008))
      XCTAssertTrue(speechLog.all.contains { $0.0 == "speech.ready" })
      assertNothingPrivate(dictation)
    }
  }

  private final class LogBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [(String, [String: Value])] = []
    func append(_ event: String, _ fields: [String: Value]) { lock.withLock { lines.append((event, fields)) } }
    var all: [(String, [String: Value])] { lock.withLock { lines } }
  }

  private actor Gate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async { if !opened { await withCheckedContinuation { waiters.append($0) } } }
    func open() {
      opened = true
      for waiter in waiters { waiter.resume() }
      waiters = []
    }
  }

  /// `lastWords` nil: the stop times out.
  private actor FakeEngine: SpeechEngine {
    nonisolated let name = "fake"
    private let lastWords: String?
    private let finishError: Error
    private var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
    private(set) var starts = 0
    init(lastWords: String?, finishError: Error = SpeechEngineError.finishTimedOut) {
      self.lastWords = lastWords
      self.finishError = finishError
    }
    func start(
      credential: (@Sendable () async throws -> SpeechCredential)?
    ) async throws
      -> AsyncThrowingStream<SpeechSegment, Error>
    {
      starts += 1
      let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream()
      self.continuation = continuation
      return stream
    }
    func say(_ text: String) { continuation?.yield(SpeechSegment(start: 0, text: text, isFinal: false)) }
    func appendAudio(_ pcm16: Data) async throws {}
    func finish() async throws {
      guard let lastWords else {
        continuation?.finish(throwing: finishError)
        throw finishError
      }
      continuation?.yield(SpeechSegment(start: 0, text: lastWords, isFinal: true))
      continuation?.finish()
    }
    func cancel() async { continuation?.finish(throwing: CancellationError()) }
  }

  /// Opens no microphone.
  @MainActor private final class SilentCapture: DictationCapture {
    var onFailure: (@MainActor (String, [String: JSONValue]) -> Void)?
    var onInterruption: (@MainActor (DictationInterruptionEvent) -> Void)?
    var hostMicrophoneBusy: (@MainActor () -> Bool)?
    var currentInputID: String?
    var startFailureState: [String: JSONValue] = [:]
    private(set) var starts = 0
    private var audio: AsyncStream<Data>.Continuation?
    func availableMicrophones() throws -> [BugMicrophone] { [] }
    func start(preferredInputID: String?) throws -> AsyncStream<Data> {
      starts += 1
      let (stream, continuation) = AsyncStream<Data>.makeStream()
      audio = continuation
      return stream
    }
    func stop() { audio?.finish(); audio = nil }
    func restore() {}
  }

  /// Refuses the handshake with 401 and echoes the request, or accepts it, says it is ready and closes with 1008 and a
  /// reason that names the token.
  private final class LocalServer: @unchecked Sendable {
    enum Manner { case refuse, readyThenClose }
    private let listener: NWListener
    private let lock = NSLock()
    private var seen = ""
    var request: String { lock.withLock { seen } }
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    private init(_ listener: NWListener) { self.listener = listener }
    func stop() { listener.cancel() }

    static func start(_ manner: Manner) async throws -> LocalServer {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      if manner == .readyThenClose {
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
      }
      let server = LocalServer(try NWListener(using: parameters))
      let queue = DispatchQueue(label: "local-scribe")
      server.listener.newConnectionHandler = { connection in
        switch manner {
        case .refuse:
          connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
            let asked = String(decoding: data ?? Data(), as: UTF8.self)
            server.lock.withLock { server.seen = asked }
            let body = "server words " + asked
            connection.send(
              content: Data("HTTP/1.1 401 Unauthorized\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8),
              completion: .contentProcessed { _ in connection.cancel() })
          }
        case .readyThenClose:
          connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            let text = NWConnection.ContentContext(
              identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(
              content: Data(#"{"message_type":"session_started"}"#.utf8), contentContext: text, isComplete: true,
              completion: .idempotent)
            queue.asyncAfter(deadline: .now() + 0.3) {
              let close = NWProtocolWebSocket.Metadata(opcode: .close)
              close.closeCode = .protocolCode(.policyViolation)
              connection.send(
                content: Data("server words \(token)".utf8),
                contentContext: NWConnection.ContentContext(identifier: "close", metadata: [close]), isComplete: true,
                completion: .idempotent)
            }
          }
        }
        connection.start(queue: queue)
      }
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        server.listener.stateUpdateHandler = { state in
          switch state {
          case .ready:
            server.listener.stateUpdateHandler = nil
            continuation.resume()
          case .failed(let error):
            server.listener.stateUpdateHandler = nil
            continuation.resume(throwing: error)
          default: break
          }
        }
        server.listener.start(queue: queue)
      }
      return server
    }
  }
#endif
