//
//  PlaylistView.swift
//  Ownwave
//

import SwiftUI

struct PlaylistView: View {
  let playlist: Playlist

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @StateObject private var loader = CollectionSongs()

  /// The playlist with the songs shown, for downloading and the menu.
  private var loaded: Playlist {
    var loaded = playlist
    loaded.songs = loader.songs
    return loaded
  }

  private var isWide: Bool { PageLayout.isWide(width) }

  var body: some View {
    Group {
      if isWide {
        HeaderColumns {
          VStack(alignment: .leading, spacing: 0) {
            HeaderCover(
              cover: CoverArt(albumId: playlist.id, artId: playlist.artId, radius: 14),
              title: playlist.name)
            meta.padding(.top, 6)
            actions.padding(.top, 18)
          }
        } songs: {
          songs
        }
      } else {
        ScrollView {
          VStack(spacing: 18) {
            CoverArt(albumId: playlist.id, artId: playlist.artId, radius: 24)
              .frame(width: 216, height: 216)
              .shadow(color: .black.opacity(0.35), radius: 20, y: 18)
            VStack(spacing: 4) {
              Text(playlist.name)
                .font(.heroTitle)
                .multilineTextAlignment(.center)
              meta
            }
            actions
            songs
          }
          .pageMargins()
          .padding(.bottom, 24)
        }
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      // Last, after the download button of a wide column.
      ToolbarItem(placement: .primaryAction) {
        Menu {
          ItemMenuItems(target: .playlist(loaded))
        } label: {
          Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
      }
    }
    .task(id: loader.reloads) { await loader.load { albumViewModel.loadSongs(of: playlist) } }
  }

  private var meta: some View {
    Text(playlist.meta(loaded: loader.songs))
      .font(.rowSubtitle)
      .foregroundStyle(palette.secondary)
      .lineLimit(1)
  }

  private var actions: some View {
    CollectionActions(playlist: loaded, reload: loader.reload)
  }

  /// On a platter, or in a wide column bare beside the header.
  @ViewBuilder private var songs: some View {
    if !loader.songs.isEmpty {
      if isWide {
        VStack(spacing: 0) { songRows }
      } else {
        Platter { songRows }
      }
    }
  }

  private var songRows: some View {
    // A playlist can hold a song twice.
    ForEach(Array(loader.songs.enumerated()), id: \.offset) { index, song in
      PlaylistTrackRow(
        song: song, menu: .song(song, context: playlist.name, isFromPlaylist: true)
      ) {
        scene.play(Album(from: loaded), startingAt: index)
      }
      // The platter draws its own.
      .hairlineAbove(isWide && index > 0)
    }
  }
}

/// A playlist song: its cover, the title with a waveform in the accent
/// while it plays, the artist, its length and the ••• menu.
private struct PlaylistTrackRow: View {
  let song: Song
  let menu: MenuTarget
  let play: () -> Void

  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette

  var body: some View {
    let playing = player.isCurrent(song)
    HStack(spacing: 12) {
      CoverArt(albumId: song.albumId, radius: 7).frame(width: 44, height: 44)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 5) {
          if playing {
            Image(systemName: "waveform")
              .font(.system(size: 13, weight: .semibold))
              .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
          }
          Text(song.title).lineLimit(1)
        }
        .font(.rowTitle)
        .foregroundStyle(playing ? palette.accent : palette.text)
        Text(song.artist)
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 0)
      Text(song.duration.minuteSecond)
        .font(.meta.monospacedDigit())
        .foregroundStyle(palette.secondary)
      ItemMenuButton(target: menu)
    }
    .padding(.vertical, 8)
    .contentShape(Rectangle())
    .songActions(menu, play: play)
  }
}
