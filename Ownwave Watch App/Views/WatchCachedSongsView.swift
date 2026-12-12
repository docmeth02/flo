//
//  WatchCachedSongsView.swift
//  Ownwave Watch App
//

import SwiftUI

struct WatchCachedSongsView: View {
  @EnvironmentObject var playerViewModel: PlayerViewModel

  let songs: [Song]

  @Environment(\.showPlayer) private var showPlayer
  @State private var opened = ItemMenu.Opened()
  @State private var menu: MenuTarget?

  var body: some View {
    List {
      SongRows(
        songs: songs,
        onHold: { menu = .song($0, context: SongCollection.Name.cached, isFromPlaylist: false) }
      ) {
        if playerViewModel.playItem(item: SongCollection.cached(songs), startingAt: $0) {
          showPlayer()
        }
      }
    }
    .listStyle(.plain)
    .brandNavigationTitle("Cached")
    .itemMenu($menu, opening: $opened)
  }
}
