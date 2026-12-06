//
//  WatchHomeView.swift
//  Ownwave Watch App
//

import SwiftUI

struct WatchHomeView: View {
  @EnvironmentObject var playerViewModel: PlayerViewModel
  @EnvironmentObject var albumViewModel: AlbumViewModel
  @EnvironmentObject private var pinStore: PinStore
  @ObservedObject private var queueSync = PlayQueueSync.shared

  @Environment(\.showPlayer) private var showPlayer
  @Environment(\.selectPlayerPage) private var selectPlayerPage
  @State private var openedAlbum: Album?
  @State private var openedArtist: Artist?
  @State private var openedPlaylist: Playlist?
  @State private var openedScreen: LibraryScreen?
  @State private var menu: MenuTarget?
  @State private var toast: Toast.Message?

  @EnvironmentObject private var radios: RadiosViewModel
  // The lists pins are looked up in, loaded or cached, read again on every
  // return so a pin made elsewhere shows up.
  @State private var albums: [Album] = []
  @State private var artists: [Artist] = []
  @State private var playlists: [Playlist] = []

  /// Ids of Home's sections, kept across redesigns: screenshots scroll to
  /// them (FLO_DEBUG_HOME_SCROLL).
  enum Anchor: String {
    case card, pinned, recent, library, settings
  }

  private var pinned: [MenuTarget] {
    pinStore.targets(albums: albums, artists: artists, playlists: playlists, radios: radios.radios)
  }

  var body: some View {
    List {
      if CoreDataManager.shared.isUsingVolatileStore {
        StorageWarningRow()
      }

      card
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        .id(Anchor.card)

      let pinned = pinned
      if !pinned.isEmpty {
        Section {
          ForEach(Array(pinned.enumerated()), id: \.element.id) { index, target in
            pinRow(target)
              .joinedRow(RowPosition(index: index, count: pinned.count))
          }
        } header: {
          SectionHeader("Pinned").id(Anchor.pinned)
        }
      }

      let recent = albumViewModel.recentAlbums
      if !recent.isEmpty {
        Section {
          ForEach(Array(recent.enumerated()), id: \.element.id) { index, album in
            CoverRow(
              tile: .cover(albumId: album.id), title: album.name, subtitle: album.albumArtist,
              tileSize: WatchLayout.smallThumbnail
            )
            .holdable(onTap: { openedAlbum = album }, onHold: { menu = .album(album) })
            .joinedRow(RowPosition(index: index, count: recent.count))
          }
        } header: {
          SectionHeader("Recently Played").id(Anchor.recent)
        }
      }

      Section {
        library
          .listRowBackground(Color.clear)
          .listRowInsets(EdgeInsets())
          .id(Anchor.settings)
      } header: {
        SectionHeader("Library").id(Anchor.library)
      }
    }
    // Joined rows: the default style shrinks the rows at the screen's edges
    // and splits their platter.
    .listStyle(.plain)
    // As low as their content; at 0 watchOS skips a section's edge rows.
    .environment(\.defaultMinListRowHeight, 1)
    .scrollContentBackground(.hidden)
    .background(alignment: .top) {
      // Fixed behind the list like the mockup: rows scroll over the cover.
      if playerViewModel.nowPlaying != nil {
        CoverBackdrop(
          albumId: playerViewModel.nowPlayingAlbumId,
          url: playerViewModel.coverArt, height: 190)
      }
    }
    .navigationDestination(item: $openedAlbum) { WatchAlbumDetailView(album: $0) }
    .navigationDestination(item: $openedArtist) { WatchArtistDetailView(artist: $0) }
    .navigationDestination(item: $openedPlaylist) { WatchPlaylistDetailView(playlist: $0) }
    .navigationDestination(item: $openedScreen) { $0.view }
    .itemMenu($menu, openedAlbum: $openedAlbum, openedArtist: $openedArtist)
    .navigationTitle("")
    // Runs again on every return to Home, so a song just heard shows up, and
    // after a login fills the artist cache Siri and Shortcuts read. Again as
    // the lists arrive: right after signing in there is no cache to read.
    .task(
      id: [
        albumViewModel.albums.isEmpty, albumViewModel.artists.isEmpty,
        albumViewModel.playlists.isEmpty,
      ]
    ) {
      guard let lists = await albumViewModel.loadHomeLists() else { return }
      (albums, artists, playlists) = lists
      // Stations have no cache; asked once while one is pinned.
      if !pinStore.pinned(.radio).isEmpty, radios.radios.isEmpty,
        ConnectivityMonitor.shared.canReachServer
      {
        radios.fetchAllRadios()
      }
    }
    // A playlist renamed, given other rules or counted again while Home shows.
    .onChange(of: albumViewModel.playlists) { _, loaded in playlists = loaded }
    .toolbar {
      ToolbarItem(placement: .topBarLeading) {
        Wordmark()
      }
    }
    .toast($toast)
    #if DEBUG
      .task { await runDebugFetchAlbums() }
      .modifier(DebugScroll(variable: "FLO_DEBUG_HOME_SCROLL", anchor: Anchor.init(rawValue:)))
    #endif
  }

  /// A queue another device saved and the playing song, if any, over Play
  /// Something, on one platter.
  private var card: some View {
    VStack(spacing: 0) {
      if let offer = queueSync.offer {
        continueRow(offer)
        RowHairline(inset: 0)
      }
      if playerViewModel.nowPlaying != nil {
        NowPlayingIndicator()
          .holdable(onTap: { selectPlayerPage() }, onHold: nil)
      }
      playSomething
    }
    .background(Dusk.surface)
    .clipShape(RoundedRectangle(cornerRadius: WatchLayout.platterRadius, style: .continuous))
  }

  /// The whole strip plays; its round mark says so. One tap target, so a
  /// tap never starts two mixes.
  private var playSomething: some View {
    HStack(spacing: WatchLayout.tileSpacing) {
      Image(systemName: "sparkles")
        .font(.system(size: 20))
        .foregroundStyle(Dusk.fill)
      VStack(alignment: .leading, spacing: 1) {
        Text(playerViewModel.isGeneratingMix ? "Building mix…" : "Play Something")
          .font(.song)
          .lineLimit(1)
          // Whole on 41 and 42 mm too.
          .minimumScaleFactor(0.7)
        Text("From your whole taste")
          .font(.meta)
          .foregroundStyle(Dusk.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      Image(systemName: "play.fill")
        .roundGlyph()
    }
    .padding(.leading, 12)
    .padding(.trailing, 10)
    .padding(.vertical, 10)
    .holdable(onTap: playSomethingNow, onHold: nil)
    .opacity(playerViewModel.isGeneratingMix ? 0.6 : 1)
    .disabled(playerViewModel.isGeneratingMix)
  }

  /// The song another device saved its queue at: a tap continues the queue
  /// here, the round button over the row's end, outside its tap, turns it
  /// down. The label has the whole width, so it stays whole on 42 mm.
  private func continueRow(_ offer: PlayQueueSync.Offer) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      CapsLabel("Continue from \(offer.device)", tint: Dusk.fill)
      HStack(spacing: WatchLayout.tileSpacing) {
        CoverTile.cover(albumId: offer.song.albumId).view(size: WatchLayout.smallThumbnail)
        VStack(alignment: .leading, spacing: 1) {
          Text(offer.song.title)
            .font(.song)
          Text(offer.queue.position.minuteSecond)
            .font(.meta)
            .foregroundStyle(Dusk.secondary)
        }
        .lineLimit(1)
      }
      // Clear of the round button.
      .padding(.trailing, WatchLayout.roundButton + 4)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 12)
    .padding(.trailing, 10)
    .padding(.vertical, 10)
    .holdable(onTap: { adopt(offer) }, onHold: nil)
    .overlay(alignment: .bottomTrailing) {
      Button {
        queueSync.dismiss(offer)
      } label: {
        Image(systemName: "xmark")
      }
      .buttonStyle(RoundButtonStyle(tint: Dusk.secondary))
      .accessibilityLabel("Dismiss")
      .padding(.trailing, 10)
      .padding(.bottom, 10)
    }
  }

  /// Continues the other device's queue here, or says why its song cannot
  /// play now.
  private func adopt(_ offer: PlayQueueSync.Offer) {
    switch queueSync.adopt(offer) {
    case .playing: showPlayer()
    case .unplayable(let reason): toast = Toast.Message(text: reason)
    case .dropped: break
    }
  }

  private func playSomethingNow() {
    guard !playerViewModel.isGeneratingMix else { return }
    Task { if await playerViewModel.playSomething() { showPlayer() } }
  }

  /// Albums, artists and playlists open, a station plays; a hold opens the
  /// menu.
  private func pinRow(_ target: MenuTarget) -> some View {
    CoverRow(
      tile: CoverTile(target), title: target.title, subtitle: target.rowSubtitle,
      mark: target.rowMark, tileSize: WatchLayout.smallThumbnail
    )
    .holdable(
      onTap: {
        switch target {
        case .album(let album): openedAlbum = album
        case .artist(let artist): openedArtist = artist
        case .playlist(let playlist): openedPlaylist = playlist
        case .radio(let radio): if playerViewModel.playRadioItem(radio: radio) { showPlayer() }
        case .song: break
        }
      },
      onHold: { menu = target })
  }

  /// Two tiles a row, in one clear list row. Buttons, not navigation links:
  /// a list draws a link in a row as the row itself, without the tile style.
  private var library: some View {
    LazyVGrid(
      columns: Array(repeating: GridItem(spacing: WatchLayout.listRowGap), count: 2),
      spacing: WatchLayout.listRowGap
    ) {
      ForEach(LibraryScreen.allCases, id: \.self) { screen in
        Button {
          openedScreen = screen
        } label: {
          Label(screen.title, systemImage: screen.systemImage)
        }
        .buttonStyle(TileButtonStyle(tint: screen.tint))
      }
    }
  }
}

/// The screens Home's library grid opens.
private enum LibraryScreen: CaseIterable {
  case search, liked, artists, albums, playlists, radios, downloads, settings

  var title: String {
    switch self {
    case .search: "Search"
    case .liked: "Liked"
    case .artists: "Artists"
    case .albums: "Albums"
    case .playlists: "Playlists"
    case .radios: "Radios"
    case .downloads: "Downloads"
    case .settings: "Settings"
    }
  }

  var systemImage: String {
    switch self {
    case .search: "magnifyingglass"
    case .liked: "heart.fill"
    case .artists: Glyph.artist
    case .albums: Glyph.album
    case .playlists: Glyph.playlist
    case .radios: Glyph.radio
    case .downloads: "arrow.down.circle"
    case .settings: "gear"
    }
  }

  var tint: Color {
    switch self {
    case .liked: .liked
    case .settings: Dusk.secondary
    default: Dusk.fill
    }
  }

  @ViewBuilder var view: some View {
    switch self {
    case .search: WatchSearchView()
    case .liked: WatchLikedView()
    case .artists: WatchArtistsListView()
    case .albums: WatchAlbumsListView()
    case .playlists: WatchPlaylistsListView()
    case .radios: WatchRadiosView()
    case .downloads: WatchDownloadsView()
    case .settings: WatchSettingsView()
    }
  }
}
