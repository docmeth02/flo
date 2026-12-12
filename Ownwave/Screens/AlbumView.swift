//
//  AlbumView.swift
//  Ownwave
//

import SwiftUI

struct AlbumView: View {
  let album: Album

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  // Redraw the tracks' marks when a song is liked or rated from its menu.
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @StateObject private var loader = CollectionSongs()
  @State private var shades: CoverShades?

  /// The album with the tracks shown and the like the library lists, for
  /// playing, downloading, the heart and the menu.
  private var loadedAlbum: Album {
    var loaded = albumViewModel.asListed(album)
    loaded.songs = loader.songs
    return loaded
  }

  private var tint: Color { shades?.tint ?? palette.fill }

  /// The album artist as the Artist screen takes it, as Go to Artist opens
  /// it: the listed one when the library has it.
  private var artist: Artist? {
    let target = MenuTarget.album(album)
    guard let id = target.carriedArtistId else { return nil }
    return albumViewModel.artists.first { $0.id == id }
      ?? Artist(id: id, name: target.carriedArtistName, albumCount: 0, mbzArtistID: nil)
  }

  private var meta: String {
    var parts: [String] = []
    if album.minYear > 0 { parts.append(String(album.minYear)) }
    let length = loader.songs.countAndLength
    if !length.isEmpty { parts.append(length) }
    return parts.joined(separator: " · ")
  }

  private var isWide: Bool { PageLayout.isWide(width) }

  var body: some View {
    Group {
      if isWide {
        HeaderColumns {
          VStack(alignment: .leading, spacing: 0) {
            HeaderCover(cover: CoverArt(albumId: album.id, radius: 14), title: album.name)
            artistName.font(.body.weight(.semibold)).padding(.top, 6)
            Text(meta)
              .font(.rowSubtitle)
              .foregroundStyle(palette.secondary)
              .padding(.top, 4)
            actions.padding(.top, 18)
          }
        } songs: {
          tracks
        }
        .background(alignment: .top) {
          LinearGradient(
            colors: [shades?.background ?? palette.surface, palette.background],
            startPoint: .top, endPoint: .bottom
          )
          .frame(height: 520)
          .ignoresSafeArea()
        }
      } else {
        ScrollView {
          VStack(spacing: 18) {
            CoverArt(albumId: album.id, radius: 16)
              .frame(width: 236, height: 236)
              .shadow(color: .black.opacity(0.35), radius: 20, y: 18)
            titleBlock
            actions
            tracks
          }
          .pageMargins()
          .padding(.bottom, 24)
          .background(alignment: .top) { BlurredBackdrop(albumId: album.id, height: 430) }
        }
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      // Last, after the download button of a wide column.
      ToolbarItem(placement: .primaryAction) {
        Menu {
          ItemMenuItems(target: .album(loadedAlbum))
        } label: {
          Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
      }
    }
    .coverShades($shades, albumId: album.id)
    .task(id: loader.reloads) { await loader.load { albumViewModel.loadSongs(of: album) } }
    .environment(\.shownItemId, album.id)
  }

  private var titleBlock: some View {
    VStack(spacing: 5) {
      Text(album.name)
        .font(.heroTitle)
        .multilineTextAlignment(.center)
      HStack(spacing: 0) {
        artistName
        if !meta.isEmpty { Text(" · " + meta) }
      }
      .font(.rowSubtitle)
      .foregroundStyle(palette.secondary)
      .lineLimit(1)
    }
  }

  /// In the cover's tint when it opens the artist.
  @ViewBuilder private var artistName: some View {
    if let artist {
      NavigationLink(value: Route.artist(artist)) {
        Text(album.albumArtist).fontWeight(.semibold).foregroundStyle(tint)
      }
      .buttonStyle(.plain)
    } else {
      Text(album.albumArtist)
    }
  }

  private var actions: some View {
    CollectionActions(album: loadedAlbum, tint: tint, reload: loader.reload)
  }

  // MARK: - Tracks

  /// In a wide column they sit bare under the cover's gradient. An album
  /// of several discs lists each under its number. Without songs: loading,
  /// or not on the device and the server out of reach.
  @ViewBuilder private var tracks: some View {
    if !loader.songs.isEmpty {
      let discs = Song.discs(of: loader.songs)
      if discs.count > 1 {
        VStack(alignment: .leading, spacing: 18) {
          ForEach(discs, id: \.number) { disc in
            VStack(alignment: .leading, spacing: 8) {
              Text("Disc \(disc.number)")
                .capsLabel()
                .foregroundStyle(palette.secondary)
                .padding(.horizontal, 4)
              trackList(disc.songs)
            }
          }
        }
      } else {
        trackList(loader.songs.indices)
      }
    } else if loader.isLoading {
      StateView(kind: .loading)
    } else if loader.isUnavailable {
      StateView(kind: .empty(CollectionSongs.unavailableText), systemImage: Glyph.album)
    }
  }

  /// The songs at `places` in the album's list, each playing the album from
  /// its place there.
  private func trackList(_ places: Range<Int>) -> some View {
    TrackList {
      ForEach(Array(zip(places, loader.songs[places])), id: \.1.id) { index, song in
        TrackRow(
          number: song.trackNumber, song: song, marks: player.marks(of: song), tint: tint,
          menu: .song(song, context: album.name, isFromPlaylist: false)
        ) {
          scene.play(loadedAlbum, startingAt: index)
        }
      }
    }
  }
}

/// A numbered track: a waveform in the cover tint while it plays, its
/// marks, its length and the ••• menu.
private struct TrackRow: View {
  let number: Int
  let song: Song
  let marks: [SongMark]
  let tint: Color
  let menu: MenuTarget
  let play: () -> Void

  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette

  var body: some View {
    let playing = player.isCurrent(song)
    HStack(spacing: 12) {
      Group {
        if playing {
          Image(systemName: "waveform")
            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
        } else {
          Text("\(number)")
        }
      }
      .font(.rowSubtitle.monospacedDigit())
      .foregroundStyle(playing ? tint : palette.secondary)
      .frame(width: 22)
      Text(song.title)
        .font(.rowTitle.weight(.regular))
        .foregroundStyle(playing ? tint : palette.text)
        .lineLimit(1)
      Spacer(minLength: 0)
      SongMarks(marks: marks)
      Text(song.duration.minuteSecond)
        .font(.rowSubtitle.monospacedDigit())
        .foregroundStyle(palette.secondary)
      ItemMenuButton(target: menu)
    }
    .frame(minHeight: 52)
    .contentShape(Rectangle())
    .songActions(menu, play: play)
  }
}

extension AlbumViewModel {
  /// The album liked as the library lists it: a downloaded copy, and one
  /// made for Go to Album, list no like of their own. StarStore's edits go
  /// over it as over any listed state.
  @MainActor func asListed(_ album: Album) -> Album {
    guard let listed = albums.first(where: { $0.id == album.id }) else { return album }
    var album = album
    album.starred = listed.starred
    return album
  }
}
