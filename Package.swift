// swift-tools-version:5.10
// BugKit: one bug-report library for every iOS app. The model, the store and the dialog's flow build on macOS too,
// so `swift test` runs on the host in about a second; the UI (shake, sheet, presenter) is iOS only.

import PackageDescription

let package = Package(
  name: "BugKit",
  platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10)],
  products: [
    .library(name: "BugKit", targets: ["BugKit"]),
    // Foundation and Security only, so an app extension that must not link BugKit (a keyboard) can use it.
    .library(name: "BugKitKeychain", targets: ["BugKitKeychain"]),
    // Speech to words for apps and app extensions: no UI, nothing from BugKit, extension-safe (bug-kit#26).
    .library(name: "VoiceKit", targets: ["VoiceKit"]),
  ],
  targets: [
    .target(name: "BugKitKeychain"),
    .target(name: "BugKit", dependencies: ["BugKitKeychain"]),
    .target(name: "VoiceKit"),
    .testTarget(name: "BugKitTests", dependencies: ["BugKit", "BugKitKeychain"]),
    .testTarget(name: "VoiceKitTests", dependencies: ["VoiceKit"]),
  ]
)
