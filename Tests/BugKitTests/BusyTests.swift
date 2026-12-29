// Story 103: the shared busy signal. Expectations come from the story's scenarios.

import Foundation
import Testing
@testable import BugKit

@Test func theAppIsBusyUntilTheLastMarkIsCleared() {
  let signal = BugKitBusy()
  #expect(!signal.isBusy)
  let one = BugKitBusyMark(in: signal), two = BugKitBusyMark(in: signal), call = BugKitBusyMark(in: signal)
  one.set(.unsent)
  two.set(.unsent)
  call.set(.call)
  #expect(signal.reasons == [.call, .unsent])
  one.set(nil)
  call.set(nil)
  #expect(signal.reasons == [.unsent])
  two.set(nil)
  #expect(!signal.isBusy)
}

@Test func aMarkGoesWithItsOwner() {
  let signal = BugKitBusy()
  var mark: BugKitBusyMark? = BugKitBusyMark(in: signal)
  mark?.set(.timer)
  #expect(signal.isBusy)
  mark = nil
  #expect(!signal.isBusy)
}

@Test func updatesSaysWhatAnInstallWaitsFor() {
  let signal = BugKitBusy()
  #expect(signal.waitLine == nil)
  let mark = BugKitBusyMark(in: signal)
  mark.set(.recording)
  #expect(signal.waitLine == "Installing waits until the recording ends.")
}

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import UIKit

  @MainActor private final class Draft: ObservableObject {
    @Published var text = ""
    @Published var open = true
  }

  private struct Writer: View {
    @ObservedObject var draft: Draft
    let signal: BugKitBusy
    var body: some View {
      if draft.open {
        Text(draft.text)
          .modifier(BugKitBusyModifier(reason: draft.text.isEmpty ? nil : .unsent, signal: signal))
      }
    }
  }

  @MainActor private func settles(_ busy: Bool, _ signal: BugKitBusy) async throws -> Bool {
    for _ in 0..<200 where signal.isBusy != busy { try await Task.sleep(for: .milliseconds(10)) }
    return signal.isBusy == busy
  }

  // The modifier in a real view tree: the draft counts while it is written, and stops counting when its view goes.
  @MainActor @Test func aViewMarksItsDraftAndStopsWhenItGoes() async throws {
    let signal = BugKitBusy()
    let draft = Draft()
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(rootView: Writer(draft: draft, signal: signal))
    window.isHidden = false
    defer { window.isHidden = true }
    draft.text = "half a message"
    #expect(try await settles(true, signal))
    draft.text = ""
    #expect(try await settles(false, signal))
    draft.text = "another"
    #expect(try await settles(true, signal))
    draft.open = false
    #expect(try await settles(false, signal))
  }
#endif
