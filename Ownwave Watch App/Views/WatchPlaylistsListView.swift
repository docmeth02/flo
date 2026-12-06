//
//  WatchPlaylistsListView.swift
//  Ownwave Watch App
//

import SwiftUI

struct WatchPlaylistsListView: View {
  @EnvironmentObject var albumViewModel: AlbumViewModel

  @State private var openedPlaylist: Playlist?
  @State private var menu: MenuTarget?

  var body: some View {
    let playlists = albumViewModel.playlists
    LibraryList(
      title: "Playlists", state: albumViewModel.state(.playlists),
      isEmpty: playlists.isEmpty,
      empty: .empty(
        systemImage: Glyph.playlist, tint: Dusk.fill, title: "No playlists",
        message: "Playlists on your Navidrome server show up here."),
      refresh: { await albumViewModel.refresh(.playlists) }
    ) {
      PinnedList(items: playlists, kind: .playlist, allLabel: "All Playlists") { playlists, _ in
        JoinedRows(items: playlists) { playlist in
          LibraryRow(target: .playlist(playlist), showsChevron: true, menu: $menu) {
            openedPlaylist = playlist
          }
        }
      }
      if playlists.count < LibraryHint.shortList {
        LibraryHint("Playlists you make on your iPhone or in Navidrome show up here.")
      }
    }
    .navigationDestination(item: $openedPlaylist) { WatchPlaylistDetailView(playlist: $0) }
    .itemMenu($menu)
    .onAppear {
      albumViewModel.fetch(.playlists)
    }
  }
}
