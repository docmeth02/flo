//
//  WatchDownloadsView.swift
//  Ownwave Watch App
//

import SwiftUI

struct WatchDownloadsView: View {
  @EnvironmentObject var albumViewModel: AlbumViewModel
  @EnvironmentObject var downloads: DownloadSession
  @ObservedObject private var phone = PhoneLink.shared

  @State private var cachedSongs: [Song] = []
  /// Songs on the watch per album, counted when the list or an album changes.
  @State private var songCounts: [String: Int] = [:]
  @State private var storage = StorageUsage()
  @State private var storageChanges = 0

  /// Ids of rows screenshots scroll to (FLO_DEBUG_DOWNLOADS_SCROLL).
  enum Anchor: String {
    case albums
  }

  var body: some View {
    Group {
      if albumViewModel.downloadedAlbums.isEmpty && cachedSongs.isEmpty {
        LibraryPlaceholder(
          kind: .empty(
            systemImage: "arrow.down.circle", tint: Dusk.fill, title: "No downloads yet",
            message: "Download an album or playlist to play it without a connection."))
      } else {
        list
      }
    }
    .brandNavigationTitle("Downloads")
    #if DEBUG
      .modifier(
        DebugScroll(
          variable: "FLO_DEBUG_DOWNLOADS_SCROLL", position: .top, anchor: Anchor.init(rawValue:)))
    #endif
    .measuresStorage($storage, trigger: storageChanges)
    .onAppear {
      albumViewModel.fetchDownloadedAlbums()
      // Which downloaded playlists are smart, and what their screens show.
      albumViewModel.fetch(.playlists)
      cachedSongs = StreamCacheManager.shared.getCachedSongs()
    }
    .onChange(of: albumViewModel.downloadedAlbums, initial: true) { countSongs() }
    // An album being downloaded shows up here with its first song.
    .onReceive(downloads.downloadFinished) { id in
      if albumViewModel.downloadedAlbums.contains(where: { $0.id == id }) {
        songCounts[id] = DownloadStore.downloadedMediaFileIds(collectionId: id).count
      } else {
        albumViewModel.fetchDownloadedAlbums()
      }
      storageChanges += 1
    }
    .onReceive(downloads.downloadsRemoved) { storageChanges += 1 }
    // An update took songs that left a playlist out of its download.
    .onReceive(downloads.songsRemoved) { id in
      songCounts[id] = DownloadStore.downloadedMediaFileIds(collectionId: id).count
    }
  }

  private var list: some View {
    List {
      storageCard
        .padding(.vertical, 9)
        .joinedRow(.alone)

      if !cachedSongs.isEmpty {
        NavigationLink(destination: WatchCachedSongsView(songs: cachedSongs)) {
          CoverRow(
            tile: .glyph(Glyph.playlist), title: "Cached songs",
            subtitle: counted(cachedSongs.count, "song"), tileSize: WatchLayout.smallThumbnail
          ) {
            Chevron()
          }
        }
        .joinedRow(.alone)
      }

      let albums = albumViewModel.downloadedAlbums
      if !albums.isEmpty {
        Section {
          ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
            let playlist = playlist(of: album)
            NavigationLink {
              // As a playlist where the library knows it, so it offers its
              // Update.
              if let playlist {
                WatchPlaylistDetailView(playlist: playlist)
              } else {
                WatchAlbumDetailView(album: album)
              }
            } label: {
              albumRow(album, playlist: playlist)
            }
            .joinedRow(RowPosition(index: index, count: albums.count))
          }
        } header: {
          SectionHeader("Albums").id(Anchor.albums)
        }
      }
    }
    .listStyle(.plain)
    // Not 0, at which watchOS leaves the list's last row undrawn.
    .environment(\.defaultMinListRowHeight, 1)
  }

  /// The downloads' size against the room left on the watch.
  private var storageCard: some View {
    VStack(spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        Text(storage.downloads.fileSize)
          .font(.mono(13, relativeTo: .footnote))
        Spacer(minLength: 4)
        Text("\(storage.free.fileSize) free")
          .font(.meta)
          .foregroundStyle(Dusk.secondary)
      }
      .lineLimit(1)
      StorageBar(usage: storage, parts: [.init(color: Dusk.fill, bytes: storage.downloads)])
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Downloads \(storage.downloads.fileSize), \(storage.free.fileSize) free")
  }

  /// The library's playlist a downloaded playlist is, from the cached list
  /// offline too.
  private func playlist(of album: Album) -> Playlist? {
    guard album.isPlaylist else { return nil }
    return albumViewModel.playlists.first { $0.id == album.id }
  }

  private func albumRow(_ album: Album, playlist: Playlist?) -> some View {
    let count = songCounts[album.id]
    // A playlist has no artist of its own; the record's stands for "various".
    let songs = count.map { counted($0, "song") } ?? ""
    let subtitle =
      playlist?.isSmart == true
      ? Playlist.smartLine(songs: count ?? 0)
      : [album.isPlaylist ? "" : album.albumArtist, songs].filter { !$0.isEmpty }
        .joined(separator: " · ")
    return CoverRow(
      tile: .cover(albumId: album.id), title: album.name, subtitle: subtitle,
      mark: playlist?.rowMark, titleLineLimit: 2, tileSize: WatchLayout.smallThumbnail
    ) {
      // An album shows up here with its first song, so the check waits until
      // its download has finished without a failure.
      let status = downloads.status(collectionId: album.id)
      if case .downloading(let percent) = status {
        Text("\(percent)%")
          .font(.system(.footnote, weight: .semibold).monospacedDigit())
          .foregroundStyle(Dusk.fill)
      } else if phone.isReceiving(collectionId: album.id) {
        Image(systemName: "iphone.and.arrow.forward")
          .font(.system(size: 14))
          .foregroundStyle(Dusk.fill)
      } else if status == .failed {
        Image(systemName: "xmark.circle.fill")
          .font(.system(size: 16))
          .foregroundStyle(Color.destructive)
      } else {
        Image(systemName: "checkmark.circle.fill")
          .font(.system(size: 16))
          .foregroundStyle(Color.downloaded)
      }
    }
  }

  private func countSongs() {
    songCounts = DownloadStore.downloadedSongCounts()
  }
}
