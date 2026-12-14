import BugKit
import BugKitCamera
import Foundation

// Link a real unbundled consumer of the Foundation API without requiring a SwiftUI macro plugin.
let store = BugStore()
precondition(store.documents == BugStorage.defaultDirectory)
let seen = WhatsNewSeen(defaults: UserDefaults(suiteName: "bugkit-clt-fixture")!)
precondition(!seen.showsRow(nil))
precondition(CaptureQuality.standard.next == .hd720p60)
let clip = VideoFileSource(url: URL(fileURLWithPath: "/dev/null"), queue: .main) { _, _, _ in }
_ = clip
print("BugKit CLT consumer linked")
