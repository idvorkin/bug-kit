//  Keys (story 053): the "?" sheet and the iPad's keyboard commands, drawn from one `KeyHelpTable`. iOS and macOS;
//  no UIApplication, so an iPad, a Mac and an extension can all show it.

#if canImport(SwiftUI) && (os(iOS) || os(macOS))
  import SwiftUI

  extension KeyHelpCommand {
    /// The key as SwiftUI's keyboard shortcuts name it.
    public var equivalent: KeyEquivalent {
      switch key {
      case "space": .space
      case "escape": .escape
      case "return": .return
      case "tab": .tab
      case "delete": .delete
      case "left": .leftArrow
      case "right": .rightArrow
      case "up": .upArrow
      case "down": .downArrow
      default: KeyEquivalent(Character(key))
      }
    }

    /// ⇧ when the row says so, else no modifiers.
    public var modifiers: EventModifiers { shift ? .shift : [] }
  }

  /// The table's sections as titled grids: plain views, so an app can also draw them with `ImageRenderer`.
  public struct KeyHelpList: View {
    private let title: String
    private let table: KeyHelpTable
    private let columns: Int

    public init(title: String, table: KeyHelpTable, columns: Int = 1) {
      self.title = title
      self.table = table
      self.columns = columns
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        if !title.isEmpty { Text(title).font(.title3.bold()) }
        HStack(alignment: .top, spacing: 28) {
          ForEach(Array(table.columns(columns).enumerated()), id: \.offset) { _, column in
            VStack(alignment: .leading, spacing: 16) {
              ForEach(Array(column.enumerated()), id: \.offset) { _, section in
                KeyHelpSectionView(section: section)
              }
            }
          }
        }
      }
    }
  }

  /// One section: its heading (when it has one) and its rows, the keys in bold.
  struct KeyHelpSectionView: View {
    let section: KeyHelpSection

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        if !section.title.isEmpty { Text(section.title).font(.headline) }
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
          ForEach(Array(section.entries.enumerated()), id: \.offset) { _, entry in
            GridRow {
              Text(entry.keys)
                .font(.system(.body, design: section.monospacedKeys ? .monospaced : .default)).bold()
              Text(entry.action).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
  }

  /// The "?" sheet: the title, every section, and Done. Esc closes it (Done is the cancel action); "?" while it is
  /// open closes it too, when the app routes "?" to `onDone`.
  public struct KeyHelpSheet: View {
    private let title: String
    private let table: KeyHelpTable
    private let columns: Int
    private let onDone: () -> Void

    public init(title: String = "Keys", table: KeyHelpTable, columns: Int = 1, onDone: @escaping () -> Void) {
      self.title = title
      self.table = table
      self.columns = columns
      self.onDone = onDone
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        ScrollView { KeyHelpList(title: title, table: table, columns: columns) }
        HStack {
          Spacer()
          Button("Done", action: onDone).keyboardShortcut(.cancelAction)
        }
      }
      .padding(20)
      .frame(minWidth: columns > 1 ? 620 : 420)
    }
  }

  /// The table's bare keys as a menu of keyboard commands: an iPad lists them when ⌘ is held. Each runs `perform`
  /// with its command, unless `blocked` says a sheet is in front (What's new, About, a bug report), when nothing
  /// happens.
  public struct KeyHelpCommandMenu: Commands {
    private let name: String
    private let table: KeyHelpTable
    private let blocked: () -> Bool
    private let perform: (KeyHelpCommand) -> Void

    public init(
      _ name: String, table: KeyHelpTable, blocked: @escaping () -> Bool = { false },
      perform: @escaping (KeyHelpCommand) -> Void
    ) {
      self.name = name
      self.table = table
      self.blocked = blocked
      self.perform = perform
    }

    public var body: some Commands {
      CommandMenu(name) {
        ForEach(Array(table.commands.enumerated()), id: \.offset) { _, command in
          Button(command.title) {
            guard !blocked() else { return }
            perform(command)
          }
          .keyboardShortcut(command.equivalent, modifiers: command.modifiers)
        }
      }
    }
  }

  #Preview("Keys, two columns") {
    KeyHelpSheet(
      title: "Magic Monitor keys",
      table: KeyHelpTable([
        KeyHelpSection(
          "Live",
          [
            KeyHelpEntry("Space", "open replay on the last frame", [KeyHelpCommand("space", "Open Replay")]),
            KeyHelpEntry("H", "smart zoom follows hands", [KeyHelpCommand("h", "Smart Zoom")]),
          ]),
        KeyHelpSection(
          "Replay",
          [
            KeyHelpEntry(
              "← →", "one frame", [KeyHelpCommand("left", "Back a Frame"), KeyHelpCommand("right", "Forward a Frame")]),
            KeyHelpEntry("⌘S", "save the clip"),
          ]),
        KeyHelpSection("Touch", monospacedKeys: false, [KeyHelpEntry("pinch", "zoom at the fingers")]),
      ]),
      columns: 2, onDone: {})
  }
#endif
