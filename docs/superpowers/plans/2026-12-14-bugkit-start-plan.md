# Plan: `BugKit.start` (bug-buu)

Spec: [../specs/2026-12-14-bugkit-start-design.md](../specs/2026-12-14-bugkit-start-design.md).

- `Sources/BugKit/BugKitStart.swift`:
  - `BugKitLaunch` (platform-neutral, host-testable): one root, the store's documents. Opens or takes the
    `SessionLog` (a given log outside the store's `logs` gets an `error` line and one is opened there), installs
    `CrashReports` in the store's `crashes`,
    prunes, makes the delivery through an injectable factory, prepares it, starts it, and restarts it on a
    notification name it is given (UIKit's `willEnterForegroundNotification` on iOS; a test name on the host).
    One per process: a second `launch` returns the first and logs `bugkit_start` with `again: true`.
  - iOS only: `public enum BugKit { static func start(...) -> BugKitSession }`; `BugKitSession` holds `log`,
    `reporter`, `delivery`. The reporter and session use the launch's store and delivery. `BugKitStartableDelivery`
    is internal (CloudKit's delivery conforms).
- `BugReporter.runLaunchHooks`: a once-per-reporter guard; `BugReporting` (the `.bugReporting` modifier) calls it on
  appear.
- Host tests in `Tests/BugKitTests/BugKitStartTests.swift` against `BugKitLaunch` with a fake delivery and a
  temporary storage root; the iOS layer is covered by the iOS typecheck and an adoption snippet in `Tests/Adoption`.
- Docs: README quick start and `docs/integration.md` step 3 lead with `BugKit.start`; the hand-wired recipe is kept,
  marked deprecated for iOS apps.
