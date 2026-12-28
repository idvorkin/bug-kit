import Testing

@testable import BugKit

/// Story 002, "Several windows". The windows come from a set, so each choice is checked in both orders.
struct ReportWindowTests {
  private typealias Window = ReportWindowRule.Candidate
  private let background = Window(isKey: true)
  private let inactive = Window(isKey: true, isOnScreen: true)
  private let active = Window(isKey: true, isActive: true, isOnScreen: true)

  private func expect(_ wanted: Window, over other: Window, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(ReportWindowRule.pick([wanted, other]) == 0, sourceLocation: sourceLocation)
    #expect(ReportWindowRule.pick([other, wanted]) == 1, sourceLocation: sourceLocation)
  }

  @Test func theReportOpensInTheActiveWindowNotOneInTheBackground() {
    expect(active, over: background)
    expect(active, over: inactive)
    expect(inactive, over: background)
  }

  @Test func aButtonOrKeyOpensTheReportInItsOwnWindowOfTwoSideBySide() {
    var asking = active
    asking.isAsking = true
    expect(asking, over: active)
    asking.isActive = false  // the other took the focus as the button was tapped
    expect(asking, over: active)
  }

  @Test func aWindowOnScreenWithoutTheKeyBeatsAKeyWindowInTheBackground() {
    expect(Window(isActive: true, isOnScreen: true), over: background)
  }

  @Test func theActiveWindowWithoutTheKeyBeatsAKeyWindowThatIsNotActive() {
    let activeWithoutKey = Window(isActive: true, isOnScreen: true)
    expect(activeWithoutKey, over: inactive)
    var asking = inactive
    asking.isAsking = true
    expect(asking, over: activeWithoutKey)
  }

  @Test func withOneSceneItIsTheKeyWindowWhateverTheSceneIsDoing() {
    for (isActive, isOnScreen) in [(true, true), (false, true), (false, false)] {
      for isAsking in [true, false] {
        let key = Window(isKey: true, isActive: isActive, isOnScreen: isOnScreen, isAsking: isAsking)
        var other = key
        other.isKey = false
        expect(key, over: other)
      }
    }
  }

  @Test func withNoKeyWindowItIsTheFirstAndWithNoWindowNone() {
    #expect(ReportWindowRule.pick([Window(), Window()]) == 0)
    #expect(ReportWindowRule.pick([]) == nil)
  }
}
