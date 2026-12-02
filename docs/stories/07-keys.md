# Keys

### User Story 053:

**Summary**: One table of keys drives the "?" sheet and the iPad's keyboard commands, so an app lists every key it answers in one place.

**From**: Magic Monitor story 026 (the help card) and 062 (the iPad's bare keys); Audio Debugger story 016 (the key sheet, its iPad keyboard commands and the "Keys at a glance" check). Igor's shared-code list, item S8 (2026-12-02).

**Status**:
- Built: `KeyHelpTable`, `KeyHelpSection`, `KeyHelpEntry`, `KeyHelpCommand`, `KeyHelpSheet` and `KeyHelpCommandMenu` in BugKit. Host: `KeyHelpTests` (the table's rows, commands, markdown, problems; the commands' key equivalents). Typecheck: the iOS UI compiles. Device: still to do, when an app adopts it.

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
  Then the sections fill the columns in their order, the first half in the first column

Scenario: The sheet closes from the keyboard
  Given the sheet is open
  When I press Esc, or "?" again, or tap Done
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
