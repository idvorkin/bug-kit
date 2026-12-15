# Keys

### User Story 053:

- **Summary:** One table of keys drives the "?" sheet and the iPad's keyboard commands, so an app lists every key it answers in one place.
- **From:** Magic Monitor story 026 (the help card) and 062 (the iPad's bare keys); Audio Debugger story 016 (the key sheet, its iPad keyboard commands and the "Keys at a glance" check). Igor's shared-code list, item S8 (2026-12-02).
- **Issues:** bug-7so, bug-dzk, bug-ia4 (the layout test failed once in a full host run, list not as wide as its clip; cause unconfirmed)
- **Status:**
  - Built: `KeyHelpTable`, `KeyHelpSection`, `KeyHelpEntry`, `KeyHelpCommand`, `KeyHelpSheet` and `KeyHelpCommandMenu` in BugKit. Host: `KeyHelpTests` (the table's rows, commands, markdown, problems; the commands' key equivalents). Typecheck: the iOS UI compiles. Device: still to do, when an app adopts it.
  - The sheet's height and last row (fix/keyhelp-sheet-7so): host `KeyHelpSheetLayoutTests`, drawn off screen on the Mac with Audio Debugger's rows. Simulator and app checks: in the PR.
  - The layout test waits for the list to hold still at its end for 0.2 s by state, not a fixed count of waits, and draws again (and says so in the log) when the Mac's scroller style changes mid-drawing (bug-ia4). A hand-posted style change fails 6 of 10 sizes with the old helper and passes with the new one; that a restyle caused the one failure seen is a hypothesis. Full host runs on the Mac under load, and runs with always-shown scrollers from the start, in the PR.

#### Use Case:

As someone using one of Igor's apps with a keyboard, I want "?" to show every key the app answers, grouped the way the app thinks about them, and on the iPad I want holding ⌘ to list the same keys, so I can learn the app without reading its docs, and the list never disagrees with what the keys do.

#### Acceptance Criteria:

```gherkin
Scenario: The sheet lists every key in its sections
  Given an app's key table with sections "Live" and "Replay"
  When I press "?"
  Then a sheet shows the title, then each section's heading and its rows: the key as it reads ("R / T / Y") and what it does
  And keys read in a monospaced face, while a section of gestures or button names reads in the body face

Scenario: A wide window shows the sections side by side
  Given the app asks for two columns
  When the sheet opens
  Then the sections fill the columns in their order, the first columns taking any extra section
  And on an iPhone or iPad too narrow for them, the sections stay in one column

Scenario: A sheet too short for its rows
  Given the sheet's rows are taller than the space it has
  When I scroll to the end
  Then the last row shows whole, and Done stays on screen

Scenario: A sheet with room to spare
  Given the app offers more height than the rows need
  When the sheet opens
  Then the sheet is as tall as its rows and Done

Scenario: Rows use their column's width
  Given a row whose action does not fit beside its key on one line
  Then the action wraps at its column's right edge, not before it

Scenario: The sheet closes from the keyboard
  Given the sheet is open
  When I press Esc or tap Done
  Then the sheet closes

Scenario: The iPad lists the bare keys when ⌘ is held
  Given an iPad with a hardware keyboard
  When I hold ⌘
  Then the app's menu lists each bare key the table names, by its title, with ⇧ where the row says so
  And pressing that key does what the row says, unless a sheet is in front, when it does nothing

Scenario: A key named twice is caught before it ships
  Given a table where two rows claim the same bare key with the same ⇧
  Then the table's problem list names the key, and the app's test fails on it

Scenario: The docs' key table is generated from the same rows
  Given the app keeps a "Keys at a glance" markdown table in its stories
  Then the table's markdown rows match it line for line, so a test can catch the docs drifting from the keys
```

## Adopting it in an app

Write every key the app answers once, as a `KeyHelpTable`, and draw both the "?" sheet and the iPad's
⌘-list from it:

```swift
import BugKit

enum AppKeys {
  static let table = KeyHelpTable([
    KeyHelpSection("Live", [
      KeyHelpEntry("Space", "open replay on the last frame", [KeyHelpCommand("space", "Open Replay")]),
      KeyHelpEntry("H", "smart zoom follows hands", [KeyHelpCommand("h", "Smart Zoom")]),
    ]),
    KeyHelpSection("Touch", monospacedKeys: false, [KeyHelpEntry("pinch", "zoom at the fingers")]),
  ])
}

// The sheet ("?" opens it; Esc or Done closes it):
.sheet(isPresented: $model.showKeys) { KeyHelpSheet(title: "Keys", table: AppKeys.table, columns: 2) { model.showKeys = false } }

// The iPad's keyboard commands (holding ⌘ lists them); `blocked` keeps keys from firing behind a sheet:
.commands { KeyHelpCommandMenu("Replay", table: AppKeys.table, blocked: { model.anySheetOpen }) { model.press($0) } }
```

A row with no commands (a gesture, a ⌘ menu item, digits the screen handles itself) is shown but registers nothing.
In the app's host
tests, assert `AppKeys.table.problems` is empty (two rows claiming one key, a repeated title, an empty row, a key
that is neither one visible character nor a named key), and compare `markdownRows` with the stories' "Keys at a glance" so the
docs cannot drift from the keys.
