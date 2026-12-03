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
