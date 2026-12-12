//
//  LibraryView.swift
//  Ownwave
//

import SwiftUI

/// The Library's lists, one chip each.
enum LibraryChip: String, CaseIterable, Identifiable {
  case albums, artists, playlists, radios, liked, downloads

  var id: Self { self }
  var title: String { rawValue.capitalized }

  /// Its tab in the sidebar.
  var systemImage: String {
    switch self {
    case .albums: Glyph.album
    case .artists: Glyph.artist
    case .playlists: Glyph.playlist
    case .radios: Glyph.radio
    case .liked: "heart"
    case .downloads: "arrow.down.circle"
    }
  }
}

/// How the Library shows its albums, kept as their order is.
enum AlbumLayout: String {
  case grid, list

  static let storageKey = "albumLayout"
}

struct LibraryView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  // Liked follows the heart of the song playing.
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloadSession: DownloadSession
  @ObservedObject private var stars = StarStore.shared
  // The liked songs' marks follow a rating set from a menu.
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.tabBarPlacement) private var barPlacement

  @ObservedObject private var radios = AppModel.shared.radios
  // Kept by the tabs, so Home can open a chip.
  @Binding var chip: LibraryChip
  /// One list as a tab of the sidebar's Library section: named after its
  /// chip. The chips, which there select the other lists' tabs, show while
  /// the sidebar does not: the bar at the top has one entry for all six.
  var isSection = false
  @State private var cachedSongs: [Song] = []
  /// Songs on the device per downloaded album, counted when Downloads shows
  /// and when the list or an album changes.
  @State private var songCounts: [String: Int] = [:]
  /// The downloads folder, measured as Settings measures it.
  @State private var downloadsBytes: Int64 = 0
  @AppStorage(AlbumOrder.storageKey) private var albumOrder = AlbumOrder.initial
  @AppStorage(AlbumLayout.storageKey) private var albumLayout = AlbumLayout.grid
  @AppStorage(ArtistOrder.storageKey) private var artistOrder = ArtistOrder.initial
  @AppStorage(PlaylistOrder.storageKey) private var playlistOrder = PlaylistOrder.initial
  @AppStorage(ArtistFilter.storageKey) private var artistFilter = ArtistFilter.albumArtists
  // The last sorts, so a redraw sorts again only when a list or order changed.
  @State private var albumSort = SortMemo<AlbumOrder>()
  @State private var playlistSort = SortMemo<PlaylistOrder>()
  // The artists shown, and under their letters: filtered, sorted and grouped
  // again only when the list, the order or the filter changed.
  @State private var artistsShown = Memo<ArtistsShown, [Artist]>()
  @State private var artistGroups = Memo<[Artist], [ArtistSection]>()

  private struct ArtistsShown: Equatable {
    let artists: [Artist]
    let order: ArtistOrder
    let filter: ArtistFilter
  }

  var body: some View {
    PageScrollView {
      VStack(spacing: 16) {
        HStack {
          PageTitle(isSection ? chip.title : "Library")
          SettingsButton(onlyUnderTopBar: true)
        }
        if !isSection || barPlacement != .sidebar {
          ChipBar(
            options: LibraryChip.allCases.map {
              ($0, $0.title, $0 == .liked ? ("heart.fill", Color.liked) : nil)
            },
            selection: $chip)
        }
        content
      }
      .pageMargins()
      .padding(.top, 8)
      .padding(.bottom, 24)
    }
    .toolbar(.hidden, for: .navigationBar)
    .refreshable { await refresh() }
    .task(id: chip) { load() }
    #if DEBUG
      .debugOpensCached(cachedSongs) { CachedSongsView(songs: $0) }
    #endif
    // An album being downloaded shows up with its first song, in Downloads
    // and as a mark in the grid; a playlist's count follows its update.
    // The view model reads the list again on removals itself.
    .onReceive(downloadSession.downloadFinished.merge(with: downloadSession.songsRemoved)) { id in
      guard chip == .downloads || chip == .albums || chip == .liked else { return }
      if !albumViewModel.downloadedAlbums.contains(where: { $0.id == id }) {
        albumViewModel.fetchDownloadedAlbums()
      } else if chip == .downloads {
        songCounts[id] = DownloadStore.storedMediaFileIds(collectionId: id).count
      }
      if chip == .downloads { measureDownloads() }
    }
    .onChange(of: albumViewModel.downloadedAlbums) {
      guard chip == .downloads else { return }
      songCounts = DownloadStore.downloadedSongCounts()
      measureDownloads()
    }
  }

  @ViewBuilder private var content: some View {
    switch chip {
    case .albums:
      listed(
        albumViewModel.state(.albums), isEmpty: albumViewModel.albums.isEmpty,
        empty: AlbumViewModel.Library.albums.emptyText
      ) {
        HStack(spacing: 14) {
          ListHeader(
            count: counted(albumViewModel.albums.count, "album"),
            orders: AlbumOrder.allCases.map { ($0, $0.label) }, order: $albumOrder)
          albumLayoutButton
        }
        let downloaded = Set(albumViewModel.downloadedAlbums.map(\.id))
        switch albumLayout {
        case .grid: AlbumGrid(albums: sortedAlbums, downloaded: downloaded)
        case .list: albumRows(sortedAlbums, downloaded: downloaded)
        }
      }
    case .artists:
      listed(
        albumViewModel.state(.artists), isEmpty: albumViewModel.artists.isEmpty,
        empty: AlbumViewModel.Library.artists.emptyText
      ) {
        let artists = shownArtists
        ListHeader(
          count: counted(artists.count, artistFilter == .all ? "artist" : "album artist"),
          orders: ArtistOrder.allCases.map { ($0, $0.label) }, order: $artistOrder,
          filters: ArtistFilter.allCases.map { ($0, $0.label) }, filter: $artistFilter)
        if artistOrder == .name, artists.count > Self.lettersAbove {
          LazyVStack(spacing: 16) {
            ForEach(artistGroups.value(for: artists, make: artistSections)) { section in
              VStack(spacing: 8) {
                SectionTitle(section.letter)
                artistRows(section.artists, trailing: Chevron())
              }
            }
          }
        } else {
          artistRows(artists, trailing: Chevron())
        }
      }
    case .playlists:
      // New Playlist heads the list, also while it has no playlists.
      let playlists = sortedPlaylists
      if !playlists.isEmpty {
        ListHeader(
          count: counted(playlists.count, "playlist"),
          orders: PlaylistOrder.allCases.map { ($0, $0.label) }, order: $playlistOrder)
      }
      LazyPlatter(count: playlists.count + 1) {
        NewPlaylistRow().platterRow(0)
        ForEach(Array(playlists.enumerated()), id: \.element.id) { index, playlist in
          NavigationLink(value: Route.playlist(playlist)) {
            PlaylistRow(playlist: playlist) { Chevron() }
          }
          .buttonStyle(.plain)
          .itemMenu(.playlist(playlist))
          .platterRow(index + 1)
        }
      }
      if playlists.isEmpty {
        placeholder(
          albumViewModel.state(.playlists), empty: AlbumViewModel.Library.playlists.emptyText)
      }
      ListFooter(
        "Playlists are kept on your server.\n"
          + "Make and change them here or in Navidrome.")
    case .radios:
      listed(
        radios.state, isEmpty: radios.radios.isEmpty, empty: RadiosViewModel.emptyText
      ) {
        ListHeader(count: counted(radios.radios.count, "station"))
        LazyPlatter(count: radios.radios.count) {
          ForEach(Array(radios.radios.enumerated()), id: \.element.id) { index, radio in
            Button {
              scene.play(radio)
            } label: {
              ItemRow(
                art: .glyph(.radio), title: radio.name, subtitle: .internetRadio, artSize: 46)
            }
            .buttonStyle(.plain)
            .itemMenu(.radio(radio))
            .platterRow(index)
          }
        }
      }
    case .liked:
      liked
    case .downloads:
      downloads
    }
  }

  /// Shows the other layout.
  private var albumLayoutButton: some View {
    let next: AlbumLayout = albumLayout == .grid ? .list : .grid
    return Button {
      albumLayout = next
    } label: {
      Image(systemName: next == .list ? "list.bullet" : "square.grid.2x2")
    }
    .font(.rowSubtitle.weight(.medium))
    .foregroundStyle(palette.accent)
    .padding(.trailing, 4)
    .accessibilityLabel(next == .list ? "Show as List" : "Show as Grid")
  }

  /// Albums as rows with the facts and mark of their tile, made as they
  /// scroll into view.
  private func albumRows(_ albums: [Album], downloaded: Set<String>) -> some View {
    LazyPlatter(count: albums.count) {
      ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
        NavigationLink(value: Route.album(album)) {
          ItemRow(art: .cover(albumId: album.id), title: album.name, artSize: 46) {
            AlbumLine(
              text: album.albumArtist, mark: downloaded.contains(album.id) ? .downloaded : nil)
          } trailing: {
            Chevron()
          }
        }
        .buttonStyle(.plain)
        .itemMenu(.album(album))
        .platterRow(index)
      }
    }
  }

  private var sortedAlbums: [Album] { albumSort.sorted(albumViewModel.albums, by: albumOrder) }

  private var shownArtists: [Artist] {
    artistsShown.value(
      for: ArtistsShown(artists: albumViewModel.artists, order: artistOrder, filter: artistFilter)
    ) { $0.order.sorted($0.filter.filtered($0.artists)) }
  }

  private var sortedPlaylists: [Playlist] {
    playlistSort.sorted(albumViewModel.playlists, by: playlistOrder)
  }

  /// Above this many artists an A–Z list runs under letter headings.
  private static let lettersAbove = 30

  /// Artists on one platter, made as they scroll into view.
  private func artistRows(_ artists: [Artist], trailing: some View) -> some View {
    LazyPlatter(count: artists.count) {
      ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
        NavigationLink(value: Route.artist(artist)) {
          ItemRow(
            art: .artist(artist), title: artist.name,
            subtitle: counted(artist.albumCount, "album"), artSize: 46
          ) {
            trailing
          }
        }
        .buttonStyle(.plain)
        .itemMenu(.artist(artist))
        .platterRow(index)
      }
    }
  }

  /// Liked songs, then liked albums and artists out of the library lists,
  /// StarStore's edits over their listed stars, as on the watch.
  @ViewBuilder private var liked: some View {
    let songs = app.likedSongs
    let albums = app.likedAlbums
    let artists = app.likedArtists
    let states = [AlbumViewModel.Library.starredSongs, .albums, .artists].map(albumViewModel.state)
    listed(
      ListState(
        isLoading: states.contains(where: \.isLoading), failed: states.contains(where: \.failed)),
      isEmpty: songs.isEmpty && albums.isEmpty && artists.isEmpty, empty: "Nothing liked yet"
    ) {
      ListHeader(
        count: [(songs.count, "song"), (albums.count, "album"), (artists.count, "artist")]
          .filter { $0.0 > 0 }.map { counted($0.0, $0.1) }.joined(separator: " · "))
      VStack(spacing: 26) {
        if !songs.isEmpty {
          VStack(spacing: 12) {
            SectionTitle("Songs", spacing: 10) {
              SongsButtons(collection: .liked(songs))
            }
            LazyPlatter(count: songs.count) {
              ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                let menu = MenuTarget.song(
                  song, context: SongCollection.Name.liked, isFromPlaylist: false)
                SongRow(song: song, menu: menu, marks: player.marks(of: song), artSize: 46) {
                  scene.play(SongCollection.liked(songs), startingAt: index)
                } trailing: {
                  EmptyView()
                }
                .platterRow(index)
              }
            }
          }
        }
        if !albums.isEmpty {
          VStack(spacing: 12) {
            SectionTitle("Albums")
            AlbumGrid(albums: albums, downloaded: Set(albumViewModel.downloadedAlbums.map(\.id)))
          }
        }
        if !artists.isEmpty {
          VStack(spacing: 12) {
            SectionTitle("Artists")
            artistRows(artists, trailing: heart)
          }
        }
      }
    }
  }

  private var heart: some View {
    Image(systemName: "heart.fill").foregroundStyle(Color.liked)
  }

  /// The stream cache, then the downloaded albums and playlists with their
  /// progress, as the watch's Downloads.
  @ViewBuilder private var downloads: some View {
    let albums = albumViewModel.downloadedAlbums
    if albums.isEmpty && cachedSongs.isEmpty {
      StateView(
        kind: .empty("Download an album or playlist to play it without a connection."),
        systemImage: chip.systemImage
      )
      .pagePlaceholder()
    } else {
      let playlistCount = albums.filter(\.isPlaylist).count
      ListHeader(
        count: ([(albums.count - playlistCount, "album"), (playlistCount, "playlist")]
          .filter { $0.0 > 0 }.map { counted($0.0, $0.1) } + [downloadsBytes.fileSize])
          .joined(separator: " · "))
      let cachedRows = cachedSongs.isEmpty ? 0 : 1
      LazyPlatter(count: cachedRows + albums.count) {
        if !cachedSongs.isEmpty {
          NavigationLink {
            CachedSongsView(songs: cachedSongs)
          } label: {
            ItemRow(
              art: .glyph(.playlist), title: "Cached", subtitle: counted(cachedSongs.count, "song"),
              artSize: 46
            ) {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.downloaded)
            }
          }
          .buttonStyle(.plain)
        }
        ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
          DownloadRow(
            album: album, playlist: albumViewModel.playlist(ofDownload: album),
            songCount: songCounts[album.id, default: 0]
          )
          .platterRow(cachedRows + index)
        }
      }
      // The setting, not the files: earlier downloads keep their bitrate.
      ListFooter("Downloads \(TranscodingSettings.phrase(UserDefaultsManager.downloadBitRate)).")
    }
  }

  /// The rows, or while there are none the list's loading, failed or empty
  /// state.
  @ViewBuilder private func listed(
    _ state: ListState, isEmpty: Bool, empty: String,
    @ViewBuilder rows: () -> some View
  ) -> some View {
    if !isEmpty {
      rows()
    } else {
      placeholder(state, empty: empty)
    }
  }

  /// An empty list's loading, failed or empty state.
  private func placeholder(_ state: ListState, empty: String) -> some View {
    StateView(state: state, empty: empty, systemImage: chip.systemImage) {
      Task { await refresh() }
    }
    .pagePlaceholder()
  }

  /// Shows the chip's list from the cache at once and reloads it unless it
  /// was loaded a moment ago.
  private func load() {
    switch chip {
    case .albums:
      albumViewModel.fetch(.albums)
      albumViewModel.fetchDownloadedAlbums()
    case .artists: albumViewModel.fetch(.artists)
    case .playlists: albumViewModel.fetch(.playlists)
    case .radios: radios.fetchAllRadios()
    case .liked:
      albumViewModel.fetchDownloadedAlbums()
      // The listed stars may predate a like made since.
      albumViewModel.fetch(.starredSongs)
      albumViewModel.fetch(.albums)
      albumViewModel.fetch(.artists)
    case .downloads:
      albumViewModel.fetchDownloadedAlbums()
      // A downloaded playlist the list knows opens as a playlist.
      albumViewModel.fetch(.playlists)
      songCounts = DownloadStore.downloadedSongCounts()
      cachedSongs = StreamCacheManager.shared.getCachedSongs()
      measureDownloads()
    }
  }

  private func measureDownloads() {
    Task { downloadsBytes = await LocalFileManager.shared.downloadsBytes() }
  }

  private func refresh() async {
    switch chip {
    case .albums: await albumViewModel.refresh(.albums)
    case .artists: await albumViewModel.refresh(.artists)
    case .playlists: await albumViewModel.refresh(.playlists)
    case .radios: await radios.refresh()
    case .liked:
      async let songs: Void = albumViewModel.refresh(.starredSongs)
      async let albums: Void = albumViewModel.refresh(.albums)
      async let artists: Void = albumViewModel.refresh(.artists)
      _ = await (songs, albums, artists)
    case .downloads: load()
    }
  }
}

/// A downloaded album: its songs when done, the progress while
/// it downloads, and a failure a tap retries or removes.
private struct DownloadRow: View {
  let album: Album
  /// The playlist a downloaded playlist is, when the playlists list knows
  /// it: its screen offers the Update, and a retry takes the playlist's way.
  let playlist: Playlist?
  let songCount: Int

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloads: DownloadSession
  @Environment(\.palette) private var palette

  private var status: DownloadSession.Status { downloads.status(collectionId: album.id) }
  private var failed: Bool { status == .failed }

  var body: some View {
    Group {
      // A failed download retries in place, a known playlist as a playlist,
      // or goes, as from its screen.
      if failed {
        Menu {
          Button("Retry Download", systemImage: "arrow.clockwise") {
            if let playlist { scene.download(playlist) } else { scene.download(album) }
          }
          Button("Remove Download", systemImage: "trash", role: .destructive) {
            albumViewModel.removeDownload(id: album.id)
          }
        } label: {
          row
        }
      } else if let playlist {
        NavigationLink(value: Route.playlist(playlist)) { row }
      } else {
        NavigationLink(value: Route.album(album)) { row }
      }
    }
    .buttonStyle(.plain)
    .itemMenu(playlist.map(MenuTarget.playlist) ?? .album(albumViewModel.asListed(album)))
  }

  private var row: some View {
    let status = self.status
    return ItemRow(art: .cover(albumId: album.id), title: album.name, artSize: 46) {
      switch status {
      case .failed:
        Text("Failed · tap to retry or remove").foregroundStyle(Color.destructive)
      case .downloading(let percent):
        Text(String.downloading(percent: percent))
      case .idle:
        Text(counted(songCount, "song"))
      }
      if case .downloading(let percent) = status {
        ProgressView(value: Double(percent), total: 100)
          .tint(palette.accent)
          .padding(.top, 5)
      }
    } trailing: {
      Group {
        switch status {
        case .failed:
          Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Color.destructive)
        case .idle:
          Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.downloaded)
        case .downloading:
          EmptyView()
        }
      }
      .font(.system(size: 20))
    }
  }
}

/// The songs in the stream cache, most recently played first.
private struct CachedSongsView: View {
  let songs: [Song]

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  // Redraw the songs' marks when one is liked or rated from its menu.
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.palette) private var palette

  var body: some View {
    ScrollView {
      // The cache can hold hundreds of songs: rows are made as they show.
      LazyPlatter(count: songs.count) {
        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
          let menu = MenuTarget.song(
            song, context: SongCollection.Name.cached, isFromPlaylist: false)
          SongRow(song: song, menu: menu, marks: player.marks(of: song)) {
            scene.play(SongCollection.cached(songs), startingAt: index)
          } trailing: {
            ItemMenuButton(target: menu)
          }
          .platterRow(index)
        }
      }
      .pageMargins()
      .padding(.vertical, 16)
    }
    .containerBackground(palette.background, for: .navigation)
    .navigationTitle("Cached")
    .navigationBarTitleDisplayMode(.inline)
  }
}
