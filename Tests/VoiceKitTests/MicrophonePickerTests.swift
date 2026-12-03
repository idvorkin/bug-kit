import Foundation
import Testing

@testable import VoiceKit

@MainActor
private final class FakeSession: MicrophoneSession {
  var microphones: [Microphone]?
  var currentID: String?
  var preferredID: String?
  var asked: [String?] = []
  var refuses = false
  /// The route follows what's asked for, as iOS usually does.
  var follows = true

  init(_ ids: [String]) {
    microphones = ids.map { Microphone(id: $0, name: "Secret \($0)", kind: "Kind-\($0)") }
    currentID = ids.first
  }
  func offer(_ ids: [String]) {
    microphones = ids.map { Microphone(id: $0, name: "Secret \($0)", kind: "Kind-\($0)") }
    if let currentID, !ids.contains(currentID) { self.currentID = ids.first }
  }
  func prefer(_ id: String?) throws {
    asked.append(id)
    if refuses { throw CocoaError(.featureUnsupported) }
    preferredID = id
    if follows { currentID = id ?? microphones?.first?.id }
  }
}

@MainActor
private final class Saved {
  var id: String?
  init(_ id: String? = nil) { self.id = id }
  var store: MicrophoneStore { MicrophoneStore(load: { self.id }, save: { self.id = $0 }) }
}

@Suite("Microphone picker") @MainActor
struct MicrophonePickerTests {
  @Test("a pick is remembered, and Automatic forgets it")
  func remembers() {
    let saved = Saved()
    let session = FakeSession(["phone", "usb"])
    MicrophonePicker(session: session, store: saved.store).pick("usb")
    #expect(MicrophonePicker(session: session, store: saved.store).pickedID == "usb")
    MicrophonePicker(session: session, store: saved.store).pick(nil)
    #expect(saved.id == nil)
    #expect(session.asked.isEmpty)  // nothing is asked of the session until recording
  }

  @Test("start asks for the pick, once")
  func startUsesPick() {
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store)
    #expect(picker.start() == .picked)
    #expect(picker.routeChanged() == .picked)
    #expect(session.asked == ["usb"])
  }

  @Test("a mic already in use is not asked for")
  func alreadyThere() {
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("phone").store)
    #expect(picker.start() == .picked)
    #expect(session.asked.isEmpty)
  }

  @Test("a saved pick that's gone at start is forgotten, and Automatic is used")
  func missingAtStart() {
    let saved = Saved("usb")
    let session = FakeSession(["phone"])
    session.preferredID = "usb"
    let picker = MicrophonePicker(session: session, store: saved.store)
    #expect(picker.start() == .forgotten)
    #expect(saved.id == nil)
    #expect(picker.pickedID == nil)
    #expect(session.asked == [nil])
  }

  @Test("a list that can't be read, or is empty, forgets nothing", arguments: [nil, []] as [[Microphone]?])
  func unreadableList(list: [Microphone]?) {
    let saved = Saved("usb")
    let session = FakeSession(["phone"])
    session.microphones = list
    #expect(MicrophonePicker(session: session, store: saved.store).start() != .forgotten)
    #expect(saved.id == "usb")
  }

  @Test("unplugging moves to Automatic and keeps the pick; plugging back in returns to it")
  func unplugAndReplug() {
    let saved = Saved("usb")
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: saved.store)
    picker.start()
    session.offer(["phone"])
    #expect(picker.routeChanged() == .waiting)
    #expect(session.preferredID == nil)
    #expect(saved.id == "usb")
    session.offer(["phone", "usb"])
    #expect(picker.routeChanged() == .picked)
    #expect(session.currentID == "usb")
  }

  @Test("a route another app moved is put back")
  func putBack() {
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store)
    picker.start()
    session.currentID = "phone"
    #expect(picker.routeChanged() == .picked)
    #expect(session.currentID == "usb")
  }

  @Test("a route that won't follow is left alone after two tries, until the mics change", arguments: [true, false])
  func givesUp(refuses: Bool) {
    let session = FakeSession(["phone", "usb"])
    session.follows = false
    session.refuses = refuses
    let picker = MicrophonePicker(session: session, store: Saved("usb").store)
    picker.start()
    for _ in 0..<10 { picker.routeChanged() }
    #expect(session.asked == ["usb", "usb"])
    #expect(picker.routeChanged() == .refused)
    session.offer(["phone", "usb", "airpods"])
    picker.routeChanged()
    #expect(session.asked.count == 3)
  }

  /// Something else moves the route away, and the picker hears about the move and about its own request.
  private func fight(_ session: FakeSession, _ picker: MicrophonePicker, preferring id: String? = nil) {
    for _ in 0..<10 {
      session.currentID = "phone"
      if let id { session.preferredID = id }
      picker.routeChanged()
      picker.routeChanged()
    }
  }

  @Test("a route that follows briefly is asked for twice, until the mics change, a new pick or a new recording")
  func briefFollow() {
    var gaveUp: [[String: String]] = []
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store) {
      if $0 == "microphone_gave_up" { gaveUp.append($1) }
    }
    picker.start()
    let line = ["kind": "Kind-usb"]
    fight(session, picker)
    #expect(session.asked == ["usb", "usb"])
    #expect(gaveUp == [line])
    session.offer(["phone", "usb", "airpods"])
    fight(session, picker)
    #expect(session.asked.count == 4)
    #expect(gaveUp == [line, line])
    picker.pick("usb")
    fight(session, picker)
    #expect(session.asked.count == 6)
    #expect(gaveUp == [line, line, line])
    picker.stop()
    picker.start()
    fight(session, picker)
    #expect(session.asked.count == 8)
    #expect(gaveUp == [line, line, line, line])
  }

  @Test("Automatic is asked for twice, whether nothing is picked or the pick is unplugged", arguments: [nil, "usb"])
  func automaticLoop(pick: String?) {
    var gaveUp: [[String: String]] = []
    let session = FakeSession(["phone", "usb", "airpods"])
    let picker = MicrophonePicker(session: session, store: Saved(pick).store) {
      if $0 == "microphone_gave_up" { gaveUp.append($1) }
    }
    picker.start()
    session.asked = []
    session.offer(["phone", "airpods"])
    fight(session, picker, preferring: "airpods")
    #expect(session.asked == [nil, nil])
    #expect(gaveUp == [["kind": "none"]])
    session.offer(["phone"])
    fight(session, picker, preferring: "airpods")
    #expect(session.asked == [nil, nil, nil, nil])
    #expect(gaveUp == [["kind": "none"], ["kind": "none"]])
  }

  @Test("a list that can't be read for a moment does not reset the tries", arguments: [nil, []] as [[Microphone]?])
  func unreadableListKeepsTries(list: [Microphone]?) {
    let session = FakeSession(["phone", "usb"])
    session.follows = false
    let picker = MicrophonePicker(session: session, store: Saved("usb").store)
    picker.start()
    for _ in 0..<5 {
      session.microphones = list
      picker.routeChanged()
      session.offer(["phone", "usb"])
      picker.routeChanged()
    }
    #expect(session.asked == ["usb", "usb"])
  }

  @Test("a refused return to Automatic is reported and logged, from a pick, an unplugging and a start")
  func refusedAutomatic() {
    var outcomes: [String?] = []
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store) { outcomes.append($1["outcome"]) }
    picker.start()
    session.refuses = true
    #expect(picker.pick(nil) == .refused)
    #expect(outcomes == ["picked", "refused"])

    session.refuses = false
    picker.pick("usb")
    session.refuses = true
    session.offer(["phone"])
    outcomes = []
    #expect(picker.routeChanged() == .refused)
    #expect(outcomes == ["refused"])

    picker.stop()
    outcomes = []
    #expect(picker.start() == .forgotten)
    #expect(outcomes == ["refused", "forgotten"])
  }

  @Test("nothing is touched when not recording")
  func notRecording() {
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store)
    #expect(picker.routeChanged() == nil)
    picker.start()
    picker.stop()
    session.currentID = "phone"
    #expect(picker.routeChanged() == nil)
    #expect(session.asked == ["usb"])
  }

  @Test("picking while recording moves at once, and Automatic lets go")
  func pickWhileRecording() {
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved().store)
    #expect(picker.start() == .automatic)
    #expect(picker.pick("usb") == .picked)
    #expect(picker.pick(nil) == .automatic)
    #expect(session.asked == ["usb", nil])
  }

  @Test("logs never hold a mic's name or identifier")
  func logsArePrivate() {
    var lines: [String] = []
    let session = FakeSession(["phone", "usb"])
    let picker = MicrophonePicker(session: session, store: Saved("usb").store) { lines.append("\($0) \($1)") }
    picker.start()
    session.offer(["phone"])
    picker.routeChanged()
    picker.stop()
    #expect(lines.count == 2)
    #expect(!lines.joined().contains("Secret"))
    for line in lines { #expect(!line.replacingOccurrences(of: "Kind-usb", with: "").contains("usb")) }
  }
}
