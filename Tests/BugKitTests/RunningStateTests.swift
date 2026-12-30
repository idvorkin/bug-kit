// Story 109: what the Mac reads of a running app before it installs over it. Expectations come from the story.

import Foundation
import Testing
@testable import BugKit

private func fresh() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("running-\(UUID().uuidString)/BugKit/running.json")
}

private func read(_ file: URL) throws -> [String: Any] {
  try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
}

// The names and types scripts/bugkit-device-update.py reads (its test types the same file).
@Test func aFreshLaunchIsOnScreenAndNamesItsProcessAndBuild() throws {
  let file = fresh()
  let state = BugKitRunningState(file: file, pid: 4331, build: "1364", busy: BugKitBusy())
  let now = try read(file)
  #expect(now["pid"] as? Int == 4331)
  #expect(now["build"] as? String == "1364")
  #expect(now["onScreen"] as? Bool == true)
  #expect(now["busy"] as? [String] == [])
  withExtendedLifetime(state) {}
}

// iOS may suspend the app at once, so the file is right as soon as each call returns.
@Test func theFileFollowsTheScreenAndTheMarksAtOnce() throws {
  let file = fresh()
  let busy = BugKitBusy()
  let mark = BugKitBusyMark(in: busy)
  let state = BugKitRunningState(file: file, build: "1364", busy: busy)
  mark.set(.recording)
  #expect(try read(file)["busy"] as? [String] == ["recording"])
  state.setOnScreen(false)
  #expect(try read(file)["onScreen"] as? Bool == false)
  #expect(try read(file)["busy"] as? [String] == ["recording"])
  mark.set(nil)
  #expect(try read(file)["busy"] as? [String] == [])
}

@Test func aStateThatCannotBeWrittenLeavesNoOldOne() throws {
  let file = fresh()
  let busy = BugKitBusy()
  let state = BugKitRunningState(file: file, build: "1364", busy: busy)
  state.setOnScreen(false)
  // A folder in the file's place refuses the write, as a full disk would, and can still be removed.
  try FileManager.default.removeItem(at: file)
  try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
  let mark = BugKitBusyMark(in: busy)
  mark.set(.call)
  #expect(!FileManager.default.fileExists(atPath: file.path))
}
