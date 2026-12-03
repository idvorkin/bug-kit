// Story 053 (S8): one key table for the "?" sheet and the iPad's keyboard commands. The oracle is Audio Debugger's
// shipped `KeyTable` (AudioCore, story 016) and the "Keys at a glance" rows its stories hold: the expectations below
// are copied from that app's docs, not derived from this code.

import Foundation
import Testing
@testable import BugKit

/// A slice of Audio Debugger's table as it ships, in this API.
private let audioDebugger = KeyHelpTable(entries: [
  KeyHelpEntry("1–9", "Switch to that mic; in a capture set, play that row raw"),
  KeyEntryShorthand.space,
  KeyHelpEntry(
    "R / T / Y", "Replay the last 5 / 10 / 20 s",
    [
      KeyHelpCommand("r", "Replay Last 5 s"), KeyHelpCommand("t", "Replay Last 10 s"),
      KeyHelpCommand("y", "Replay Last 20 s"),
    ]),
  KeyHelpEntry(
    "← / → (⇧ for 5 s)", "Jump back / forward 1 s",
    [
      KeyHelpCommand("left", "Back 1 s"), KeyHelpCommand("right", "Forward 1 s"),
      KeyHelpCommand("left", "Back 5 s", shift: true), KeyHelpCommand("right", "Forward 5 s", shift: true),
    ]),
  KeyHelpEntry("?", "Show every key", [KeyHelpCommand("?", "Show Every Key")]),
  KeyHelpEntry("⌘I", "Report a bug"),
])

private enum KeyEntryShorthand {
  static let space = KeyHelpEntry(
    "Space", "Play / pause the replay; with none open, replay the last 20 s", [KeyHelpCommand("space", "Play / Pause")])
}

@Test func audioDebuggersRowsRenderAsItsKeysAtAGlance() {
  // Audio Debugger's docs/stories "Keys at a glance", these rows verbatim.
  #expect(
    audioDebugger.markdownRows == [
      "| 1–9 | Switch to that mic; in a capture set, play that row raw |",
      "| Space | Play / pause the replay; with none open, replay the last 20 s |",
      "| R / T / Y | Replay the last 5 / 10 / 20 s |",
      "| ← / → (⇧ for 5 s) | Jump back / forward 1 s |",
      "| ? | Show every key |",
      "| ⌘I | Report a bug |",
    ])
}

@Test func theCommandsAreTheBareKeysInOrderAndRowsWithoutThemRegisterNothing() {
  #expect(
    audioDebugger.commands.map(\.title) == [
      "Play / Pause", "Replay Last 5 s", "Replay Last 10 s", "Replay Last 20 s", "Back 1 s", "Forward 1 s",
      "Back 5 s", "Forward 5 s", "Show Every Key",
    ])
}

@Test func aSoundTableHasNoProblems() {
  #expect(audioDebugger.problems.isEmpty)
}

@Test func theSameKeyWithTheSameShiftClaimedTwiceIsAProblem() {
  let table = KeyHelpTable(entries: [
    KeyHelpEntry("R", "Replay", [KeyHelpCommand("r", "Replay")]),
    KeyHelpEntry("R", "Reset", [KeyHelpCommand("r", "Reset")]),
  ])
  #expect(table.problems == ["Key r is claimed by both \"Replay\" and \"Reset\""])
}

@Test func aCapitalLetterIsTheSameKeyAsItsLowercase() {
  let table = KeyHelpTable(entries: [
    KeyHelpEntry("R", "Replay", [KeyHelpCommand("r", "Replay")]),
    KeyHelpEntry("R", "Reset", [KeyHelpCommand("R", "Reset")]),
  ])
  #expect(table.problems == ["Key r is claimed by both \"Replay\" and \"Reset\""])
  #expect(table.commands.map(\.key) == ["r", "r"])
}

@Test(arguments: ["", " ", "\t", "\r", "\n", "\u{1B}", "\u{8}", "\u{7F}", "\u{F700}"])
func aKeyThatCannotBeSeenIsNotValid(key: String) {
  let table = KeyHelpTable(entries: [KeyHelpEntry("Key", "Act", [KeyHelpCommand(key, "Act")])])
  #expect(table.problems.count == 1)
}

@Test(arguments: ["?", "[", "/", "+", "`", "1", "é"])
func aVisibleCharacterIsAValidKey(key: String) {
  #expect(KeyHelpCommand(key, "Act").isValidKey)
}

@Test func theSameKeyWithAndWithoutShiftIsFine() {
  // Magic Monitor: N is the next marker and ⇧N the previous.
  let table = KeyHelpTable(entries: [
    KeyHelpEntry(
      "N ⇧N", "next / previous marker",
      [KeyHelpCommand("n", "Next Marker"), KeyHelpCommand("n", "Previous Marker", shift: true)])
  ])
  #expect(table.problems.isEmpty)
}

@Test func aRepeatedTitleAnEmptyRowAndAnUnknownKeyAreProblems() {
  let table = KeyHelpTable(entries: [
    KeyHelpEntry("A", "Start", [KeyHelpCommand("a", "Go")]),
    KeyHelpEntry("B", "Also start", [KeyHelpCommand("b", "Go")]),
    KeyHelpEntry(" ", "Nothing to press"),
    KeyHelpEntry("PgUp", "", [KeyHelpCommand("pageup", "Page Up")]),
  ])
  #expect(
    table.problems == [
      "Two commands are titled \"Go\"",
      "A row with no keys: \"Nothing to press\"",
      "Row \"PgUp\" says nothing about what it does",
      "Row \"PgUp\": \"pageup\" is not one visible character or a named key",
    ])
}

@Test func sectionsSplitIntoColumnsInOrderFirstColumnsTakingTheExtra() {
  let sections = ["Live", "Replay", "Camera head", "Anywhere", "Mouse"].map { KeyHelpSection($0, []) }
  let table = KeyHelpTable(sections)
  #expect(table.columns(2).map { $0.map(\.title) } == [["Live", "Replay", "Camera head"], ["Anywhere", "Mouse"]])
  #expect(table.columns(1).map { $0.map(\.title) } == [["Live", "Replay", "Camera head", "Anywhere", "Mouse"]])
  #expect(table.columns(4).map(\.count) == [2, 1, 1, 1])
  #expect(
    KeyHelpTable(Array(sections.prefix(4))).columns(3).map { $0.map(\.title) } == [
      ["Live", "Replay"], ["Camera head"], ["Anywhere"],
    ])
  // More columns than sections: one section each, no empty columns.
  #expect(KeyHelpTable(Array(sections.prefix(2))).columns(4).count == 2)
}

@Test func aSingleListIsOneUntitledSection() {
  #expect(audioDebugger.sections.count == 1)
  #expect(audioDebugger.sections[0].title.isEmpty)
  #expect(audioDebugger.sections[0].monospacedKeys)
}

#if canImport(SwiftUI) && (os(iOS) || os(macOS))
  import SwiftUI

  @Test func namedKeysMapToSwiftUIsKeyEquivalents() {
    #expect(KeyHelpCommand("space", "Play").equivalent == .space)
    #expect(KeyHelpCommand("escape", "Close").equivalent == .escape)
    #expect(KeyHelpCommand("left", "Back").equivalent == .leftArrow)
    #expect(KeyHelpCommand("down", "Down").equivalent == .downArrow)
    #expect(KeyHelpCommand("r", "Replay").equivalent == KeyEquivalent("r"))
    #expect(KeyHelpCommand("?", "Keys").equivalent == KeyEquivalent("?"))
    #expect(KeyHelpCommand("pageup", "Page Up").equivalent == nil)
    #expect(KeyHelpCommand("", "Nothing").equivalent == nil)
    #expect(KeyHelpCommand("left", "Back 5 s", shift: true).modifiers == .shift)
    #expect(KeyHelpCommand("left", "Back 1 s").modifiers == [])
  }
#endif
