//  The last good moment for an install that the app named (story 111), in one small file of the app's own folder on an
//  iPhone or iPad. scripts/bugkit-device-update.py reads it, also while the app is closed, when the app's Info.plist asks
//  to wait for one. Foundation only, so the host tests cover it.

import Foundation

struct BugKitInstallMoment: Codable, Equatable {
  /// Under the app's home folder. The script has the same path.
  static let path = "Library/Application Support/BugKit/install-moment.json"

  /// Seconds since 1970, as the script reads them.
  var at: Double
  /// The end of that calendar day where the device is, which the Mac can't know.
  var until: Double

  /// Nil where no Mac installs the app this way. A Mac app's home folder can be the person's own, shared by every app.
  static var file: URL? {
    #if os(iOS) && !targetEnvironment(macCatalyst)
      return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path)
    #else
      return nil
    #endif
  }

  private static let lock = NSLock()

  /// Synchronous, because iOS may suspend the app right after the call. A moment told late never replaces a newer one.
  static func save(_ moment: Date, to file: URL, calendar: Calendar = .current) throws {
    try lock.withLock {
      let at = moment.timeIntervalSince1970
      if let data = try? Data(contentsOf: file), let kept = try? JSONDecoder().decode(Self.self, from: data),
        kept.at >= at
      {
        return
      }
      guard let day = calendar.dateInterval(of: .day, for: moment) else { throw CocoaError(.formatting) }
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      var options: Data.WritingOptions = [.atomic]
      #if os(iOS)
        // Written and read while the device is locked, also in an app that protects its files more.
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
      #endif
      try JSONEncoder().encode(Self(at: at, until: day.end.timeIntervalSince1970)).write(to: file, options: options)
    }
  }
}
