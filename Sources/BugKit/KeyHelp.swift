//  Keys (story 053): one table of every key an app answers. The "?" sheet shows it (`KeyHelpSheet`), the iPad
//  registers its bare keys as keyboard commands from it (`KeyHelpCommandMenu`, so holding ⌘ lists them), and a host
//  test can check it against the app's "Keys at a glance" markdown, so the three never drift. Merged from Magic
//  Monitor's help card (story 026) and Audio Debugger's `KeyTable` (story 016).

import Foundation

/// One bare key a row stands for, as an iPad keyboard command: the key, the title the ⌘ list shows, and whether it
/// is pressed with ⇧.
public struct KeyHelpCommand: Sendable, Equatable, Hashable {
  /// A single visible character ("r", "?", "["), or a named key: "space", "escape", "return", "tab", "delete",
  /// "left", "right", "up", "down". Always lowercase: "R" is the same key as "r".
  public let key: String
  public let title: String
  public let shift: Bool

  public init(_ key: String, _ title: String, shift: Bool = false) {
    self.key = key.lowercased()
    self.title = title
    self.shift = shift
  }

  /// The named keys `key` may be; anything else must be one visible character.
  public static let namedKeys: Set<String> = [
    "space", "escape", "return", "tab", "delete", "left", "right", "up", "down",
  ]

  /// True when `key` is a named key or a single visible character.
  public var isValidKey: Bool {
    if Self.namedKeys.contains(key) { return true }
    guard key.count == 1, let character = key.first else { return false }
    return character.isLetter || character.isNumber || character.isPunctuation || character.isSymbol
  }
}

/// One row of the sheet: the keys as they read ("R / T / Y", "Esc or ⌘.", "pinch"), what they do, and the bare
/// keys they stand for. A row with no commands (a gesture, a ⌘ menu item, digits the screen handles itself) is
/// shown but registers nothing.
public struct KeyHelpEntry: Sendable, Equatable {
  public let keys: String
  public let action: String
  public let commands: [KeyHelpCommand]

  public init(_ keys: String, _ action: String, _ commands: [KeyHelpCommand] = []) {
    self.keys = keys
    self.action = action
    self.commands = commands
  }

  /// The row as a markdown table row: "| R / T / Y | Replay the last 5 / 10 / 20 s |".
  public var markdownRow: String { "| \(keys) | \(action) |" }
}

/// A titled group of rows ("Live", "Replay", "Touch"). `monospacedKeys` is false for gestures and button names,
/// which read better in the body face.
public struct KeyHelpSection: Sendable, Equatable {
  public let title: String
  public let entries: [KeyHelpEntry]
  public let monospacedKeys: Bool

  public init(_ title: String, monospacedKeys: Bool = true, _ entries: [KeyHelpEntry]) {
    self.title = title
    self.entries = entries
    self.monospacedKeys = monospacedKeys
  }
}

/// Every key an app answers, in sections. One section with an empty title reads as a plain list.
public struct KeyHelpTable: Sendable, Equatable {
  public let sections: [KeyHelpSection]

  public init(_ sections: [KeyHelpSection]) { self.sections = sections }

  /// A table of one untitled section, for an app with a single list of keys.
  public init(entries: [KeyHelpEntry]) { self.sections = [KeyHelpSection("", entries)] }

  /// Every row, in order.
  public var entries: [KeyHelpEntry] { sections.flatMap(\.entries) }

  /// Every bare key command, in order: what the iPad registers.
  public var commands: [KeyHelpCommand] { entries.flatMap(\.commands) }

  /// Every row as a markdown table row, in order, for an app's test against its "Keys at a glance".
  public var markdownRows: [String] { entries.map(\.markdownRow) }

  /// The table's mistakes, each a sentence naming the row; empty when the table is sound. An app's host test asserts
  /// this is empty:
  /// - a row with no keys or no action;
  /// - a command whose key is neither a named key nor one visible character;
  /// - two commands on the same key with the same ⇧ (the second would never fire);
  /// - two commands with the same title (the ⌘ list would show it twice).
  public var problems: [String] {
    var found: [String] = []
    var byKey: [String: String] = [:]
    var titles: Set<String> = []
    for entry in entries {
      if entry.keys.trimmingCharacters(in: .whitespaces).isEmpty {
        found.append("A row with no keys: \"\(entry.action)\"")
      }
      if entry.action.trimmingCharacters(in: .whitespaces).isEmpty {
        found.append("Row \"\(entry.keys)\" says nothing about what it does")
      }
      for command in entry.commands {
        if !command.isValidKey {
          found.append("Row \"\(entry.keys)\": \"\(command.key)\" is not one visible character or a named key")
        }
        let slot = (command.shift ? "⇧" : "") + command.key
        if let earlier = byKey[slot] {
          found.append("Key \(slot) is claimed by both \"\(earlier)\" and \"\(command.title)\"")
        } else {
          byKey[slot] = command.title
        }
        if !titles.insert(command.title).inserted {
          found.append("Two commands are titled \"\(command.title)\"")
        }
      }
    }
    return found
  }

  /// The sections split into `count` columns in order, the first columns taking the extra section when they do not
  /// divide evenly: two columns of three sections are [1, 2] and [3].
  public func columns(_ count: Int) -> [[KeyHelpSection]] {
    let count = max(1, min(count, sections.count))
    guard count > 1 else { return [sections] }
    let (perColumn, extra) = sections.count.quotientAndRemainder(dividingBy: count)
    return (0..<count).map { column in
      let start = column * perColumn + min(column, extra)
      return Array(sections[start..<(start + perColumn + (column < extra ? 1 : 0))])
    }
  }
}
