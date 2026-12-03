import Foundation

/// One microphone the system offers.
public struct Microphone: Identifiable, Hashable, Sendable {
  public let id: String
  public let name: String
  /// The system's port type, for example `MicrophoneBuiltIn` or `USBAudio`.
  public let kind: String

  public init(id: String, name: String, kind: String) {
    self.id = id
    self.name = name
    self.kind = kind
  }
}

/// What the picker needs from the system's audio session (`SystemMicrophoneSession` on iOS) or from a test.
@MainActor
public protocol MicrophoneSession: AnyObject {
  /// The microphones on offer, or nil when the session can't say.
  var microphones: [Microphone]? { get }
  /// The microphone the route is using now.
  var currentID: String? { get }
  /// The microphone asked for, or nil when none is.
  var preferredID: String? { get }
  /// Asks for a microphone; nil goes back to the system's choice.
  func prefer(_ id: String?) throws
}

/// Where the pick is kept between launches.
@MainActor
public struct MicrophoneStore {
  public let load: () -> String?
  public let save: (String?) -> Void

  public init(load: @escaping () -> String?, save: @escaping (String?) -> Void) {
    self.load = load
    self.save = save
  }

  public static func defaults(_ defaults: UserDefaults = .standard, key: String = "voicekit_microphone") -> Self {
    MicrophoneStore(load: { defaults.string(forKey: key) }, save: { defaults.set($0, forKey: key) })
  }
}

/// Lists microphones, remembers the one picked and keeps it while recording (stories 054–056).
///
/// It only ever asks the session for an input. The category, mode and activation stay the app's, so a call keeps
/// `.voiceChat` and its echo cancellation. Call `start` once the app's session is configured and active, and
/// `routeChanged` on each route change.
@MainActor
public final class MicrophonePicker {
  public enum Outcome: String, Sendable {
    /// No mic is picked: the system chooses.
    case automatic
    /// The picked mic is the one in use, or was asked for.
    case picked
    /// The saved pick wasn't there, so it was forgotten.
    case forgotten
    /// The picked mic went away while recording: Automatic until it comes back.
    case waiting
    /// The list can't be read or is empty: recording uses the system's mic, and the pick is asked for once it can be.
    case unreadable
    /// The system refused the pick or Automatic, or the tries ran out; recording carries on with whatever it uses.
    case refused
  }

  /// Strict two, reset only by a change in the mics on offer, a new pick or a new recording (Larry, 2026-12-03).
  /// Counts every request, for the pick or for Automatic, even when the route follows it.
  public static let maxAttempts = 2

  /// An unreadable list is read again every `checkInterval`, for about 3 seconds (Larry, 2026-12-03).
  static let checkInterval = Duration.milliseconds(250)
  static let maxChecks = 12

  /// The picked microphone, or nil for Automatic.
  public private(set) var pickedID: String?

  private let session: any MicrophoneSession
  private let store: MicrophoneStore
  private let log: (String, [String: String]) -> Void
  private var recording = false
  private var attempts = 0
  private var gaveUp = false
  private var offered: Set<String> = []
  private let sleep: @MainActor @Sendable (Duration) async throws -> Void
  private var checking: Task<Void, Never>?
  private var checks = 0

  /// `log` gets an event name and fields that never hold a mic's name or identifier. `sleep` is replaced in tests.
  public init(
    session: any MicrophoneSession, store: MicrophoneStore,
    log: @escaping (String, [String: String]) -> Void = { _, _ in },
    sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.session = session
    self.store = store
    self.log = log
    self.sleep = sleep
    pickedID = store.load()
  }

  /// The microphones on offer, for a menu. Empty when the session can't say.
  public var microphones: [Microphone] { session.microphones ?? [] }

  /// Remembers a pick (nil for Automatic) and, while recording, moves to it.
  @discardableResult
  public func pick(_ id: String?) -> Outcome {
    pickedID = id
    store.save(id)
    resetChecks()
    resetTries()
    return recording ? hold("pick") : (id == nil ? .automatic : .picked)
  }

  /// Recording is starting: uses the pick, or forgets it when it's gone.
  @discardableResult
  public func start() -> Outcome {
    recording = true
    resetChecks()
    resetTries()
    offered = Set(microphones.map(\.id))
    if let pickedID, !offered.isEmpty, !offered.contains(pickedID) {
      self.pickedID = nil
      store.save(nil)
      _ = hold("start")
      return report(.forgotten, "start")
    }
    return hold("start")
  }

  /// Recording ended: the route is no longer ours to put back.
  public func stop() {
    recording = false
    resetChecks()
  }

  /// The route or the mics on offer changed. Does nothing unless recording.
  @discardableResult
  public func routeChanged() -> Outcome? {
    guard recording else { return nil }
    return readAgain("route_change")
  }

  private func readAgain(_ why: String) -> Outcome {
    let now = Set(microphones.map(\.id))
    if !now.isEmpty, now != offered {
      if !offered.isEmpty { resetTries() }
      offered = now
    }
    return hold(why)
  }

  private func resetTries() {
    attempts = 0
    gaveUp = false
  }

  private func hold(_ why: String) -> Outcome {
    guard let pickedID else {
      return session.preferredID == nil ? .automatic : ask(nil, .automatic, why)
    }
    let all = microphones
    if !all.isEmpty { resetChecks() }
    // An unreadable or empty list says nothing about the pick.
    if !all.isEmpty, !all.contains(where: { $0.id == pickedID }) {
      return session.preferredID == nil ? report(.waiting, why) : ask(nil, .waiting, why)
    }
    // Asking for the mic already in use moves playback on an iPhone (Voice KB #33).
    if session.currentID == pickedID {
      stopChecking()
      return .picked
    }
    guard !all.isEmpty else {
      startChecking()
      return .unreadable
    }
    return ask(pickedID, .picked, why)
  }

  private func startChecking() {
    guard checking == nil, checks < Self.maxChecks else { return }
    checking = Task { @MainActor [weak self, sleep] in
      while !Task.isCancelled {
        do { try await sleep(Self.checkInterval) } catch { return }
        guard !Task.isCancelled, let self else { return }
        self.check()
      }
    }
  }

  private func check() {
    checks += 1
    guard readAgain("list_check") == .unreadable, checks == Self.maxChecks else { return }
    stopChecking()
    log("microphone_unreadable", ["checks": String(checks)])
  }

  private func stopChecking() {
    checking?.cancel()
    checking = nil
  }

  private func resetChecks() {
    stopChecking()
    checks = 0
  }

  private func ask(_ id: String?, _ outcome: Outcome, _ why: String) -> Outcome {
    guard attempts < Self.maxAttempts else {
      if !gaveUp {
        gaveUp = true
        log("microphone_gave_up", ["kind": kind])
      }
      return .refused
    }
    attempts += 1
    do {
      try session.prefer(id)
    } catch {
      return report(.refused, why)
    }
    return outcome == .automatic ? outcome : report(outcome, why)
  }

  private var kind: String { microphones.first { $0.id == pickedID }?.kind ?? "none" }

  private func report(_ outcome: Outcome, _ why: String) -> Outcome {
    log(
      "microphone",
      [
        "outcome": outcome.rawValue, "why": why, "kind": kind, "offered": String(microphones.count),
        "attempts": String(attempts),
      ])
    return outcome
  }
}

#if os(iOS)
  import AVFoundation

  /// The shared audio session. Reads its inputs and asks for one; it never sets a category or activates anything.
  @MainActor
  public final class SystemMicrophoneSession: MicrophoneSession {
    private var session: AVAudioSession { .sharedInstance() }

    public init() {}

    public var microphones: [Microphone]? {
      session.availableInputs?.map { Microphone(id: $0.uid, name: $0.portName, kind: $0.portType.rawValue) }
    }
    public var currentID: String? { session.currentRoute.inputs.first?.uid }
    public var preferredID: String? { session.preferredInput?.uid }

    public func prefer(_ id: String?) throws {
      guard let id else { return try session.setPreferredInput(nil) }
      guard let port = session.availableInputs?.first(where: { $0.uid == id }) else {
        throw MicrophoneUnavailable()
      }
      try session.setPreferredInput(port)
    }
  }

  /// The microphone asked for isn't on offer.
  public struct MicrophoneUnavailable: Error {}
#endif
