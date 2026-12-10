//
//  LibraryParts.swift
//  Ownwave
//

import SwiftUI

/// An album's cover with its name and a line under it, opening the album:
/// Recently Played, the Library grid, Search and an artist's albums. Without
/// a `width` it fills its grid column.
struct AlbumTile: View {
  let album: Album
  var subtitle: String?
  var width: CGFloat?
  var mark: Mark?

  /// A glyph after the line under the name.
  enum Mark {
    case downloaded, pinned
  }

  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var contentWidth

  var body: some View {
    NavigationLink(value: Route.album(album)) {
      VStack(alignment: .leading, spacing: 7) {
        // The iPad's covers are smaller than a phone's two to a row.
        CoverArt(albumId: album.id, radius: PageLayout.isWide(contentWidth) ? 12 : 14)
          .aspectRatio(1, contentMode: .fit)
        VStack(alignment: .leading, spacing: 1) {
          // Two lines tell editions of one album apart in a narrow tile.
          // Set as English, which breaks between words: a German device
          // would hyphenate a name by German rules ("AWA-KENS").
          Text(album.name)
            .font(.rowSubtitle.weight(.semibold))
            .foregroundStyle(palette.text)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .typesettingLanguage(Locale.Language(identifier: "en"))
          HStack(spacing: 4) {
            Text(subtitle ?? album.albumArtist)
            switch mark {
            case .downloaded:
              Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(Color.downloaded)
                .accessibilityLabel("Downloaded")
            case .pinned:
              Image(systemName: "pin.fill")
                .foregroundStyle(palette.accent)
                .accessibilityLabel("Pinned")
            case nil:
              EmptyView()
            }
          }
          .font(.meta)
          .foregroundStyle(palette.secondary)
          .lineLimit(1)
        }
      }
      .frame(width: width)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .itemMenu(.album(album))
  }
}

/// Albums as many to a row as fit, two on every iPhone, as the Library,
/// Recently Played and an artist's screen show them.
struct AlbumGrid: View {
  let albums: [Album]
  /// The albums on the device, marked as downloaded.
  var downloaded: Set<String> = []
  /// The line under an album's name, else its artist.
  var subtitle: ((Album) -> String)?

  /// The narrowest tile: two fit in a 320 pt window and on every iPhone,
  /// five beside the sidebar.
  static let minimumTile: CGFloat = 136

  /// The smaller covers of a wide column's single rows, Recently Played on
  /// Home and Search's albums: at least this wide, `smallTileSpacing` apart.
  static let smallTile: CGFloat = 120
  static let smallTileSpacing: CGFloat = 16

  /// The small tiles that fit in one row of a page: six in the column
  /// beside the sidebar, five in a portrait window.
  static func smallTiles(in width: CGFloat) -> Int {
    let room = width - 2 * PageLayout.margin(width)
    return max(1, Int((room + smallTileSpacing) / (smallTile + smallTileSpacing)))
  }

  @Environment(\.contentWidth) private var width

  var body: some View {
    let isWide = PageLayout.isWide(width)
    LazyVGrid(
      columns: [
        GridItem(
          .adaptive(minimum: Self.minimumTile), spacing: isWide ? 18 : 14, alignment: .top)
      ],
      spacing: isWide ? 22 : 18
    ) {
      ForEach(albums) { album in
        AlbumTile(
          album: album, subtitle: subtitle?(album),
          mark: downloaded.contains(album.id) ? .downloaded : nil)
      }
    }
  }
}

/// A wide column's single row of small tiles, as many as fit
/// (`AlbumGrid.smallTiles`); the heading's See all has the rest.
struct TileShelf<Tiles: View>: View {
  /// The tiles, given how many fit.
  @ViewBuilder var tiles: (Int) -> Tiles

  @Environment(\.contentWidth) private var width

  var body: some View {
    let count = AlbumGrid.smallTiles(in: width)
    LazyVGrid(
      columns: Array(
        repeating: GridItem(.flexible(), spacing: AlbumGrid.smallTileSpacing, alignment: .top),
        count: count),
      alignment: .leading
    ) {
      tiles(count)
    }
  }
}

/// Play and Shuffle for a list of songs, on its heading's row: Home's Liked,
/// the Library's liked Songs and Taste's boosted ones. Offline they queue
/// only the songs on this device, which play without the server.
struct SongsButtons: View {
  let collection: SongCollection

  @EnvironmentObject private var scene: SceneModel
  @Environment(\.palette) private var palette

  var body: some View {
    Button {
      start { scene.play($0) }
    } label: {
      Image(systemName: "play.fill")
    }
    .buttonStyle(CircleButtonStyle(size: 32, foreground: palette.accent))
    .accessibilityLabel("Play \(collection.name)")
    Button {
      start { scene.shuffle($0) }
    } label: {
      Image(systemName: "shuffle")
    }
    .buttonStyle(CircleButtonStyle(size: 32, foreground: palette.accent))
    .accessibilityLabel("Shuffle \(collection.name)")
  }

  /// Hands `begin` the songs that play now, read at the tap, or says there
  /// are none.
  private func start(_ begin: (SongCollection) -> Void) {
    var playable = collection
    playable.songs = DownloadStore.playableNow(collection.songs)
    guard !playable.songs.isEmpty else { return scene.show(.notAvailableOffline) }
    begin(playable)
  }
}

/// A playlist with its mosaic cover and its length, for the Library and
/// Search.
struct PlaylistRow<Trailing: View>: View {
  let playlist: Playlist
  @ViewBuilder var trailing: Trailing

  @Environment(\.palette) private var palette

  var body: some View {
    HStack(spacing: 12) {
      CoverArt(albumId: playlist.id, artId: playlist.artId, radius: 7)
        .frame(width: 46, height: 46)
      VStack(alignment: .leading, spacing: 2) {
        Text(playlist.name).font(.rowTitle).foregroundStyle(palette.text)
        PlaylistLine(text: playlist.markedSummary, isSmart: playlist.isSmart)
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      trailing
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
  }
}

/// A line about a playlist. A smart playlist's starts with "Smart", which
/// shows in the accent after the mark.
struct PlaylistLine: View {
  let text: String
  let isSmart: Bool

  @Environment(\.palette) private var palette

  private static let smart = "Smart"

  var body: some View {
    if isSmart, text.hasPrefix(Self.smart) {
      HStack(spacing: 5) {
        Image(systemName: Glyph.smartPlaylist)
          .foregroundStyle(palette.accent)
          .accessibilityHidden(true)
        Text(
          "\(Text(Self.smart).foregroundStyle(palette.accent))\(text.dropFirst(Self.smart.count))")
      }
    } else {
      Text(text)
    }
  }
}

/// The first row of the playlists: asks which kind the new playlist is,
/// which needs the server.
struct NewPlaylistRow: View {
  @ObservedObject private var connectivity = ConnectivityMonitor.shared

  var body: some View {
    Menu {
      NewPlaylistButtons()
    } label: {
      NewItemLabel(title: "New Playlist", subtitle: "Pick the songs, or let rules pick them")
    }
    .buttonStyle(.plain)
    .disabled(!connectivity.canReachServer)
    .opacity(connectivity.canReachServer ? 1 : 0.45)
  }
}

/// The kinds a new playlist can be, as the Library's New Playlist row and
/// the question after the sidebar's action offer them; each opens its
/// editor, or says that it needs the server.
struct NewPlaylistButtons: View {
  @EnvironmentObject private var scene: SceneModel

  var body: some View {
    Button("Playlist", systemImage: Glyph.playlist) { scene.newPlaylist() }
    Button("Smart Playlist", systemImage: Glyph.smartPlaylist) { scene.newSmartPlaylist() }
  }
}

/// A row that starts something new: a plus tile and the title in the
/// accent, with a line under it or something at its end.
struct NewItemLabel<Trailing: View>: View {
  let title: String
  var subtitle: String?
  @ViewBuilder var trailing: Trailing

  @Environment(\.palette) private var palette

  var body: some View {
    HStack(spacing: 12) {
      GlyphTile(systemImage: "plus", radius: 7).frame(width: 46, height: 46)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.rowTitle).foregroundStyle(palette.accent)
        if let subtitle {
          Text(subtitle).font(.rowSubtitle).foregroundStyle(palette.secondary)
        }
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      trailing
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
  }
}

extension NewItemLabel where Trailing == EmptyView {
  init(title: String, subtitle: String? = nil) {
    self.init(title: title, subtitle: subtitle) { EmptyView() }
  }
}

/// Rows on one platter like `Platter`, but made as they scroll into view,
/// for the Library's long lists. A wide column runs them in two columns,
/// left to right, so a sorted list reads on row by row as a grid does
/// (`Platter`'s halves would put its middle at the top). Every row gives
/// its place with `platterRow(_:)`, which draws the hairline over it.
struct LazyPlatter<Content: View>: View {
  /// How many rows there are: a single one spans the platter.
  let count: Int
  @ViewBuilder var content: Content

  @Environment(\.contentWidth) private var width

  var body: some View {
    let columns = count > 1 ? platterColumns(width) : 1
    Group {
      if columns > 1 {
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: columns), spacing: 0
        ) { content }
      } else {
        LazyVStack(spacing: 0) { content }
      }
    }
    .padding(.horizontal, 12)
    .onPlatter()
  }
}

private func platterColumns(_ width: CGFloat) -> Int { PageLayout.isWide(width) ? 2 : 1 }

extension View {
  /// A row's place on a `LazyPlatter`: a hairline over it unless it starts
  /// a column.
  func platterRow(_ index: Int) -> some View {
    modifier(PlatterRow(index: index))
  }

  /// The hairline over a row in a list of rows, unless `shown` is false for
  /// its first.
  func hairlineAbove(_ shown: Bool) -> some View {
    modifier(HairlineAbove(shown: shown))
  }
}

private struct PlatterRow: ViewModifier {
  let index: Int

  @Environment(\.contentWidth) private var width

  func body(content: Content) -> some View {
    content.hairlineAbove(index >= platterColumns(width))
  }
}

private struct HairlineAbove: ViewModifier {
  let shown: Bool

  @Environment(\.palette) private var palette

  func body(content: Content) -> some View {
    content.overlay(alignment: .top) {
      if shown { palette.hairline.frame(height: 1).padding(.leading, 12) }
    }
  }
}

/// A page's scroll view whose content is at least as tall as the room it
/// shows, so a `pagePlaceholder()` in it can take the height left free.
struct PageScrollView<Content: View>: View {
  @ViewBuilder var content: Content

  @State private var height: CGFloat = 0

  var body: some View {
    ScrollView {
      content.frame(minHeight: height, alignment: .top)
    }
    .onGeometryChange(for: CGFloat.self) {
      $0.size.height - $0.safeAreaInsets.top - $0.safeAreaInsets.bottom
    } action: {
      height = $0
    }
  }
}

extension View {
  /// A list's loading, empty or failed state: in a wide column in the middle
  /// of the height a `PageScrollView` leaves under the content above it, on
  /// a phone under that content.
  func pagePlaceholder() -> some View { modifier(PagePlaceholder()) }
}

private struct PagePlaceholder: ViewModifier {
  @Environment(\.contentWidth) private var width

  func body(content: Content) -> some View {
    content.frame(maxHeight: PageLayout.isWide(width) ? .infinity : nil)
  }
}

/// A note under a list, such as the playlists' and the downloads' setting.
struct ListFooter: View {
  let text: String

  @Environment(\.palette) private var palette

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.meta)
      .foregroundStyle(palette.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 8)
      .padding(.top, 12)
  }
}

/// An album's or playlist's screen in a wide column: its header in a column
/// of its own beside the songs, which scroll on their own.
struct HeaderColumns<Header: View, Songs: View>: View {
  @ViewBuilder var header: Header
  @ViewBuilder var songs: Songs

  var body: some View {
    HStack(alignment: .top, spacing: 36) {
      // It scrolls only in a window too short for it.
      ScrollView {
        header.padding(.bottom, 24)
      }
      .scrollBounceBehavior(.basedOnSize)
      .frame(width: PageLayout.headerColumn)
      ScrollView {
        songs.padding(.bottom, 24)
      }
    }
    .pageMargins()
    .padding(.top, 16)
  }
}

extension PageLayout {
  /// The width of a `HeaderColumns` header, which an artist's Play and
  /// Shuffle match in a wide column.
  static let headerColumn: CGFloat = 300
}

/// An album's or playlist's songs: on a platter, or in a wide column bare
/// beside the header, with the platter's hairline between them.
struct TrackList<Rows: View>: View {
  @ViewBuilder var rows: Rows

  @Environment(\.contentWidth) private var width

  var body: some View {
    if PageLayout.isWide(width) {
      Group(subviews: rows) { rows in
        VStack(spacing: 0) {
          ForEach(rows) { row in row.hairlineAbove(row.id != rows.first?.id) }
        }
      }
    } else {
      Platter { rows }
    }
  }
}

/// The top of a `HeaderColumns` header: the cover across the column, then
/// the name.
struct HeaderCover: View {
  let cover: CoverArt
  let title: String

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      cover
        .aspectRatio(1, contentMode: .fit)
        .shadow(color: .black.opacity(0.35), radius: 20, y: 18)
      Text(title).font(.heroTitle)
    }
  }
}

/// A cover blurred behind a screen's header, fading into the background.
/// It reaches up under the navigation bar, which the scroll content starts
/// below.
struct BlurredBackdrop: View {
  let albumId: String
  let height: CGFloat
  var opacity = 0.55

  @Environment(\.palette) private var palette

  private let underBar: CGFloat = 120

  var body: some View {
    CoverArt(albumId: albumId, radius: 0)
      .blur(radius: 40, opaque: true)
      .opacity(opacity)
      .overlay {
        LinearGradient(
          stops: [
            .init(color: .clear, location: 0), .init(color: palette.background, location: 0.92),
          ],
          startPoint: .top, endPoint: .bottom)
      }
      .frame(height: height + underBar)
      .clipped()
      .offset(y: -underBar)
      .allowsHitTesting(false)
  }
}
