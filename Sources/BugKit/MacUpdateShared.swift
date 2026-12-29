//  What the Mac app and the update helper (Tools/mac-update) tell each other. This file is compiled into both, so the
//  names can't drift apart. The app may be sandboxed and the helper is not, so it is a system notification's state and a
//  mark on the bundle, not a file in either one's folder.

#if os(macOS) || targetEnvironment(macCatalyst)
  import Foundation
  import notify

  /// Each running copy holds its own busy signal for the helper.
  final class MacBusyState: @unchecked Sendable {
    private var token: Int32 = 0

    init?(bundleID: String, pid: pid_t = getpid()) {
      let name = "user.uid.\(getuid()).\(bundleID).\(pid).bugkit.busy"
      guard notify_register_check(name, &token) == UInt32(NOTIFY_STATUS_OK) else { return nil }
    }

    var isBusy: Bool {
      get {
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == UInt32(NOTIFY_STATUS_OK) else { return true }
        return state != 0
      }
      set { notify_set_state(token, newValue ? 1 : 0) }
    }

    deinit { notify_cancel(token) }
  }

  /// A hotfix goes out before its test round, and the app says so. The helper marks the bundle's folder; nothing inside
  /// the bundle can change without breaking its signature.
  enum MacUntestedMark {
    private static let name = "com.bugkit.not-fully-tested"

    static func isSet(on app: URL) -> Bool { getxattr(app.path, name, nil, 0, 0, 0) >= 0 }

    @discardableResult
    static func set(_ on: Bool, on app: URL) -> Bool {
      if on { return setxattr(app.path, name, "1", 1, 0, 0) == 0 }
      return removexattr(app.path, name, 0) == 0 || errno == ENOATTR
    }
  }
#endif
