//
//  Theme.swift
//  Ownwave
//

import SwiftUI

extension EnvironmentValues {
  /// The palette of the color scheme in use; set by RootView.
  @Entry var palette = Palette.dark
}

/// The phone's type scale: the brand face for titles and buttons, SF text
/// styles for everything people read, so Dynamic Type applies.
extension Font {
  /// Screen titles such as Library and Your Taste.
  static let pageTitle = brand(34, relativeTo: .largeTitle)
  /// Album, artist and playlist names over their header.
  static let heroTitle = brand(26, relativeTo: .title)
  /// Section headers: Pinned, Recently Played, Top Songs.
  static let sectionTitle = brand(21, relativeTo: .title2)
  /// The song on Now Playing.
  static let playerTitle = brand(24, relativeTo: .title2)
  static let buttonLabel = brand(17, relativeTo: .headline)
  static let rowTitle = Font.system(.body, weight: .medium)
  static let rowSubtitle = Font.system(.subheadline)
  static let meta = Font.system(.footnote)
}

/// The app's name, "Own" in the text color and "wave" in the accent, at
/// Home's size unless the screen gives its own.
struct Wordmark: View {
  var size: CGFloat = 26
  var textStyle: Font.TextStyle = .title
  @Environment(\.palette) private var palette

  var body: some View {
    let own = Text("Own").foregroundStyle(palette.text)
    let wave = Text("wave").foregroundStyle(palette.accent)
    Text("\(own)\(wave)")
      .font(.familjen(size, relativeTo: textStyle))
      .tracking(-0.035 * size)
  }
}

/// A screen's own large title, as in the design (not the navigation bar's).
struct PageTitle: View {
  let text: String

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.pageTitle)
      .tracking(-0.02 * 34)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 4)
  }
}

/// A section's heading, with what its row holds after it: See all, Play
/// and Shuffle.
struct SectionTitle<Trailing: View>: View {
  let text: String
  /// Between the heading and what follows it; the system's when nil.
  var spacing: CGFloat?
  @ViewBuilder var trailing: Trailing

  init(_ text: String, spacing: CGFloat? = nil, @ViewBuilder trailing: () -> Trailing) {
    self.text = text
    self.spacing = spacing
    self.trailing = trailing()
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: spacing) {
      Text(text)
        .font(.sectionTitle)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
      trailing
    }
  }
}

extension SectionTitle where Trailing == EmptyView {
  init(_ text: String) {
    self.init(text) { EmptyView() }
  }
}

extension View {
  /// A heading row's "See all": small, in the accent.
  func seeAllStyle() -> some View { modifier(SeeAllStyle()) }

  /// A card's small caps line in the mono face: "PLAYING · 0:09 / 8:34".
  func capsLabel() -> some View {
    font(.counter).tracking(1.3).textCase(.uppercase).monospacedDigit()
  }
}

private struct SeeAllStyle: ViewModifier {
  @Environment(\.palette) private var palette

  func body(content: Content) -> some View {
    content.font(.rowSubtitle).foregroundStyle(palette.accent)
  }
}
