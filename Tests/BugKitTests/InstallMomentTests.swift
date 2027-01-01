// Story 111: the good moment an app names, which the Mac reads before it installs over an app that asks to wait for one.
// Expectations come from the story.

import Foundation
import Testing
@testable import BugKit

private func fresh() -> URL {
  FileManager.default.temporaryDirectory
    .appendingPathComponent("moment-\(UUID().uuidString)/BugKit/install-moment.json")
}

private func read(_ file: URL) throws -> [String: Double] {
  try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Double])
}

private func pacific() throws -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
  return calendar
}

// 6:05 PM on December 31, 2026 in Los Angeles; that day ends there 5 h 55 min later.
private let evening = Date(timeIntervalSince1970: 1_798_769_100)
private let midnight = 1_798_790_400.0

// The names and types scripts/bugkit-device-update.py reads (its test types the same file).
@Test func aGoodMomentLastsUntilTheDaysEndWhereTheDeviceIs() throws {
  let file = fresh()
  try BugKitInstallMoment.save(evening, to: file, calendar: pacific())
  #expect(try read(file) == ["at": 1_798_769_100, "until": midnight])
}

// A watch may hand over yesterday's workout only when the phone app next runs.
@Test func aMomentToldLateCountsForItsOwnDayAndReplacesNoNewerOne() throws {
  let file = fresh()
  let yesterday = evening.addingTimeInterval(-86_400)
  try BugKitInstallMoment.save(yesterday, to: file, calendar: pacific())
  #expect(try read(file)["until"] == midnight - 86_400)
  try BugKitInstallMoment.save(evening, to: file, calendar: pacific())
  try BugKitInstallMoment.save(yesterday, to: file, calendar: pacific())
  #expect(try read(file)["at"] == 1_798_769_100)
}

@Test func endInstallWaitNamesTheMomentAlsoWhenNobodyWaits() throws {
  let store = try #require(UserDefaults(suiteName: "moment-\(UUID().uuidString)"))
  let file = fresh()
  BugKitUpdates.endInstallWait(at: evening, logger: nil, defaults: store, file: file)
  #expect(try read(file)["at"] == 1_798_769_100)
}

// The later choice at 10:00 AM waits for today's workout, which may have ended just before it.
@Test func onlyAMomentOfThatDayEndsTheWait() throws {
  let store = try #require(UserDefaults(suiteName: "moment-\(UUID().uuidString)"))
  let calendar = Calendar.current
  let chosen = try #require(calendar.date(bySettingHour: 10, minute: 0, second: 0, of: Date()))
  let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: chosen))
  let justBefore = try #require(calendar.date(bySettingHour: 9, minute: 50, second: 0, of: chosen))
  store.set(chosen, forKey: BugKitUpdateMonitor.waitKey)
  BugKitUpdates.endInstallWait(at: yesterday, logger: nil, defaults: store, file: nil)
  #expect(store.object(forKey: BugKitUpdateMonitor.waitKey) as? Date == chosen)
  BugKitUpdates.endInstallWait(at: justBefore, logger: nil, defaults: store, file: nil)
  #expect(store.object(forKey: BugKitUpdateMonitor.waitKey) == nil)
}

#if os(iOS) && !targetEnvironment(macCatalyst)
  // The path the Mac asks devicectl for, typed here as in the script's test.
  @Test func theAppsOwnCallWritesWhereTheMacReads() throws {
    let file = URL(fileURLWithPath: NSHomeDirectory())
      .appendingPathComponent("Library/Application Support/BugKit/install-moment.json")
    try? FileManager.default.removeItem(at: file)
    let before = Date().timeIntervalSince1970
    BugKitUpdates.endInstallWait()
    let said = try read(file)
    let at = try #require(said["at"])
    let until = try #require(said["until"])
    #expect(at >= before && at <= Date().timeIntervalSince1970)
    #expect(until > at && until - at <= 25 * 3600)
  }
#endif
