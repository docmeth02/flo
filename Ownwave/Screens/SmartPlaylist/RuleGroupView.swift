//
//  RuleGroupView.swift
//  Ownwave
//

import SwiftUI

/// What the smart playlist editor pushes inside its sheet: a rule's field
/// or text value. The editor of picked songs has its own,
/// `PlaylistEditor.Route`.
enum EditorRoute: Hashable {
  case field(UUID)
  case value(UUID)
}

/// A group of rules: "Match all of these", its rules and its nested groups,
/// each layer on a slightly lighter platter than the one it sits on.
struct RuleGroupView: View {
  @Binding var tree: SmartRules.Tree
  let group: SmartRules.Group
  /// 0 for the outermost group.
  let level: Int
  /// The playlist being edited, which a rule cannot point at.
  let editedId: String?

  @Environment(\.palette) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 4)
      ForEach(group.nodes) { node in
        switch node {
        case .rule(let rule):
          RuleRow(tree: $tree, rule: rule, editedId: editedId)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        case .group(let nested):
          RuleGroupView(tree: $tree, group: nested, level: level + 1, editedId: editedId)
            .padding([.horizontal, .bottom], 10)
        }
      }
    }
    .padding(.bottom, 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      level == 0 ? palette.surface : palette.text.opacity(0.04),
      in: RoundedRectangle(cornerRadius: CGFloat(20 - 5 * level), style: .continuous))
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text("Match").foregroundStyle(palette.secondary)
      Menu {
        Picker(
          "Match",
          selection: Binding {
            group.matchesAll
          } set: { all in
            tree.editGroup(group.id) { $0.matchesAll = all }
          }
        ) {
          Text("All of These").tag(true)
          Text("Any of These").tag(false)
        }
        if level > 0 {
          Button("Remove Group", systemImage: "minus.circle", role: .destructive) {
            tree.remove(group.id)
          }
        }
      } label: {
        RuleChip(group.matchesAll ? "all" : "any")
      }
      .accessibilityLabel("Match \(group.matchesAll ? "all" : "any") of these")
      Text("of these").foregroundStyle(palette.secondary).lineLimit(1)
      Spacer(minLength: 4)
      Button {
        tree.editGroup(group.id) { $0.nodes.append(.rule(SmartRules.Rule(.artist))) }
      } label: {
        Label("Rule", systemImage: "plus")
      }
      .accessibilityLabel("Add Rule")
      if level + 1 < SmartRules.maxDepth {
        Button {
          tree.editGroup(group.id) { parent in
            // The other mode: a nested group of the same one would change
            // nothing.
            let nested = SmartRules.Group(
              matchesAll: !parent.matchesAll, [.rule(SmartRules.Rule(.artist))])
            parent.nodes.append(.group(nested))
          }
        } label: {
          Label("Group", systemImage: "plus")
        }
        .accessibilityLabel("Add Group")
      }
    }
    .font(.footnote)
    .labelStyle(AddLabelStyle())
    .foregroundStyle(palette.accent)
  }
}

/// "+ Rule": the plus small beside the title.
private struct AddLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 3) {
      configuration.icon.font(.system(size: 11, weight: .bold))
      configuration.title.fontWeight(.medium)
    }
    .lineLimit(1)
  }
}

/// One rule: its field (which opens the field picker), its comparison and
/// its value, under each other in a narrow sheet and on one line in a wide
/// one.
struct RuleRow: View {
  @Binding var tree: SmartRules.Tree
  let rule: SmartRules.Rule
  let editedId: String?

  @EnvironmentObject private var albums: AlbumViewModel
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  var body: some View {
    HStack(spacing: 10) {
      if EditorLayout.isOneLine(width) {
        HStack(spacing: 8) {
          fieldChip
          comparisonChip
          value.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 4)
        }
      } else {
        VStack(alignment: .leading, spacing: 7) {
          HStack(spacing: 6) {
            fieldChip
            comparisonChip
          }
          value
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Button {
        tree.remove(rule.id)
      } label: {
        Image(systemName: "minus.circle")
          .font(.system(size: 20))
          .foregroundStyle(palette.secondary)
      }
      .accessibilityLabel("Remove Rule")
    }
  }

  private var fieldChip: some View {
    NavigationLink(value: EditorRoute.field(rule.id)) {
      RuleChip(rule.field.label)
    }
    .buttonStyle(.plain)
    .layoutPriority(1)
    .accessibilityLabel("Field, \(rule.field.label)")
  }

  @ViewBuilder private var comparisonChip: some View {
    let label = rule.comparison.label(for: rule.field)
    if rule.field.comparisons.count > 1 {
      Menu {
        Picker(
          "Comparison",
          selection: Binding {
            rule.comparison
          } set: { comparison in
            tree.editRule(rule.id) { $0.setComparison(comparison) }
          }
        ) {
          ForEach(rule.field.comparisons, id: \.self) { comparison in
            Text(comparison.label(for: rule.field)).tag(comparison)
          }
        }
      } label: {
        RuleChip(label)
      }
      .accessibilityLabel("Comparison, \(label)")
    } else {
      RuleChip(label, opens: false)
    }
  }

  @ViewBuilder private var value: some View {
    switch (rule.field.kind, rule.value) {
    case (.text, .text(let text)):
      NavigationLink(value: EditorRoute.value(rule.id)) {
        Text(text.isEmpty ? "Choose" : text)
          .foregroundStyle(text.isEmpty ? palette.accent : palette.text)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
          .frame(maxWidth: .infinity, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(text.isEmpty ? "Choose a value" : "Value, \(text)")
    case (.number, .range):
      HStack(spacing: 8) {
        NumberField(title: "From", value: number(.lower))
        Text("to").foregroundStyle(palette.secondary)
        NumberField(title: "To", value: number(.upper))
      }
    case (.number, _):
      NumberField(title: rule.field.label, value: number(.single))
    case (.days, _):
      HStack(spacing: 8) {
        NumberField(title: "Days", value: number(.single))
        Text("days").foregroundStyle(palette.secondary)
      }
    case (.stars, .number(let stars)):
      Menu {
        Picker("Stars", selection: number(.single)) {
          Text("Unrated").tag(0)
          ForEach(1...5, id: \.self) { Text(counted($0, "star")).tag($0) }
        }
      } label: {
        Stars(count: stars)
      }
      .accessibilityLabel(rule.valueText())
    case (.flag, .flag(let flag)):
      Menu {
        Picker(
          rule.field.label,
          selection: Binding {
            flag
          } set: { flag in
            tree.editRule(rule.id) { $0.value = .flag(flag) }
          }
        ) {
          Text("Yes").tag(true)
          Text("No").tag(false)
        }
      } label: {
        MenuValueLabel(flag ? "Yes" : "No")
      }
    case (.playlist, .playlist(let id)):
      let choices = albums.playlists.filter { $0.id != editedId }
      Menu {
        Picker(
          "Playlist",
          selection: Binding {
            id
          } set: { id in
            tree.editRule(rule.id) { $0.value = .playlist(id) }
          }
        ) {
          ForEach(choices) { Text($0.name).tag($0.id) }
        }
      } label: {
        let name = albums.playlists.first { $0.id == id }?.name
        MenuValueLabel(
          id.isEmpty ? "Choose a playlist" : name ?? "A playlist",
          color: id.isEmpty ? palette.accent : nil)
      }
    default:
      // None: a rule's value changes with its field's kind.
      EmptyView()
    }
  }

  private enum NumberPart { case single, lower, upper }

  /// The rule's number, or one bound of its range.
  private func number(_ part: NumberPart) -> Binding<Int> {
    Binding {
      switch (part, rule.value) {
      case (.single, .number(let number)): number
      case (.lower, .range(let lower, _)): lower
      case (.upper, .range(_, let upper)): upper
      default: 0
      }
    } set: { number in
      tree.editRule(rule.id) { rule in
        switch (part, rule.value) {
        case (.single, _): rule.value = .number(number)
        case (.lower, .range(_, let upper)): rule.value = .range(number, upper)
        case (.upper, .range(let lower, _)): rule.value = .range(lower, number)
        default: break
        }
      }
    }
  }
}

/// A star rating in the accent, the stars it lacks dimmed; "Unrated" for
/// none.
private struct Stars: View {
  let count: Int

  @Environment(\.palette) private var palette

  var body: some View {
    if count == 0 {
      MenuValueLabel("Unrated")
    } else {
      HStack(spacing: 3) {
        ForEach(1...5, id: \.self) { star in
          Image(systemName: "star.fill")
            .foregroundStyle(star <= count ? palette.accent : palette.secondary.opacity(0.35))
        }
      }
      .font(.system(size: 15))
    }
  }
}

/// A whole number typed in place. While it is empty its value is -1, which
/// no rule takes, so the draft cannot be saved with a number not shown.
private struct NumberField: View {
  let title: String
  @Binding var value: Int
  @State private var text: String

  @Environment(\.palette) private var palette

  init(title: String, value: Binding<Int>) {
    self.title = title
    _value = value
    _text = State(initialValue: Self.text(value.wrappedValue))
  }

  var body: some View {
    TextField(title, text: $text, prompt: Text(""))
      .keyboardType(.numberPad)
      .monospacedDigit()
      .multilineTextAlignment(.center)
      .frame(width: 64)
      .padding(.vertical, 5)
      .background(
        palette.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous)
      )
      .onChange(of: value) { _, value in
        if (Int(text) ?? -1) != value { text = Self.text(value) }
      }
      .onChange(of: text) { _, typed in
        let digits = String(typed.filter { $0.isASCII && $0.isNumber }.prefix(5))
        guard digits == typed else {
          text = digits
          return
        }
        value = Int(digits) ?? -1
      }
  }

  private static func text(_ value: Int) -> String { value < 0 ? "" : String(value) }
}
