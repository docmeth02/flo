//
//  WatchStarredSongsView.swift
//  Ownwave Watch App
//

import SwiftUI

/// Liked Songs, the list behind the first row of Liked.
struct WatchStarredSongsView: View {
  @EnvironmentObject var albumViewModel: AlbumViewModel
  @EnvironmentObject var playerViewModel: PlayerViewModel
  // Redraws the lists when an item is unliked.
  @ObservedObject private var starStore = StarStore.shared

  @Environment(\.showPlayer) private var showPlayer
  @State private var openedAlbum: Album?
  @State private var openedArtist: Artist?
  @State private var menu: MenuTarget?
  @State private var toast: Toast.Message?

  /// Unliked songs leave at once, before the list reloads.
  private var songs: [Song] { albumViewModel.likedSongs(playerViewModel) }

  var body: some View {
    let songs = songs
    LibraryList(
      title: "Liked Songs", state: albumViewModel.state(.starredSongs),
      isEmpty: songs.isEmpty,
      empty: .empty(
        systemImage: "heart.fill", tint: .liked,
        title: AlbumViewModel.Library.starredSongs.emptyText,
        message: "Tap the heart on Now Playing to add a song here."),
      refresh: { await albumViewModel.refresh(.starredSongs) }
    ) {
      SongRows(
        songs: songs,
        onHold: { menu = .song($0, context: SongCollection.Name.liked, isFromPlaylist: false) }
      ) { index in
        // Offline only the songs on the watch, which play without the server.
        let playable = DownloadStore.playableNow(songs)
        guard let start = playable.firstIndex(where: { $0.id == songs[index].id }) else {
          toast = Toast.Message(text: .notAvailableOffline)
          return
        }
        if playerViewModel.playItem(item: SongCollection.liked(playable), startingAt: start) {
          showPlayer()
        }
      }
    }
    .navigationDestination(item: $openedAlbum) { WatchAlbumDetailView(album: $0) }
    .navigationDestination(item: $openedArtist) { WatchArtistDetailView(artist: $0) }
    .itemMenu($menu, openedAlbum: $openedAlbum, openedArtist: $openedArtist)
    .toast($toast)
    .onAppear {
      albumViewModel.fetch(.starredSongs)
    }
  }
}
