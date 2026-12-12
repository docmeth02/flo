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

struct SectionTitle: View {
  let text: String

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.sectionTitle)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 4)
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
