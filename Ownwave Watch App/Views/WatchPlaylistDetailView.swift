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

  /// "Smart · 25 songs · 98 min" after the mark for a smart playlist.
  private var meta: String {
    guard current.isSmart else { return current.meta(loaded: loader.songs) }
    if loader.songs.isEmpty { return loader.isListed ? "Smart playlist" : current.markedSummary }
    return "Smart · " + loader.songs.countAndLength
  }

  var body: some View {
    CollectionDetailView(
      collectionId: playlist.id,
      artId: current.artId,
      title: current.name,
      meta: meta,
      songs: loader.songs,
      trackNumber: { index, _ in index + 1 },
      playable: { Album(from: loadedPlaylist) },
      onDownload: { await CollectionDownload.startFromWatch(.playlist(loadedPlaylist)) },
      onRemove: {
        albumViewModel.removeDownload(id: playlist.id, removed: loader.reload)
      },
      smart: current.isSmart
        ? CollectionDetailView.Smart(isListed: loader.isListed, update: update) : nil
    )
    .task(id: loader.reloads) { await loader.load { albumViewModel.loadSongs(of: current) } }
    // Songs that left it were removed from its download.
    .onReceive(DownloadSession.shared.songsRemoved) { id in
      if id == playlist.id { loader.reload() }
    }
    // Saved again elsewhere: the songs that match may differ.
    .onChange(of: [AnyHashable(current.rules), AnyHashable(current.updatedAt)]) {
      loader.reload()
    }
  }

  /// Brings the download to the songs that match now and says how it went.
  private func update() async -> String? {
    switch await PlaylistSync.shared.update(current) {
    case .started: return "Updating"
    case .updated: return "Download updated"
    case .upToDate:
      // The list shown is older than the one the update was given.
      loader.reload()
      return "Already up to date"
    case .unavailable: return .notAvailableOffline
    case .empty: return "No songs match now"
    case .notSaved: return "Could not start the update"
    case .superseded: return nil
    }
  }
}
