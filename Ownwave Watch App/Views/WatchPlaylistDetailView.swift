//
//  WatchPlaylistDetailView.swift
//  Ownwave Watch App
//

import SwiftUI

struct WatchPlaylistDetailView: View {
  @EnvironmentObject var albumViewModel: AlbumViewModel

  let playlist: Playlist

  @StateObject private var loader = CollectionSongs()

  /// The playlist as the library lists it now, so a rename or new rules
  /// show without leaving the screen.
  private var current: Playlist {
    albumViewModel.playlists.first { $0.id == playlist.id } ?? playlist
  }

  /// The playlist with the songs shown, as the player and downloads take it.
  private var loadedPlaylist: Playlist {
    var loaded = current
    loaded.songs = loader.songs
    return loaded
  }

  var body: some View {
    CollectionDetailView(
      collectionId: playlist.id,
      artId: current.artId,
      title: current.name,
      meta: current.meta(loaded: loader.songs, isListed: loader.isListed),
      songs: loader.songs,
      trackNumber: { index, _ in index + 1 },
      playable: { Album(from: loadedPlaylist) },
      onDownload: { await CollectionDownload.startFromWatch(.playlist(loadedPlaylist)) },
      onRemove: {
        albumViewModel.removeDownload(id: playlist.id, removed: loader.reload)
      },
      playlist: CollectionDetailView.PlaylistParts(
        isSmart: current.isSmart, isListed: loader.isListed, update: update)
    )
    .task(id: loader.reloads) { await loader.load { albumViewModel.loadSongs(of: current) } }
    // Songs that left it were removed from its download.
    .onReceive(DownloadSession.shared.songsRemoved) { id in
      if id == playlist.id { loader.reload() }
    }
    // Changed elsewhere while the watch was away: only while this screen is
    // open, and each at most once per freshness interval.
    .onReceive(NotificationCenter.default.publisher(for: AppPlatform.didBecomeActive)) { _ in
      guard ConnectivityMonitor.shared.canReachServer else { return }
      albumViewModel.fetch(.playlists)
      loader.refreshIfStale()
    }
    // Saved again elsewhere: its songs may differ. A smart playlist's date
    // says nothing, the server stamps it at each build.
    .onChange(of: current.rules) { loader.refresh() }
    .onChange(of: current.isSmart ? "" : current.updatedAt) { loader.refresh() }
  }

  /// Brings the download to the songs the playlist has now and says how it
  /// went.
  private func update() async -> String? {
    let outcome = await PlaylistSync.shared.update(current)
    // The list shown is older than the one the update was given.
    if outcome == .upToDate { loader.refresh() }
    return outcome.message
  }
}
