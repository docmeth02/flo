//
//  FieldPicker.swift
//  Ownwave
//

import SwiftUI

/// What a rule tests, pushed from its field chip: the music's own fields,
/// the listening ones with the ready-made Boosted and Not avoided, and
/// playlists.
struct FieldPicker: View {
  @Binding var tree: SmartRules.Tree
  let ruleId: UUID

  @Environment(\.dismiss) private var dismiss
  @Environment(\.palette) private var palette

  /// One row: what it sets on the rule, and whether the rule is that now.
  private struct Choice: Identifiable {
    let title: String
    var detail = ""
    let apply: (inout SmartRules.Rule) -> Void
    let isPicked: (SmartRules.Rule) -> Bool

    var id: String { title }

    static func field(_ field: SmartRules.Field) -> Choice {
      Choice(title: field.label) {
        $0.setField(field)
      } isPicked: {
        $0.field == field && $0 != .boosted && $0 != .notAvoided
      }
    }

    static func preset(_ title: String, _ detail: String, _ preset: SmartRules.Rule) -> Choice {
      Choice(title: title, detail: detail) {
        $0.field = preset.field
        $0.comparison = preset.comparison
        $0.value = preset.value
      } isPicked: {
        $0 == preset
      }
    }

    static func playlist(_ title: String, _ comparison: SmartRules.Comparison) -> Choice {
      Choice(title: title) {
        $0.setField(.playlist)
        $0.setComparison(comparison)
      } isPicked: {
        $0.field == .playlist && $0.comparison == comparison
      }
    }
  }

  private static let sections: [(title: String, choices: [Choice])] = [
    ("Music", [.artist, .albumArtist, .album, .title, .genre, .year].map(Choice.field)),
    (
      "Your listening",
      [.liked, .albumLiked, .artistLiked, .rating, .albumRating, .artistRating].map(Choice.field)
        + [
          .preset("Boosted", "rated 5", .boosted),
          .preset("Not avoided", "not rated 1", .notAvoided),
        ] + [.playCount, .lastPlayed, .dateAdded].map(Choice.field)
    ),
    ("Playlists", [.playlist("Is in playlist", .is), .playlist("Is not in playlist", .isNot)]),
  ]

  var body: some View {
    ScrollView {
      if let rule = tree.rule(ruleId) {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(Self.sections, id: \.title) { section in
            EditorSection(section.title) {
              Platter {
                ForEach(section.choices) { row($0, rule: rule) }
              }
            }
          }
        }
        .pageMargins()
        .padding(.vertical, 12)
      }
    }
    .navigationTitle("Field")
    .navigationBarTitleDisplayMode(.inline)
    .containerBackground(palette.background, for: .navigation)
  }

  private func row(_ choice: Choice, rule: SmartRules.Rule) -> some View {
    let isPicked = choice.isPicked(rule)
    return Button {
      tree.editRule(ruleId, choice.apply)
      dismiss()
    } label: {
      HStack(spacing: 10) {
        Text(choice.title).frame(maxWidth: .infinity, alignment: .leading)
        Text(choice.detail).font(.footnote).foregroundStyle(palette.secondary)
        Image(systemName: "checkmark")
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(palette.accent)
          .opacity(isPicked ? 1 : 0)
      }
      .frame(minHeight: 44)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isPicked ? .isSelected : [])
  }
}
