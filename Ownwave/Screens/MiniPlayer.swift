//
//  MiniPlayer.swift
//  Ownwave
//

import SwiftUI

/// The tab bar's accessory: the song playing, which opens Now Playing, or
/// Play Something while nothing is queued. The system draws the glass, as
/// wide as the column. A wide bar, as on an iPad, spreads the song across
/// it: the song at the leading edge, the transport in the middle, AirPlay
/// and Up Next at the trailing edge, and the song's progress along the
/// bottom.
struct MiniPlayer: View {
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette
  @Environment(\.tabViewBottomAccessoryPlacement) private var placement

  /// The narrowest bar that spreads the song across it; a narrower one,
  /// a phone's, keeps the song and two buttons in a row.
  private static let wideWidth: CGFloat = 600
  /// The leading margin, the cover's side and the gap after it, outside
  /// the inline bar.
  private static let margin: CGFloat = 9
  private static let coverSide: CGFloat = 40
  private static let coverGap: CGFloat = 11
  /// Where the titles start, and a wide bar's progress line with them.
  private static let titlesInset = margin + coverSide + coverGap

  @State private var isWideBar = false

  var body: some View {
    let isWide = isWideBar && placement != .inline
    Group {
      if let song = shownSong {
        if isWide {
          wideNowPlaying(song)
        } else {
          nowPlaying(song)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { scene.showNowPlaying() }
        }
      } else {
        playSomething(isWide: isWide)
      }
    }
    .onGeometryChange(for: Bool.self) {
      $0.size.width >= Self.wideWidth
    } action: {
      isWideBar = $0
    }
    #if DEBUG
      .task { await runDebugRadio(in: scene) }
    #endif
  }

  private var shownSong: QueueEntity? {
    #if DEBUG
      if Self.debugShowsEmpty { return nil }
    #endif
    return player.nowPlaying
  }

  private func nowPlaying(_ song: QueueEntity) -> some View {
    // Inline, beside the minimized tab bar, there is room for less.
    let isInline = placement == .inline
    return HStack(spacing: Self.coverGap) {
      cover(isInline: isInline)
      titles(song, isInline: isInline)
        .frame(maxWidth: .infinity, alignment: .leading)
      playButton
      if !isInline && !player.isLiveRadio { nextButton }
    }
    .buttonStyle(.plain)
    .padding(.leading, isInline ? 6 : Self.margin)
    .padding(.trailing, 8)
  }

  /// The song and the buttons at the bar's edges take equal shares, so
  /// the transport sits in the bar's middle. The song and the room before
  /// AirPlay open Now Playing; the tap is kept off AirPlay, a UIKit button
  /// a gesture around it could fire with.
  private func wideNowPlaying(_ song: QueueEntity) -> some View {
    HStack(spacing: 0) {
      HStack(spacing: Self.coverGap) {
        cover(isInline: false)
        titles(song, isInline: false)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { scene.showNowPlaying() }
      HStack(spacing: 8) {
        if !player.isLiveRadio {
          Button(action: player.prevSong) { glyph("backward.fill") }
            .accessibilityLabel("Previous")
        }
        playButton
        if !player.isLiveRadio { nextButton }
      }
      HStack(spacing: 4) {
        Color.clear.contentShape(Rectangle()).onTapGesture { scene.showNowPlaying() }
        RoutePicker().frame(width: 42, height: 42)
        if !player.isLiveRadio {
          Button {
            scene.showNowPlaying(queue: true)
          } label: {
            glyph("list.bullet")
          }
          .accessibilityLabel("Up Next")
        }
      }
      .frame(maxWidth: .infinity)
    }
    .buttonStyle(.plain)
    .padding(.leading, Self.margin)
    .padding(.trailing, 8)
    .overlay(alignment: .bottom) {
      if !player.isLiveRadio {
        // Under the titles, clear of the capsule's rounded end.
        ProgressLine(clock: player.clock, tint: palette.accent)
          .padding(.leading, Self.titlesInset)
          .padding(.trailing, 24)
      }
    }
  }

  private func cover(isInline: Bool) -> some View {
    let side = isInline ? 28 : Self.coverSide
    return CoverArt(
      albumId: player.nowPlayingAlbumId, url: player.coverArt, radius: isInline ? 14 : 20
    )
    .frame(width: side, height: side)
  }

  private func titles(_ song: QueueEntity, isInline: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(song.songName ?? "Unknown").font(.rowSubtitle.weight(.semibold))
      if !isInline {
        Text(song.artistName ?? "Unknown").font(.meta).foregroundStyle(palette.secondary)
      }
    }
    .lineLimit(1)
  }

  private var playButton: some View {
    Button(action: player.togglePlayback) {
      glyph(player.isPlaying ? "pause.fill" : "play.fill")
    }
    .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
  }

  private var nextButton: some View {
    Button {
      player.nextSong(userInitiated: true)
    } label: {
      glyph("forward.fill")
    }
    .accessibilityLabel("Next")
  }

  /// In a wide bar the button sits in its middle.
  private func playSomething(isWide: Bool) -> some View {
    Button {
      Task { await scene.playSomething() }
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "sparkles").foregroundStyle(palette.accent)
        Text("Play Something").font(.buttonLabel)
        if !isWide { Spacer(minLength: 0) }
        if player.isGeneratingMix { ProgressView() }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 16)
      .frame(maxHeight: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(player.isGeneratingMix)
  }

  private func glyph(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 20))
      .foregroundStyle(palette.text)
      .frame(width: 42, height: 42)
      .contentShape(Rectangle())
  }
}
