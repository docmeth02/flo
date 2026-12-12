//
//  Rows.swift
//  Ownwave
//

import SwiftUI

/// What sits at the left of a row.
enum RowArt {
  /// An album's cover, or another the server keeps under that id, as a
  /// playlist's mosaic.
  case cover(albumId: String, artId: String? = nil)
  case glyph(GlyphTile)
  /// The artist's picture, or the microphone tile.
  case artist(Artist)
}

/// A list row: art, title and subtitle, and an optional trailing view. The
/// title takes the accent colour when the row is playing.
struct ItemRow<Subtitle: View, Trailing: View>: View {
  let art: RowArt
  let title: String
  var isPlaying = false
  /// The title's colour while the row is not playing; the text colour when
  /// nil.
  var titleColor: Color?
  var artSize: CGFloat = 48
  /// Two for subtitles that say more than an artist, such as a skip's.
  var subtitleLines = 1
  /// The lines under the title, in the subtitle's font and colour.
  @ViewBuilder var subtitle: Subtitle
  @ViewBuilder var trailing: Trailing

  @Environment(\.palette) private var palette

  var body: some View {
    HStack(spacing: 12) {
      switch art {
      case .cover(let albumId, let artId):
        CoverArt(albumId: albumId, artId: artId, radius: 7).frame(width: artSize, height: artSize)
      case .glyph(let tile):
        tile.frame(width: artSize, height: artSize)
      case .artist(let artist):
        ArtistArt(artist: artist).frame(width: artSize, height: artSize)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(title)
          .font(.rowTitle)
          .foregroundStyle(isPlaying ? palette.accent : titleColor ?? palette.text)
          .lineLimit(1)
        subtitle
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
          .lineLimit(subtitleLines)
      }
      Spacer(minLength: 0)
      trailing
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
  }
}

extension ItemRow where Subtitle == Text? {
  /// A row whose subtitle is one text, left out when empty.
  init(
    art: RowArt, title: String, subtitle: String = "", isPlaying: Bool = false,
    artSize: CGFloat = 48, subtitleLines: Int = 1, @ViewBuilder trailing: () -> Trailing
  ) {
    self.init(
      art: art, title: title, isPlaying: isPlaying, artSize: artSize, subtitleLines: subtitleLines
    ) {
      if !subtitle.isEmpty { Text(subtitle) }
    } trailing: {
      trailing()
    }
  }
}

extension ItemRow where Subtitle == Text?, Trailing == EmptyView {
  init(art: RowArt, title: String, subtitle: String = "", artSize: CGFloat = 48) {
    self.init(art: art, title: title, subtitle: subtitle, artSize: artSize) { EmptyView() }
  }
}

/// A song with its cover, and the artist under it unless `subtitle` says
/// otherwise; its marks before what trails it.
struct SongRow<Trailing: View>: View {
  let song: Song
  let menu: MenuTarget
  /// As `PlayerViewModel.marks(of:)` gives them to the screen, which
  /// observes the stars and ratings.
  let marks: [SongMark]
  var subtitle: String?
  var artSize: CGFloat = 44
  let play: () -> Void
  @ViewBuilder var trailing: Trailing

  @EnvironmentObject private var player: PlayerViewModel

  var body: some View {
    ItemRow(
      art: .cover(albumId: song.albumId), title: song.title, subtitle: subtitle ?? song.artist,
      isPlaying: player.isCurrent(song), artSize: artSize
    ) {
      SongMarks(marks: marks)
      trailing
    }
    .songActions(menu, play: play)
  }
}

/// A song's marks on its row, a heart, Boosted or Avoided, each small in
/// its colour. Nothing at all for a song without one, so the row keeps its
/// spacing.
struct SongMarks: View {
  let marks: [SongMark]

  private var shown: [SongMark] {
    #if DEBUG
      if let marks = Self.debugShown { return marks }
    #endif
    return marks
  }

  var body: some View {
    let shown = shown
    if !shown.isEmpty {
      HStack(spacing: 4) {
        ForEach(shown, id: \.self) { mark in
          Image(systemName: mark.systemImage)
            .foregroundStyle(mark.color)
            .accessibilityLabel(mark.title)
        }
      }
      .font(.system(size: 12))
    }
  }
}

extension View {
  /// A song row's actions: a tap plays, a long press opens the item menu.
  func songActions(_ menu: MenuTarget, play: @escaping () -> Void) -> some View {
    onTapGesture(perform: play)
      .accessibilityAddTraits(.isButton)
      .itemMenu(menu)
  }
}

/// Rows on one platter with hairlines between them, as the design groups
/// lists. A list whose order matters little `flows` into two columns in a
/// wide column, the first half on the left.
struct Platter<Content: View>: View {
  var flows = false
  @ViewBuilder var content: Content

  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  var body: some View {
    Group(subviews: content) { rows in
      if flows, PageLayout.isWide(width) {
        let half = (rows.count + 1) / 2
        Columns(spacing: 24) {
          column(rows[..<half])
        } trailing: {
          column(rows[half...])
        }
      } else {
        column(rows[...])
      }
    }
    .padding(.horizontal, 12)
    .onPlatter()
  }

  private func column(_ rows: SubviewsCollection.SubSequence) -> some View {
    VStack(spacing: 0) {
      ForEach(rows) { row in
        if row.id != rows.first?.id { palette.hairline.frame(height: 1).padding(.leading, 12) }
        row
      }
    }
  }
}

extension View {
  /// The platter's surface and corners behind a card: a group of rows, a
  /// Settings group, a Taste card.
  func onPlatter() -> some View { modifier(OnPlatter()) }
}

private struct OnPlatter: ViewModifier {
  @Environment(\.palette) private var palette

  func body(content: Content) -> some View {
    content.background(palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
  }
}

/// The trailing chevron of a row that opens something.
struct Chevron: View {
  @Environment(\.palette) private var palette

  var body: some View {
    Image(systemName: "chevron.right")
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(palette.secondary)
  }
}

/// Green while the server or watch answers, else the secondary color.
struct StatusDot: View {
  let isOn: Bool

  @Environment(\.palette) private var palette

  var body: some View {
    Circle().fill(isOn ? Color.downloaded : palette.secondary).frame(width: 7, height: 7)
  }
}

extension View {
  /// Content on a platter of its own, with the room around it.
  func card(horizontal: CGFloat, vertical: CGFloat) -> some View {
    modifier(Card(horizontal: horizontal, vertical: vertical))
  }
}

private struct Card: ViewModifier {
  let horizontal: CGFloat
  let vertical: CGFloat

  @Environment(\.palette) private var palette

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, horizontal)
      .padding(.vertical, vertical)
      .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

/// That nothing is saved while Core Data runs in memory, on Home and in
/// Settings' storage card: the warning's glyph and a faint wash of it,
/// with the text in the text color so it reads in both schemes.
struct StorageWarning: View {
  @Environment(\.palette) private var palette

  static var isShown: Bool {
    #if DEBUG
      if debugShows { return true }
    #endif
    return CoreDataManager.shared.isUsingVolatileStore
  }

  var body: some View {
    Label {
      Text(String.storageUnavailable).foregroundStyle(palette.text)
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.warning)
    }
    .font(.rowSubtitle)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 14)
    .padding(.vertical, 12)
    .background(
      Color.warning.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
}

/// The song's progress as a thin bar in `tint`. It observes the clock
/// itself, so the screen around it does not redraw every second.
struct ProgressLine: View {
  @ObservedObject var clock: PlayerClock
  let tint: Color

  @Environment(\.palette) private var palette

  var body: some View {
    GeometryReader { proxy in
      Capsule().fill(palette.hairline)
        .overlay(alignment: .leading) {
          Capsule().fill(tint).frame(width: proxy.size.width * clock.clampedProgress)
        }
    }
    .frame(height: 3)
  }
}

/// Loading, empty and failed states of a list, with Try Again.
struct StateView: View {
  enum Kind {
    case loading
    case empty(String)
    case error(String, retry: () -> Void)
  }

  let kind: Kind
  /// A glyph over an empty list's text.
  var systemImage: String?

  @Environment(\.palette) private var palette

  var body: some View {
    VStack(spacing: 12) {
      switch kind {
      case .loading:
        ProgressView()
      case .empty(let text):
        if let systemImage {
          Image(systemName: systemImage)
            .font(.system(size: 34, weight: .light))
            .foregroundStyle(palette.secondary.opacity(0.6))
        }
        Text(text).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
      case .error(let text, let retry):
        Text(text).foregroundStyle(palette.secondary).multilineTextAlignment(.center)
        Button("Try Again", action: retry)
          .buttonStyle(PlatterButtonStyle(height: 44))
          .frame(maxWidth: 200)
      }
    }
    .font(.rowSubtitle)
    .frame(maxWidth: .infinity)
    .padding(.vertical, 40)
  }
}

extension StateView {
  /// A list without rows: loading, the server away with Try Again, or
  /// `empty` under the glyph.
  init(state: ListState, empty: String, systemImage: String?, retry: @escaping () -> Void) {
    kind =
      state.isLoading
      ? .loading
      : state.failed ? .error("The server could not be reached.", retry: retry) : .empty(empty)
    self.systemImage = systemImage
  }
}
