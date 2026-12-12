//
//  SearchView.swift
//  Ownwave
//

import SwiftUI

/// Searches the artists, albums, playlists and songs already on the device,
/// so it works offline; the artist, album and playlist lists are refreshed
/// as the Library does. The best match leads as the top result; pinned
/// items come first in their section, marked with a pin. A chip narrows the
/// results to one kind; with no query, the recent ones and shortcuts into
/// the Library show.
struct SearchView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albums: AlbumViewModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var pins: PinStore
  // Redraw the songs' marks when one is liked or rated from its menu.
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width
  @Environment(\.openLibrary) private var openLibrary

  /// The last queries, newest first, one per line.
  @AppStorage("recentSearches") private var storedRecents = ""
  @State private var query = ""
  @FocusState private var isFieldFocused: Bool
  /// The cached song library, nil until it is read.
  @State private var songs: [Song]?
  /// Nil while there is nothing to search.
  @State private var found: Found?
  /// The chip chosen; All while the results hold none of its kind.
  @State private var kind = ResultKind.all
  /// The album Play still fetching its songs; a later one replaces it.
  @State private var albumPlay: Task<Void, Never>?

  @StateObject private var radio = ArtistRadio()

  private static let maxRecents = 8
  /// The songs beside the top result in a wide column, about its height;
  /// the rest follow the other results.
  private static let songsBesideTop = 4
  /// The songs All lists, the ones beside the top result included; the
  /// Songs chip has the rest.
  private static let songsInAll = 10
  /// The Library's lists the empty page leads to.
  private static let shortcuts: [LibraryChip] = [.liked, .downloads, .playlists, .albums]

  /// What a chip narrows the results to.
  private enum ResultKind: String, CaseIterable {
    case all, artists, albums, songs

    var title: String { rawValue.capitalized }
  }

  /// What a search depends on: it runs again when the query or a list
  /// changes. An unchanged list keeps its storage, so comparing it is cheap.
  private struct Input: Equatable {
    let query: String
    let artists: [Artist]
    let albums: [Album]
    let playlists: [Playlist]
    let songs: [Song]?
  }

  /// The results of the query that was searched, which lags the typed one.
  private struct Found {
    let query: String
    let results: LibrarySearch.Results
    let top: MenuTarget?

    /// All, and the chips whose kind has results.
    var kinds: [ResultKind] {
      ResultKind.allCases.filter { kind in
        switch kind {
        case .all: true
        case .artists: !results.artists.isEmpty
        case .albums: !results.albums.isEmpty
        case .songs: !results.songs.isEmpty
        }
      }
    }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 20) {
        if let found {
          results(found)
        } else {
          emptyPage
        }
      }
      .pageMargins()
      .padding(.top, 4)
      .padding(.bottom, 24)
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      VStack(spacing: 12) {
        HStack(spacing: 10) {
          field
          SettingsButton(onlyUnderTopBar: true)
        }
        if let kinds = found?.kinds, kinds.count > 1 {
          ChipBar(options: kinds.map { ($0, $0.title, nil) }, selection: shownKind)
        }
      }
      .pageMargins()
      .padding(.top, 8)
      .padding(.bottom, 12)
      .background(palette.background)
    }
    .scrollDismissesKeyboard(.immediately)
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      #if DEBUG
        applyDebugQuery()
      #endif
      if query.isEmpty { isFieldFocused = true }
    }
    // Command-F, also while the tab is in front.
    .onReceive(scene.requests) { if $0 == .search { isFieldFocused = true } }
    // A new search starts on All; refining one keeps its chip.
    .onChange(of: query) { if $1.isEmpty { kind = .all } }
    .artistRadio(radio)
    .task {
      albums.fetch(.artists)
      albums.fetch(.albums)
      albums.fetch(.playlists)
      // Read on every return, so a library synced meanwhile is searched.
      songs = await SmartPlaybackService.shared.searchableSongs()
    }
    .task(
      id: Input(
        query: query, artists: albums.artists, albums: albums.albums,
        playlists: albums.playlists, songs: songs)
    ) {
      guard let songs else { return }
      // Typing restarts this task; only a query left alone for a moment is
      // searched, so no scan runs for every keystroke.
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      let (query, artists, albumList, playlists) =
        (query, albums.artists, albums.albums, albums.playlists)
      let results = await Task.detached {
        LibrarySearch.search(
          query, artists: artists, albums: albumList, playlists: playlists, songs: songs,
          limits: .phone)
      }.value
      guard !Task.isCancelled else { return }
      found = results.map {
        Found(
          // Trimmed as the search trims it, for the line that quotes it.
          query: query.trimmingCharacters(in: .whitespacesAndNewlines), results: $0,
          top: LibrarySearch.topResult(query, in: $0, isPinned: pins.isPinned))
      }
    }
  }

  /// The design's own field: the accent rim while typing, a clear button
  /// once there is a query.
  private var field: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(palette.secondary)
      TextField(
        "Search", text: $query,
        prompt: Text("Artists, albums, songs").foregroundStyle(palette.secondary)
      )
      .focused($isFieldFocused)
      .submitLabel(.search)
      .autocorrectionDisabled()
      .onSubmit { remember(query) }
      if !query.isEmpty {
        Button {
          query = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain)
        .foregroundStyle(palette.secondary)
        .accessibilityLabel("Clear")
      }
    }
    .padding(.horizontal, 14)
    .frame(minHeight: 46)
    .background(palette.surface, in: Capsule())
    .overlay {
      Capsule()
        .strokeBorder(palette.accent, lineWidth: 1.5)
        .opacity(isFieldFocused ? 1 : 0)
    }
    .contentShape(Capsule())
    .onTapGesture { isFieldFocused = true }
    .animation(.snappy(duration: 0.2), value: isFieldFocused)
  }

  private var recents: [String] {
    storedRecents.split(separator: "\n").map(String.init)
  }

  /// The recent queries, and under them cards into the Library's lists.
  @ViewBuilder private var emptyPage: some View {
    if !recents.isEmpty {
      section("Recent") {
        FlowLayout(spacing: 8) {
          ForEach(recents, id: \.self) { recent in
            Button(recent) { query = recent }.buttonStyle(ChipStyle())
          }
        }
      }
    }
    section("Browse") {
      LazyVGrid(
        columns: Array(
          repeating: GridItem(.flexible(), spacing: 12),
          count: PageLayout.isWide(width) ? Self.shortcuts.count : 2),
        spacing: 12
      ) {
        ForEach(Self.shortcuts) { chip in
          Button {
            openLibrary(chip)
          } label: {
            HStack(spacing: 12) {
              Image(systemName: chip.systemImage)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(palette.accent)
                .frame(width: 26)
              Text(chip.title).font(.rowTitle).foregroundStyle(palette.text)
              Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(height: 60)
            .onPlatter()
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  /// The chip on screen: the chosen one, or All while its kind has no
  /// results.
  private var shownKind: Binding<ResultKind> {
    Binding {
      found?.kinds.contains(kind) == true ? kind : .all
    } set: {
      kind = $0
    }
  }

  /// Keeps `query` at the front of the recent queries.
  private func remember(_ query: String) {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return }
    let others = recents.filter { $0.caseInsensitiveCompare(query) != .orderedSame }
    storedRecents = ([query] + others).prefix(Self.maxRecents).joined(separator: "\n")
  }

  // MARK: - Results

  /// The chip's kind alone, each in its own layout, or everything.
  @ViewBuilder
  private func results(_ found: Found) -> some View {
    let results = found.results
    switch shownKind.wrappedValue {
    case .all: allResults(found)
    case .artists: rows(nil, pinnedFirst(results.artists.map(MenuTarget.artist)))
    case .albums: albumGrid(pinnedFirst(results.albums.map(MenuTarget.album)))
    case .songs: rows(nil, results.songs.map(MenuTarget.searched))
    }
  }

  /// The top result, the albums in one row, the first songs, then the
  /// artists and playlists.
  @ViewBuilder
  private func allResults(_ found: Found) -> some View {
    let results = found.results
    let top = found.top
    let artists = pinnedFirst(
      results.artists.map(MenuTarget.artist).filter { $0.id != top?.id })
    let albumTargets = pinnedFirst(
      results.albums.map(MenuTarget.album).filter { $0.id != top?.id })
    let playlists = pinnedFirst(results.playlists.map(MenuTarget.playlist))
    let allSongs = results.songs.map(MenuTarget.searched).filter { $0.id != top?.id }
    let songs = Array(allSongs.prefix(Self.songsInAll))
    // A wide column puts the first songs beside the top result.
    let isWide = PageLayout.isWide(width)
    let besideTop = isWide && top != nil ? Array(songs.prefix(Self.songsBesideTop)) : []

    if let top {
      if !besideTop.isEmpty {
        Columns(ratio: 0.8, spacing: 24) {
          section("Top result") { tallTopCard(top) }
        } trailing: {
          rows("Songs", besideTop, flows: false)
        }
      } else {
        section("Top result") { topCard(top) }
      }
    } else if results.isEmpty {
      Text("Nothing matches \u{201C}\(found.query)\u{201D}.")
        .font(.rowSubtitle)
        .foregroundStyle(palette.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
    }
    if !albumTargets.isEmpty {
      // One row when wide, a shelf of two and a bit when narrow; See all
      // while there are more.
      let count = isWide ? AlbumGrid.smallTiles(in: width) : 2
      section("Albums", seeAll: albumTargets.count > count ? { kind = .albums } : nil) {
        if isWide {
          TileShelf { ForEach(albumTargets.prefix($0)) { albumTile($0) } }
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
              ForEach(albumTargets) { albumTile($0, width: 120) }
            }
            .pageMargins()
          }
          .pageMargins(outset: true)
        }
      }
    }
    rows(
      besideTop.isEmpty ? "Songs" : "More songs", Array(songs.dropFirst(besideTop.count)),
      seeAll: allSongs.count > songs.count ? { kind = .songs } : nil)
    rows("Artists", artists)
    rows("Playlists", playlists)
  }

  /// The Albums chip: as many to a row as fit, two on an iPhone.
  private func albumGrid(_ targets: [MenuTarget]) -> some View {
    let isWide = PageLayout.isWide(width)
    return LazyVGrid(
      columns: [
        GridItem(
          .adaptive(minimum: isWide ? AlbumGrid.smallTile : AlbumGrid.minimumTile),
          spacing: isWide ? AlbumGrid.smallTileSpacing : 14, alignment: .top)
      ], alignment: .leading,
      spacing: 18
    ) {
      ForEach(targets) { albumTile($0) }
    }
  }

  @ViewBuilder
  private func albumTile(_ target: MenuTarget, width: CGFloat? = nil) -> some View {
    if case .album(let album) = target {
      AlbumTile(album: album, width: width, mark: pins.isPinned(target) ? .pinned : nil)
        .simultaneousGesture(TapGesture().onEnded { remember(query) })
    }
  }

  private func pinnedFirst(_ targets: [MenuTarget]) -> [MenuTarget] {
    LibrarySearch.pinnedFirst(targets, isPinned: pins.isPinned)
  }

  /// A titled part of the results; `seeAll` picks the chip with the rest.
  private func section(
    _ title: String, seeAll: (() -> Void)? = nil, @ViewBuilder content: () -> some View
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
          .font(.rowSubtitle.weight(.semibold))
          .foregroundStyle(palette.secondary)
        Spacer(minLength: 0)
        if let seeAll { Button("See all", action: seeAll).seeAllStyle() }
      }
      .padding(.horizontal, 4)
      content()
    }
  }

  /// Artists, playlists or songs as rows on one platter, in two columns in a
  /// wide column unless they sit in one of its halves; untitled on a chip's
  /// own page.
  @ViewBuilder
  private func rows(
    _ title: String?, _ targets: [MenuTarget], flows: Bool = true, seeAll: (() -> Void)? = nil
  ) -> some View {
    if !targets.isEmpty {
      let platter = Platter(flows: flows) {
        ForEach(targets) { row($0) }
      }
      if let title {
        section(title, seeAll: seeAll) { platter }
      } else {
        platter
      }
    }
  }

  @ViewBuilder
  private func row(_ target: MenuTarget) -> some View {
    switch target {
    case .song(let song, _, _, _):
      // The album tells two versions of one title apart.
      let subtitle = [song.artist, song.albumName].filter { !$0.isEmpty }.joined(separator: " · ")
      SongRow(
        song: song, menu: target, marks: player.marks(of: song), subtitle: subtitle, artSize: 42
      ) {
        play(song)
      } trailing: {
        ItemMenuButton(target: target)
      }
    case .playlist(let playlist):
      opening(target) {
        PlaylistRow(playlist: playlist) { pinMark(target) }
      }
      .itemMenu(target)
    case .artist(let artist):
      opening(target) {
        ItemRow(
          art: .artist(artist), title: target.title, subtitle: target.subtitle, artSize: 42
        ) {
          pinMark(target)
        }
      }
      .itemMenu(target)
    case .album, .radio:
      EmptyView()
    }
  }

  @ViewBuilder
  private func pinMark(_ target: MenuTarget) -> some View {
    if pins.isPinned(target) {
      Image(systemName: "pin.fill")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(palette.accent)
        .padding(.trailing, 4)
        .accessibilityLabel("Pinned")
    }
  }

  /// What a tap on a result does around `label`: a song plays, an album,
  /// artist or playlist opens; the query is remembered on the way.
  @ViewBuilder
  private func opening(_ target: MenuTarget, @ViewBuilder label: () -> some View) -> some View {
    Group {
      switch target {
      case .song(let song, _, _, _):
        Button {
          play(song)
        } label: {
          label()
        }
      case .album(let album):
        NavigationLink(value: Route.album(album), label: label)
      case .artist(let artist):
        NavigationLink(value: Route.artist(artist), label: label)
      case .playlist(let playlist):
        NavigationLink(value: Route.playlist(playlist), label: label)
      case .radio:
        EmptyView()
      }
    }
    .buttonStyle(.plain)
    .simultaneousGesture(TapGesture().onEnded { remember(query) })
  }

  // MARK: - Top result

  /// The best match on its own card: a tap opens it (a song plays), the
  /// round button plays it, or for an artist starts Artist Radio.
  private func topCard(_ target: MenuTarget) -> some View {
    HStack(spacing: 12) {
      opening(target) {
        HStack(spacing: 14) {
          topArt(target)
          VStack(alignment: .leading, spacing: 2) {
            Text(target.title)
              .font(.brand(22, relativeTo: .title2))
              .foregroundStyle(palette.text)
            Text(target.searchSubtitle)
              .font(.rowSubtitle)
              .foregroundStyle(palette.secondary)
          }
          .lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .padding(.leading, 14)
        .contentShape(Rectangle())
      }
      topAction(target)
        .padding(.trailing, 14)
    }
    .onPlatter()
    .itemMenu(target)
  }

  /// The top result beside the songs in a wide column: its art on top, the
  /// name large at the foot beside the round button, as tall as the songs.
  private func tallTopCard(_ target: MenuTarget) -> some View {
    HStack(alignment: .bottom, spacing: 12) {
      opening(target) {
        VStack(alignment: .leading, spacing: 0) {
          topArt(target, side: 72)
          Spacer(minLength: 18)
          VStack(alignment: .leading, spacing: 2) {
            Text(target.title)
              .font(.brand(26, relativeTo: .title))
              .foregroundStyle(palette.text)
            Text(target.searchSubtitle)
              .font(.rowSubtitle)
              .foregroundStyle(palette.secondary)
          }
          .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding([.vertical, .leading], 20)
        .contentShape(Rectangle())
      }
      topAction(target, side: 48)
        .padding([.trailing, .bottom], 20)
    }
    .onPlatter()
    .itemMenu(target)
  }

  private func topArt(_ target: MenuTarget, side: CGFloat = 64) -> some View {
    Group {
      switch target {
      case .song(let song, _, _, _): CoverArt(albumId: song.albumId, radius: 12)
      case .album(let album): CoverArt(albumId: album.id, radius: 12)
      case .artist(let artist): ArtistArt(artist: artist)
      default: GlyphTile.artist
      }
    }
    .frame(width: side, height: side)
    .overlay(alignment: .topTrailing) {
      if pins.isPinned(target) {
        Image(systemName: "pin.fill")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(palette.accent)
          .padding(4)
          .background(palette.surface, in: Circle())
          .offset(x: 4, y: -4)
          .accessibilityLabel("Pinned")
      }
    }
  }

  @ViewBuilder
  private func topAction(_ target: MenuTarget, side: CGFloat = 44) -> some View {
    switch target {
    case .artist(let artist):
      Button {
        startRadio(artist)
      } label: {
        if radio.isLoading {
          ProgressView().tint(palette.ink)
        } else {
          Image(systemName: Glyph.radio)
        }
      }
      .buttonStyle(FillButtonStyle(height: side))
      .frame(width: side)
      .disabled(player.isGeneratingMix)
      .accessibilityLabel("Artist Radio")
    case .album(let album):
      playButton(side: side) { play(album) }
    case .song(let song, _, _, _):
      playButton(side: side) { play(song) }
    case .playlist, .radio:
      EmptyView()
    }
  }

  private func playButton(side: CGFloat, _ action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: "play.fill")
    }
    .buttonStyle(FillButtonStyle(height: side))
    .frame(width: side)
    .accessibilityLabel("Play")
  }

  // MARK: - Playing

  private func play(_ song: Song) {
    remember(query)
    scene.play(SongCollection.search(song))
  }

  /// The album's songs as Play Next would queue them: from the library or
  /// the server, offline from its download. Something started while they
  /// were asked for keeps playing.
  private func play(_ album: Album) {
    remember(query)
    let starts = app.player.userStarts
    albumPlay?.cancel()
    albumPlay = Task {
      var album = album
      album.songs = await MenuTarget.album(album).queueSongs(
        serverReachable: ConnectivityMonitor.shared.canReachServer
      ).songs
      guard !Task.isCancelled, app.player.userStarts == starts else { return }
      guard !album.songs.isEmpty else { return scene.show(.notAvailableOffline) }
      scene.play(album)
    }
  }

  /// Artist Radio as the artist's screen starts it.
  private func startRadio(_ artist: Artist) {
    remember(query)
    radio.start(artist, in: scene)
  }

  #if DEBUG
    /// Simulator verification only: FLO_DEBUG_SEARCH=<query> types a query,
    /// as on the watch; FLO_DEBUG_SEARCH_CHIP=artists|albums|songs picks a
    /// chip.
    private func applyDebugQuery() {
      let environment = ProcessInfo.processInfo.environment
      if let chip = environment["FLO_DEBUG_SEARCH_CHIP"].flatMap({ ResultKind(rawValue: $0) }) {
        kind = chip
      }
      guard query.isEmpty, let debugQuery = environment["FLO_DEBUG_SEARCH"] else { return }
      query = debugQuery
    }
  #endif
}

/// Lays its views out in rows, wrapping to the next row when one is full,
/// as the recent queries are.
private struct FlowLayout: Layout {
  var spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(subviews, width: proposal.width ?? .infinity).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let frames = arrange(subviews, width: bounds.width).frames
    for (subview, frame) in zip(subviews, frames) {
      subview.place(
        at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
        proposal: ProposedViewSize(frame.size))
    }
  }

  private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
    var frames: [CGRect] = []
    var origin = CGPoint.zero
    var rowHeight: CGFloat = 0
    var usedWidth: CGFloat = 0
    for subview in subviews {
      let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
      if origin.x > 0, origin.x + size.width > width {
        origin = CGPoint(x: 0, y: origin.y + rowHeight + spacing)
        rowHeight = 0
      }
      frames.append(CGRect(origin: origin, size: size))
      usedWidth = max(usedWidth, origin.x + size.width)
      origin.x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return (frames, CGSize(width: usedWidth, height: origin.y + rowHeight))
  }
}
