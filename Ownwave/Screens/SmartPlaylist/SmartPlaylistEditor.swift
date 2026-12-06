//
//  SmartPlaylistEditor.swift
//  Ownwave
//

import SwiftUI

/// The smart playlist editor, a sheet with its own stack: the name, the rule
/// tree, limit and order. It saves on the server only and needs it.
struct SmartPlaylistEditor: View {
  /// What the editor opens on.
  struct Draft {
    /// The playlist whose rules are edited; nil for a new one.
    let playlist: Playlist?
    let name: String
    let tree: SmartRules.Tree

    /// Nil for rules the editor cannot read, which it never writes over.
    init?(_ editing: SceneModel.PlaylistEditing) {
      switch editing {
      case .newSmart(let rule):
        playlist = nil
        name = ""
        // A rule to change rather than an empty group.
        tree = SmartRules.Tree(startingWith: rule ?? SmartRules.Rule(.artist))
      case .rules(let playlist):
        guard playlist.hasEditableRules, let tree = playlist.rules?.tree else { return nil }
        self.playlist = playlist
        name = playlist.name
        self.tree = tree
      case .newList, .songs:
        return nil
      }
    }
  }

  let editing: SceneModel.PlaylistEditing
  /// Shows a playlist just created.
  let opened: (Playlist) -> Void

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albums: AlbumViewModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width
  private let original: Draft
  // Not private: the debug launch hook fills and saves a draft.
  @State var name: String
  @State var tree: SmartRules.Tree
  @State var path: [EditorRoute] = []
  @FocusState private var isNameFocused: Bool
  @StateObject private var names = LibraryNames()

  init(_ draft: Draft, editing: SceneModel.PlaylistEditing, opened: @escaping (Playlist) -> Void) {
    original = draft
    self.editing = editing
    self.opened = opened
    _name = State(initialValue: draft.name)
    _tree = State(initialValue: draft.tree)
  }

  private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isChanged: Bool { name != original.name || tree != original.tree }

  /// Why Save is off, said under the form.
  private var saveHint: String? {
    if !connectivity.canReachServer { return .notAvailableOffline }
    if tree.match.nodes.isEmpty { return "Add a rule to save." }
    if !tree.isComplete { return "Fill in every rule to save." }
    if trimmedName.isEmpty { return "Name the playlist to save." }
    return nil
  }

  var body: some View {
    EditorSheet(
      editing: editing, title: original.playlist == nil ? "New Smart Playlist" : "Edit Rules",
      path: $path, isChanged: isChanged, saveHint: saveHint, save: save
    ) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          EditorSection("Name") {
            EditorTextField(title: "Name", text: $name, focus: $isNameFocused)
              .submitLabel(.done)
          }
          EditorSection("Rules") {
            RuleGroupView(tree: $tree, group: tree.match, level: 0, editedId: original.playlist?.id)
          }
          EditorSection("Limit and order") {
            limitAndOrder
            if tree.order == .random {
              Text("A random pick stays the same for a day on all your devices.")
                .font(.footnote)
                .foregroundStyle(palette.secondary)
                .padding(.horizontal, 4)
                .padding(.top, 2)
            }
          }
          if let saveHint { SaveHint(saveHint) }
        }
        .pageMargins()
        .padding(.vertical, 12)
      }
      .scrollDismissesKeyboard(.interactively)
    } destination: { route in
      switch route {
      case .field(let id): FieldPicker(tree: $tree, ruleId: id)
      case .value(let id): ValuePicker(tree: $tree, ruleId: id, names: names)
      }
    }
    .task {
      if original.playlist == nil { isNameFocused = true }
    }
    #if DEBUG
      .task { await runDebugHooks() }
    #endif
  }

  @ViewBuilder private var limitAndOrder: some View {
    if EditorLayout.isOneLine(width) {
      HStack(spacing: 14) {
        limitRow
        palette.hairline.frame(width: 1).padding(.vertical, 10)
        orderRow
      }
      .padding(.horizontal, 14)
      .onPlatter()
    } else {
      VStack(spacing: 0) {
        limitRow
        palette.hairline.frame(height: 1)
        orderRow
      }
      .padding(.horizontal, 14)
      .onPlatter()
    }
  }

  /// The offered limits, and the stored one when it is none of them.
  private var limits: [Int?] {
    let offered: [Int?] = [nil, 10, 25, 50, 100, 250, 500]
    guard let limit = tree.limit, !offered.contains(limit) else { return offered }
    return [nil] + (offered.compactMap { $0 } + [limit]).sorted()
  }

  private var limitRow: some View {
    menuRow("Limit") {
      Picker("Limit", selection: $tree.limit) {
        ForEach(limits, id: \.self) { limit in
          Text(limit.map { counted($0, "song") } ?? "No limit").tag(limit)
        }
      }
    }
  }

  private var orderRow: some View {
    menuRow("Order") {
      Picker("Order", selection: $tree.order) {
        ForEach(SmartRules.Order.allCases, id: \.self) { Text($0.label).tag($0) }
      }
    }
  }

  private func menuRow(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
    HStack {
      Text(title)
      Spacer(minLength: 8)
      picker().pickerStyle(.menu).labelsHidden().tint(palette.secondary).fixedSize()
    }
    .frame(minHeight: 50)
  }

  /// Creates the playlist and shows it, or saves the rules of the one
  /// edited; a failure keeps the sheet.
  func save() async throws {
    guard saveHint == nil else { return }
    let rules = SmartRules(tree)
    if let playlist = original.playlist {
      _ = try await albums.save(playlist, name: trimmedName, rules: rules)
      scene.closeEditor(editing)
    } else {
      let created = try await albums.createPlaylist(name: trimmedName, rules: rules)
      // Not over whatever replaced the sheet meanwhile.
      if scene.closeEditor(editing) { opened(created) }
    }
  }
}
