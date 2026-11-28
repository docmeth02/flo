//
//  HomeView.swift
//  Ownwave
//

import SwiftUI

struct HomeView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var pins: PinStore
  // Redraws the liked songs when one is unliked from its menu.
  @ObservedObject private var stars = StarStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.openLibrary) private var openLibrary
  @Environment(\.openSettings) private var openSettings
  @Environment(\.contentWidth) private var width

  @ObservedObject private var radios = AppModel.shared.radios
  @ObservedObject private var queueSync = PlayQueueSync.shared
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  // The lists pins are looked up in, loaded or cached, read again on every
  // return so a pin made elsewhere shows up. Home asks the server for them
  // only while there is no cache.
  @State private var albums: [Album] = []
  @State private var artists: [Artist] = []
  @State private var playlists: [Playlist] = []

  private var pinned: [MenuTarget] {
    pins.targets(albums: albums, artists: artists, playlists: playlists, radios: radios.radios)
  }

  private var isWide: Bool { PageLayout.isWide(width) }

  var body: some View {
    ScrollView {
      VStack(spacing: 26) {
        header
        if isWide { cards } else { playCard }
        pinnedSection
        recentSection
        likedSection
      }
      .pageMargins()
      .padding(.top, 8)
      .padding(.bottom, 24)
    }
    .toolbar(.hidden, for: .navigationBar)
    // Again as the lists arrive: right after signing in there is no cache to
    // read yet. And once the server answers, since a missing list is only
    // asked for then.
    .task(
      id: [
        albumViewModel.albums.isEmpty, albumViewModel.artists.isEmpty,
        albumViewModel.playlists.isEmpty, connectivity.canReachServer,
      ]
    ) {
      albumViewModel.fetch(.starredSongs, maxAge: ListState.reloadAfter)
      guard let lists = await albumViewModel.loadHomeLists() else { return }
      (albums, artists, playlists) = lists
      if !pins.pinned(.radio).isEmpty, ConnectivityMonitor.shared.canReachServer {
        radios.fetchAllRadios()
      }
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Wordmark()
      Spacer()
      if WatchLink.isSupported {
        NavigationLink(value: Route.watch) {
          Image(systemName: "applewatch")
        }
        .buttonStyle(CircleButtonStyle(size: 38))
        .accessibilityLabel("Watch")
      }
      Button {
        openSettings()
      } label: {
        Image(systemName: "gearshape")
      }
      .buttonStyle(CircleButtonStyle(size: 38))
      .accessibilityLabel("Settings")
    }
    .padding(.horizontal, 4)
  }

  /// The queue another device saved and the song loaded, if any, over
  /// Play Something.
  private var playCard: some View {
    VStack(spacing: 0) {
      if let offer = queueSync.offer { ContinueCard(offer: offer) }
      if player.nowPlaying != nil {
        // Both cards can take the same cover's shade.
        if queueSync.offer != nil { palette.hairline.frame(height: 1) }
        NowPlayingCard()
      }
      playSomething
    }
    .background(palette.surface)
    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
  }

  /// The wide column's cards: the loaded song beside Play Something, the
  /// queue another device saved above them, and Play Something across the
  /// width while nothing is loaded.
  private var cards: some View {
    VStack(spacing: 16) {
      if let offer = queueSync.offer {
        ContinueCard(offer: offer)
          .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
      }
      if player.nowPlaying != nil {
        Columns(ratio: 1.7) {
          NowPlayingCard()
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        } trailing: {
          playSomethingCard
        }
      } else {
        playSomethingCard
      }
    }
  }

  private var playSomething: some View {
    playSomethingButton {
      HStack(spacing: 12) {
        Image(systemName: "sparkles")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(palette.accent)
        VStack(alignment: .leading, spacing: 1) {
          Text(playSomethingTitle)
            .font(.brand(16, relativeTo: .headline))
            .foregroundStyle(palette.text)
          Text("New mix from your whole taste")
            .font(.meta)
            .foregroundStyle(palette.secondary)
        }
        .lineLimit(1)
        Spacer(minLength: 0)
        playSomethingGlyph
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(palette.accent)
          .frame(width: 36, height: 36)
          .background(palette.surface2, in: Circle())
      }
      .padding(.leading, 14)
      .padding(.trailing, 12)
      .padding(.vertical, 10)
      .contentShape(Rectangle())
    }
  }

  /// Play Something on a card of its own: its glyph on top, the title and
  /// the play button at the foot, as tall as the card beside it.
  private var playSomethingCard: some View {
    playSomethingButton {
      VStack(alignment: .leading, spacing: 0) {
        Image(systemName: "sparkles")
          .font(.system(size: 21, weight: .semibold))
          .foregroundStyle(palette.accent)
          .frame(width: 44, height: 44)
          .background(palette.surface2, in: Circle())
        Spacer(minLength: 16)
        HStack(alignment: .bottom, spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text(playSomethingTitle)
              .font(.brand(18, relativeTo: .headline))
              .foregroundStyle(palette.text)
              .lineLimit(1)
            // Two lines beside the play button in a narrow card.
            Text("New mix from your whole taste")
              .font(.rowSubtitle)
              .foregroundStyle(palette.secondary)
              .lineLimit(2)
          }
          Spacer(minLength: 0)
          playSomethingGlyph
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(palette.ink)
            .tint(palette.ink)
            .frame(width: 40, height: 40)
            .background(palette.fill, in: Circle())
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(palette.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
      .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
  }

  private func playSomethingButton(@ViewBuilder label: () -> some View) -> some View {
    Button {
      Task { await scene.playSomething() }
    } label: {
      label()
    }
    .buttonStyle(.plain)
    .disabled(player.isGeneratingMix)
    .tourAnchor(.play)
  }

  private var playSomethingTitle: String {
    player.isGeneratingMix ? "Building mix…" : "Play Something"
  }

  @ViewBuilder private var playSomethingGlyph: some View {
    if player.isGeneratingMix {
      ProgressView()
    } else {
      Image(systemName: "play.fill")
    }
  }

  @ViewBuilder private var pinnedSection: some View {
    let pinned = pinned
    if !pinned.isEmpty {
      VStack(spacing: 12) {
        SectionTitle("Pinned")
        LazyVGrid(
          columns: isWide
            ? [GridItem(.adaptive(minimum: 220), spacing: 12)]
            : Array(repeating: GridItem(.flexible(), spacing: 8), count: 2),
          spacing: isWide ? 12 : 8
        ) {
          ForEach(pinned) { PinLink(target: $0) }
        }
      }
    }
  }

  @ViewBuilder private var recentSection: some View {
    if !albumViewModel.recentAlbums.isEmpty {
      VStack(spacing: 12) {
        HStack(alignment: .firstTextBaseline) {
          SectionTitle("Recently Played")
          NavigationLink("See all", value: Route.recent)
            .font(.rowSubtitle)
            .foregroundStyle(palette.accent)
            .padding(.trailing, 4)
        }
        if isWide {
          // One row, as many covers as fit; See all has the rest.
          let count = Self.recentColumns(in: width)
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: count),
            alignment: .leading
          ) {
            ForEach(albumViewModel.recentAlbums.prefix(count)) { AlbumTile(album: $0) }
          }
        } else {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
              ForEach(albumViewModel.recentAlbums.prefix(10)) { AlbumTile(album: $0, width: 144) }
            }
            .pageMargins()
          }
          .pageMargins(outset: true)
        }
      }
    }
  }

  /// The covers of at least 120 pt, 16 apart, that fit in one row: six in
  /// the column beside the sidebar, five in a portrait window.
  private static func recentColumns(in width: CGFloat) -> Int {
    let room = width - 2 * PageLayout.margin(width)
    return max(1, Int((room + 16) / (120 + 16)))
  }

  @ViewBuilder private var likedSection: some View {
    let songs = app.likedSongs
    if !songs.isEmpty {
      VStack(spacing: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          SectionTitle("Liked")
          Button {
            scene.shuffle(SongCollection.liked(songs))
          } label: {
            Image(systemName: "shuffle")
          }
          .buttonStyle(CircleButtonStyle(size: 32, foreground: palette.accent))
          .accessibilityLabel("Shuffle Liked Songs")
          Button {
            scene.play(SongCollection.liked(songs))
          } label: {
            Image(systemName: "play.fill")
          }
          .buttonStyle(CircleButtonStyle(size: 32, foreground: palette.accent))
          .accessibilityLabel("Play Liked Songs")
          Button("See all") { openLibrary(.liked) }
            .font(.rowSubtitle)
            .foregroundStyle(palette.accent)
            .padding(.leading, 4)
            .padding(.trailing, 4)
        }
        Platter(flows: true) {
          ForEach(Array(songs.prefix(isWide ? 6 : 3).enumerated()), id: \.element.id) {
            index, song in
            let menu = MenuTarget.song(
              song, context: SongCollection.Name.liked, isFromPlaylist: false)
            SongRow(song: song, menu: menu) {
              scene.play(SongCollection.liked(songs), startingAt: index)
            } trailing: {
              Image(systemName: "heart.fill").foregroundStyle(Color.liked)
            }
          }
        }
      }
    }
  }
}

/// The loaded song on its cover's shade: its state and time, Resume or
/// Pause, and a tap anywhere else opens the player.
private struct NowPlayingCard: View {
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @State private var shades: CoverShades?

  var body: some View {
    let albumId = player.nowPlayingAlbumId
    let tint = shades?.tint ?? palette.accent
    // Beside Play Something in a wide column: a larger cover and title, and
    // Resume as a pill instead of across the card.
    let isWide = PageLayout.isWide(width)
    HStack(spacing: isWide ? 18 : 14) {
      CoverArt(albumId: albumId, url: player.coverArt, radius: 14)
        .frame(width: isWide ? 120 : 108, height: isWide ? 120 : 108)
      VStack(alignment: .leading, spacing: 0) {
        PlaybackLabel(
          clock: player.clock, isPlaying: player.isPlaying,
          duration: player.isLiveRadio ? nil : player.nowPlaying?.duration
        )
        .foregroundStyle(tint)
        Text(player.nowPlaying?.songName ?? "")
          .font(.brand(isWide ? 24 : 20, relativeTo: .title3))
          .foregroundStyle(palette.text)
          .padding(.top, 5)
        Text(player.nowPlaying?.artistName ?? "")
          .font(isWide ? .callout : .rowSubtitle)
          .foregroundStyle(tint)
        Spacer(minLength: 10)
        Button {
          player.togglePlayback()
        } label: {
          Label(
            player.isPlaying ? "Pause" : "Resume",
            systemImage: player.isPlaying ? "pause.fill" : "play.fill"
          )
          .padding(.horizontal, isWide ? 22 : 0)
        }
        .buttonStyle(FillButtonStyle(tint: tint, height: 40))
        .fixedSize(horizontal: isWide, vertical: false)
      }
      .lineLimit(1)
      .frame(maxHeight: .infinity)
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(isWide ? 16 : 14)
    // Its column's width, and as tall as Play Something beside it should that
    // grow.
    .frame(
      maxWidth: isWide ? .infinity : nil, maxHeight: isWide ? .infinity : nil, alignment: .leading
    )
    .background(shades?.background ?? palette.surface2)
    .contentShape(Rectangle())
    .onTapGesture { scene.showNowPlaying() }
    .accessibilityAction(named: "Open Player") { scene.showNowPlaying() }
    .coverShades($shades, albumId: albumId, url: player.coverArt)
  }
}

/// The queue another device saved, at its song and position: a tap
/// continues it here, × turns it down.
private struct ContinueCard: View {
  let offer: PlayQueueSync.Offer

  @EnvironmentObject private var scene: SceneModel
  @Environment(\.palette) private var palette

  @State private var shades: CoverShades?

  var body: some View {
    let song = offer.song
    let tint = shades?.tint ?? palette.accent
    HStack(spacing: 12) {
      CoverArt(albumId: song.albumId, radius: 10)
        .frame(width: 56, height: 56)
      VStack(alignment: .leading, spacing: 2) {
        Text("Continue from \(offer.device)")
          .capsLabel()
          .foregroundStyle(tint)
        Text(song.title)
          .font(.brand(16, relativeTo: .headline))
          .foregroundStyle(palette.text)
        Text("\(song.artist) · \(offer.queue.position.minuteSecond)")
          .font(.rowSubtitle)
          .monospacedDigit()
          .foregroundStyle(palette.secondary)
      }
      .lineLimit(1)
      Spacer(minLength: 0)
      Button {
        PlayQueueSync.shared.dismiss(offer)
      } label: {
        Image(systemName: "xmark")
      }
      .buttonStyle(CircleButtonStyle(size: 32, foreground: palette.secondary))
      .accessibilityLabel("Dismiss")
    }
    .padding(.leading, 14)
    .padding(.trailing, 12)
    .padding(.vertical, 12)
    .background(shades?.background ?? palette.surface2)
    .contentShape(Rectangle())
    .onTapGesture { scene.adopt(offer) }
    .accessibilityElement(children: .combine)
    .accessibilityAction(named: "Continue") { scene.adopt(offer) }
    // The combined element hides the × button.
    .accessibilityAction(named: "Dismiss") { PlayQueueSync.shared.dismiss(offer) }
    .coverShades($shades, albumId: song.albumId)
  }
}

/// "PLAYING · 0:09 / 8:34", or "LIVE" for a station. It observes the clock
/// itself, so Home does not redraw every second.
private struct PlaybackLabel: View {
  @ObservedObject var clock: PlayerClock
  let isPlaying: Bool
  /// Nil for a station, which has no length.
  let duration: Double?

  var body: some View {
    Group {
      if let duration {
        Text(
          "\(isPlaying ? "Playing" : "Paused") · "
            + "\((clock.clampedProgress * duration).minuteSecond) / \(duration.minuteSecond)")
      } else {
        Text("Live")
      }
    }
    .capsLabel()
  }
}

/// A pinned album, artist, playlist or radio as a compact row: albums and
/// playlists show their cover, artists and radios their glyph. Radios play,
/// the rest open.
private struct PinLink: View {
  let target: MenuTarget

  @EnvironmentObject private var scene: SceneModel
  @Environment(\.palette) private var palette

  private let height: CGFloat = 56

  var body: some View {
    Group {
      switch target {
      case .album(let album): NavigationLink(value: Route.album(album)) { row }
      case .artist(let artist): NavigationLink(value: Route.artist(artist)) { row }
      case .playlist(let playlist): NavigationLink(value: Route.playlist(playlist)) { row }
      case .radio(let radio):
        Button {
          scene.play(radio)
        } label: {
          row
        }
      case .song: EmptyView()
      }
    }
    .buttonStyle(.plain)
    .itemMenu(target)
  }

  private var row: some View {
    HStack(spacing: 10) {
      art
      Text(target.title)
        .font(.rowSubtitle.weight(.semibold))
        .foregroundStyle(palette.text)
        .lineLimit(1)
      Spacer(minLength: 0)
    }
    .padding(.trailing, 10)
    .frame(height: height)
    .background(palette.surface)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  /// Covers fill the row's height at its rounded left edge; glyphs sit
  /// inset.
  @ViewBuilder private var art: some View {
    switch target {
    case .album(let album):
      CoverArt(albumId: album.id, radius: 0).frame(width: height, height: height)
    case .playlist(let playlist):
      CoverArt(albumId: playlist.id, artId: playlist.artId, radius: 0)
        .frame(width: height, height: height)
    case .artist: glyph(.artist)
    case .radio: glyph(.radio)
    case .song: EmptyView()
    }
  }

  private func glyph(_ tile: GlyphTile) -> some View {
    tile.frame(width: 40, height: 40).padding(.leading, 8)
  }
}
