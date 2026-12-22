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
    // Any VoiceKit engine as BugKit's dictation provider (story 059); only apps that import it link both.
    .library(name: "BugKitVoice", targets: ["BugKitVoice"]),
    // Traces to an OTLP collector, off until given one; links nothing else, so only apps that import it pay.
    .library(name: "BugKitTracing", targets: ["BugKitTracing"]),
    // The camera feed the Mac apps share (story 080): capture, a clip in its place, the quality setting, the meters.
    // Links nothing else of BugKit; the capture half is macOS and iOS, the quality and meters build anywhere.
    .library(name: "BugKitCamera", targets: ["BugKitCamera"]),
    // Whether a browser window is private (story 090). Foundation only, links nothing else.
    .library(name: "BugKitPrivateBrowsing", targets: ["BugKitPrivateBrowsing"]),
  ],
  targets: [
    .target(name: "BugKitKeychain"),
    .target(name: "BugKit", dependencies: ["BugKitKeychain"]),
    .target(name: "VoiceKit"),
    .target(name: "BugKitVoice", dependencies: ["BugKit", "VoiceKit"]),
    // Header only: atomics for the frame path (Swift's own need iOS 18).
    .target(name: "CBugKitTracing"),
    .target(name: "BugKitTracing", dependencies: ["CBugKitTracing"]),
    .target(name: "BugKitCameraCore"),
    .target(name: "BugKitCamera", dependencies: ["BugKitCameraCore"]),
    .target(name: "BugKitPrivateBrowsing"),
    .testTarget(name: "BugKitTests", dependencies: ["BugKit", "BugKitKeychain"]),
    .testTarget(name: "VoiceKitTests", dependencies: ["VoiceKit"]),
    .testTarget(name: "BugKitVoiceTests", dependencies: ["BugKitVoice", "BugKit", "VoiceKit"]),
    .testTarget(name: "BugKitTracingTests", dependencies: ["BugKitTracing"]),
    .testTarget(name: "BugKitCameraTests", dependencies: ["BugKitCamera", "BugKitCameraCore"]),
    .testTarget(name: "BugKitPrivateBrowsingTests", dependencies: ["BugKitPrivateBrowsing"]),
  ]
)
