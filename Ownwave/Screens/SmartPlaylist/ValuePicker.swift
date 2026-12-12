//
//  ValuePicker.swift
//  Ownwave
//

import SwiftUI

/// A text rule's value, pushed from its row: the comparison, the text, the
/// library's names that contain it, and the text as typed.
struct ValuePicker: View {
  @Binding var tree: SmartRules.Tree
  let ruleId: UUID
  @ObservedObject var names: LibraryNames

  @EnvironmentObject private var albums: AlbumViewModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.palette) private var palette
  @State private var query: String
  @FocusState private var isFocused: Bool
  /// The library's names for the rule's field, sorted when the field's list
  /// arrives or changes size rather than at every keystroke.
  @State private var listed: [String]?

  init(tree: Binding<SmartRules.Tree>, ruleId: UUID, names: LibraryNames) {
    _tree = tree
    self.ruleId = ruleId
    self.names = names
    var text = ""
    if case .text(let value)? = tree.wrappedValue.rule(ruleId)?.value { text = value }
    _query = State(initialValue: text)
  }

  private var typed: String { query.trimmingCharacters(in: .whitespaces) }

  var body: some View {
    ScrollView {
      if let rule = tree.rule(ruleId) {
        content(rule)
      }
    }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle(tree.rule(ruleId)?.field.label ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .containerBackground(palette.background, for: .navigation)
    .task { load() }
    .onChange(
      of: Lists(field: tree.rule(ruleId)?.field, albums: albums, names: names), initial: true
    ) {
      listed = $1.field.flatMap(library)
    }
  }

  /// What the sorted names are made from: the field and the size of each
  /// list it may pick from.
  private struct Lists: Equatable {
    let field: SmartRules.Field?
    let artists: Int
    let albums: Int
    let genres: Int?

    @MainActor init(field: SmartRules.Field?, albums: AlbumViewModel, names: LibraryNames) {
      self.field = field
      artists = albums.artists.count
      self.albums = albums.albums.count
      genres = names.genres?.count
    }
  }

  private func content(_ rule: SmartRules.Rule) -> some View {
    let matches = listed?.filter(contains) ?? []
    return VStack(alignment: .leading, spacing: 18) {
      ChipBar(
        options: rule.field.comparisons.map { ($0, $0.label(for: rule.field), nil) },
        selection: Binding {
          rule.comparison
        } set: { comparison in
          tree.editRule(ruleId) { $0.setComparison(comparison) }
        })
      EditorSection(rule.field == .title ? "Text" : "Name") {
        EditorTextField(title: rule.field.label, text: $query, focus: $isFocused)
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
          .submitLabel(.done)
          .onSubmit(useTyped)
      }
      if !matches.isEmpty {
        EditorSection("In your library") {
          LazyPlatter(count: matches.count) {
            ForEach(Array(matches.enumerated()), id: \.element) { index, name in
              nameRow(name, isPicked: rule.value == .text(name)).platterRow(index)
            }
          }
        }
      }
      if !typed.isEmpty {
        Button(action: useTyped) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Use “\(typed)” as typed").foregroundStyle(palette.accent)
            if let hint = hint(rule, listed: listed) {
              Text(hint).font(.footnote).foregroundStyle(palette.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(horizontal: 14, vertical: 12)
      }
      if rule.field == .artist || rule.field == .albumArtist {
        Text(
          "Your server matches artists by name. “contains” also finds features, and longer "
            + "names that include the text."
        )
        .font(.footnote)
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 4)
      }
    }
    .pageMargins()
    .padding(.vertical, 12)
  }

  private func nameRow(_ name: String, isPicked: Bool) -> some View {
    Button {
      pick(name)
    } label: {
      HStack(spacing: 10) {
        Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        if isPicked {
          Image(systemName: "checkmark")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(palette.accent)
        }
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isPicked ? .isSelected : [])
  }

  /// The names the library holds for `field`, sorted and each once; nil
  /// for a field without a list, and for the genres until the server gave
  /// them.
  private func library(_ field: SmartRules.Field) -> [String]? {
    let names: [String]? =
      switch field {
      case .artist: albums.artists.map(\.name)
      case .albumArtist: albums.artists.filter(\.isAlbumArtist).map(\.name)
      case .album: albums.albums.map(\.name)
      case .genre: self.names.genres
      default: nil
      }
    return names.map { Set($0).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
  }

  private func contains(_ name: String) -> Bool {
    typed.isEmpty
      || name.range(of: typed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
  }

  /// Why "is" on the typed text may match nothing: no name in the library
  /// is spelled that way.
  private func hint(_ rule: SmartRules.Rule, listed: [String]?) -> String? {
    guard rule.comparison == .is, let listed,
      !listed.contains(where: { $0.compare(typed, options: .caseInsensitive) == .orderedSame })
    else { return nil }
    let holder =
      switch rule.field {
      case .album: "an album"
      case .genre: "a genre"
      default: "an artist"
      }
    return "Matches nothing with “is” unless \(holder) has exactly this name"
  }

  private func pick(_ name: String) {
    tree.editRule(ruleId) { $0.value = .text(name) }
    dismiss()
  }

  private func useTyped() {
    guard !typed.isEmpty else { return }
    pick(typed)
  }

  /// Asks for the list the field picks from when it is not loaded, and
  /// puts the cursor in the field.
  private func load() {
    switch tree.rule(ruleId)?.field {
    case .artist?, .albumArtist?: albums.fetch(.artists)
    case .album?: albums.fetch(.albums)
    case .genre?: names.loadGenres()
    default: break
    }
    isFocused = true
  }
}
