//
//  EditorParts.swift
//  Ownwave
//

import SwiftUI

/// The editor's one breakpoint: from this sheet width on, a rule's field,
/// comparison and value sit on one line, and Limit beside Order.
enum EditorLayout {
  static let oneLineWidth: CGFloat = 500

  static func isOneLine(_ width: CGFloat) -> Bool { width >= oneLineWidth }
}

/// A part of the editor under its small caps title: Name, Rules, Limit and
/// order.
struct EditorSection<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content

  @Environment(\.palette) private var palette

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .capsLabel()
        .foregroundStyle(palette.secondary)
        .padding(.horizontal, 4)
        .accessibilityAddTraits(.isHeader)
      content
    }
  }
}

/// A text input on a platter, outlined in the accent while focused; a
/// search field with a glyph and a placeholder.
struct EditorTextField: View {
  let title: String
  @Binding var text: String
  var focus: FocusState<Bool>.Binding
  var systemImage: String?
  var prompt: String?

  @Environment(\.palette) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
    HStack(spacing: 10) {
      if let systemImage {
        Image(systemName: systemImage).foregroundStyle(palette.secondary)
      }
      TextField(
        title, text: $text,
        prompt: Text(prompt ?? "").foregroundStyle(palette.secondary)
      )
      .focused(focus)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 13)
    .background(palette.surface, in: shape)
    .overlay {
      if focus.wrappedValue { shape.strokeBorder(palette.accent, lineWidth: 1.5) }
    }
  }
}

/// A rule's field or comparison, or a group's mode: a small chip with a
/// chevron when it opens something.
struct RuleChip: View {
  let text: String
  var opens = true

  @Environment(\.palette) private var palette

  init(_ text: String, opens: Bool = true) {
    self.text = text
    self.opens = opens
  }

  var body: some View {
    HStack(spacing: 4) {
      Text(text).lineLimit(1)
      if opens {
        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
      }
    }
    .font(.footnote.weight(.medium))
    .foregroundStyle(palette.text)
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(
      palette.text.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

/// A menu's label: the value chosen and a chevron.
struct MenuValueLabel: View {
  let text: String
  var color: Color?

  @Environment(\.palette) private var palette

  init(_ text: String, color: Color? = nil) {
    self.text = text
    self.color = color
  }

  var body: some View {
    HStack(spacing: 5) {
      Text(text).lineLimit(1)
      Image(systemName: "chevron.down")
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(palette.secondary)
    }
    .foregroundStyle(color ?? palette.text)
  }
}

/// The names a text rule picks from that the library lists hold no copy
/// of: the genres, asked for until the server listed them.
@MainActor
final class LibraryNames: ObservableObject {
  /// Nil until the server listed them, and when it could not.
  @Published private(set) var genres: [String]?
  private var asksForGenres = false

  func loadGenres() {
    guard !asksForGenres else { return }
    asksForGenres = true
    Task {
      genres = try? await LibraryAPI.getGenres()
      asksForGenres = genres != nil
    }
  }
}
