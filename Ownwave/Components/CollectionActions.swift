//
//  CollectionActions.swift
//  Ownwave
//

import SwiftUI

/// The compact button row of an album or playlist: Play, then round
/// buttons for Shuffle, Download, an album's heart and Pin, and under them
/// a note while a download runs or has failed.
struct CollectionActions: View {
  /// The album or playlist, with the songs its screen loaded.
  private let target: MenuTarget
  /// As the player and the download record take it.
  private let collection: Album
  private let tint: Color?
  /// What the device holds of a playlist, read by its screen, which
  /// compares it with the server's list too; an album's is read here.
  private let handed: CollectionDownload.Stored?
  /// The songs arriving are a playlist update's, not a first download's.
  private let isUpdating: Bool
  /// Loads the screen again after its download was removed.
  private let reload: () -> Void

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloads: DownloadSession
  @EnvironmentObject private var pins: PinStore
  @ObservedObject private var stars = StarStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @State private var own = CollectionDownload.Stored()

  /// In a wide column the row fits the screen's header column, Shuffle
  /// says its name and Download joins the ••• in the navigation bar.
  private var isWide: Bool { PageLayout.isWide(width) }

  /// Play takes the cover's tint.
  init(album: Album, tint: Color, reload: @escaping () -> Void) {
    target = .album(album)
    collection = album
    self.tint = tint
    handed = nil
    isUpdating = false
    self.reload = reload
  }

  init(
    playlist: Playlist, stored: CollectionDownload.Stored, isUpdating: Bool,
    reload: @escaping () -> Void
  ) {
    target = .playlist(playlist)
    collection = Album(from: playlist)
    tint = nil
    handed = stored
    self.isUpdating = isUpdating
    self.reload = reload
  }

  var body: some View {
    VStack(spacing: 18) {
      // Nothing to play until the screen has songs.
      PlayShuffle(tint: tint, hasSongs: !collection.songs.isEmpty) {
        scene.play(collection)
      } shuffle: {
        scene.shuffle(collection)
      } trailing: { size in
        if !isWide {
          downloadButton.buttonStyle(CircleButtonStyle(size: size, foreground: downloadColor))
        }
        if target.canLike { likeButton(size: size) }
        pinButton(size: size)
      }
      downloadNote
    }
    .toolbar {
      if isWide {
        ToolbarItem(placement: .topBarTrailing) {
          downloadButton.foregroundStyle(downloadColor)
        }
      }
    }
    .onAppear { refreshStored() }
    .onReceive(downloads.changes(of: collection.id)) { refreshStored() }
  }

  // MARK: - Like and Pin

  private var actions: MenuActions {
    MenuActions(player: app.player, pins: pins, stars: stars)
  }

  /// The menu's Like, with its answer.
  private func likeButton(size: CGFloat) -> some View {
    var isLiked = actions.isLiked(target)
    #if DEBUG
      if let shown = Self.debugShownLiked { isLiked = shown }
    #endif
    return Button {
      Task {
        if let text = await actions.perform(.like, on: target) { scene.show(text) }
      }
    } label: {
      Image(systemName: isLiked ? "heart.fill" : "heart")
    }
    .buttonStyle(CircleButtonStyle(size: size, foreground: isLiked ? .liked : nil))
    .accessibilityLabel(isLiked ? "Unlike" : "Like")
  }

  private func pinButton(size: CGFloat) -> some View {
    let isPinned = actions.isPinned(target) ?? false
    return Button {
      Task {
        if let text = await actions.perform(.pin, on: target) { scene.show(text) }
      }
    } label: {
      Image(systemName: isPinned ? "pin.fill" : "pin")
    }
    .buttonStyle(CircleButtonStyle(size: size, foreground: isPinned ? palette.accent : nil))
    .accessibilityLabel(isPinned ? "Unpin" : "Pin to Top")
  }

  // MARK: - Download

  /// A playlist's download is a snapshot that its screen updates, so songs
  /// added or matching since do not make it a partial download.
  private var downloadState: CollectionDownload.State {
    let isPlaylist = if case .playlist = target { true } else { false }
    return CollectionDownload.state(
      status: downloads.status(collectionId: collection.id), receiving: nil,
      stored: handed ?? own, songs: collection.songs, isPlaylist: isPlaylist,
      isUpdating: isUpdating)
  }

  /// The download control without its look, which the row and the
  /// navigation bar each give it.
  @ViewBuilder private var downloadButton: some View {
    let state = downloadState
    switch state {
    case .none:
      Button(action: download) { Image(systemName: "arrow.down.circle") }
        .accessibilityLabel("Download")
    case .partial:
      Menu {
        Button("Download", systemImage: "arrow.down.circle", action: download)
        removeButton
      } label: {
        Image(systemName: "arrow.down.circle")
      }
      .accessibilityLabel("Partly downloaded")
    case .failed:
      Menu {
        Button("Retry Download", systemImage: "arrow.clockwise", action: download)
        removeButton
      } label: {
        Image(systemName: "exclamationmark.circle")
      }
      .accessibilityLabel("Download failed")
    case .downloading(let percent), .updating(let percent), .receiving(let percent):
      Menu {
        Button("Cancel Download", systemImage: "xmark", role: .destructive) {
          // A playlist's update ends with its download.
          if case .playlist(let playlist) = target {
            scene.cancelDownload(of: playlist)
          } else {
            downloads.cancel(collectionId: collection.id)
          }
        }
      } label: {
        DownloadRing(percent: percent)
      }
      .accessibilityLabel("\(progressTitle(state)), \(percent) percent")
    case .done:
      Menu {
        removeButton
      } label: {
        Image(systemName: "checkmark.circle.fill")
      }
      .accessibilityLabel("Downloaded")
    }
  }

  private var removeButton: some View {
    Button("Remove Download", systemImage: "trash", role: .destructive) {
      albumViewModel.removeDownload(id: collection.id, removed: reload)
      refreshStored()
    }
  }

  private var downloadColor: Color {
    switch downloadState {
    case .none, .partial, .downloading, .updating, .receiving: palette.accent
    case .failed: .destructive
    case .done: .downloaded
    }
  }

  /// What songs on their way are called: an update's, or a download's.
  private func progressTitle(_ state: CollectionDownload.State) -> String {
    if case .updating = state { "Updating" } else { "Downloading" }
  }

  @ViewBuilder private var downloadNote: some View {
    let state = downloadState
    switch state {
    case .downloading(let percent), .updating(let percent), .receiving(let percent):
      note(
        progressTitle(state), detail: "\(percent)%", color: palette.accent,
        progress: Double(percent))
    case .failed:
      note(
        "Download failed", detail: "Tap download to retry", color: .destructive, progress: 100)
    case .none, .partial, .done:
      EmptyView()
    }
  }

  private func note(_ title: String, detail: String, color: Color, progress: Double) -> some View {
    VStack(spacing: 6) {
      HStack {
        Text(title).fontWeight(.semibold).foregroundStyle(color)
        Spacer()
        Text(detail).foregroundStyle(palette.secondary)
      }
      .font(.rowSubtitle)
      ProgressView(value: progress, total: 100).tint(color)
    }
    .card(horizontal: 14, vertical: 12)
  }

  private func download() {
    if case .playlist(let playlist) = target {
      scene.download(playlist)
    } else {
      scene.download(collection)
    }
  }

  private func refreshStored() {
    if handed == nil { own = CollectionDownload.Stored(collectionId: collection.id) }
  }
}

/// Play and Shuffle of an album's, a playlist's and an artist's screen:
/// Play filled, Shuffle round, or in a wide column named and as wide as a
/// header column, with what follows them on the row.
struct PlayShuffle<Trailing: View>: View {
  var tint: Color?
  /// Off while there is nothing to play: Play dims itself, and Shuffle is
  /// dimmed to match.
  var hasSongs = true
  let play: () -> Void
  let shuffle: () -> Void
  /// Takes the buttons' height.
  @ViewBuilder var trailing: (CGFloat) -> Trailing

  @Environment(\.contentWidth) private var width

  var body: some View {
    let isWide = PageLayout.isWide(width)
    let size: CGFloat = isWide ? 44 : 50
    HStack(spacing: 10) {
      Button(action: play) { Label("Play", systemImage: "play.fill") }
        .buttonStyle(FillButtonStyle(tint: tint, height: size))
        .disabled(!hasSongs)
      Group {
        if isWide {
          Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle") }
            .buttonStyle(PlatterButtonStyle(height: size))
        } else {
          Button(action: shuffle) { Image(systemName: "shuffle") }
            .buttonStyle(CircleButtonStyle(size: size))
            .accessibilityLabel("Shuffle")
        }
      }
      .disabled(!hasSongs)
      .opacity(hasSongs ? 1 : 0.45)
      trailing(size)
    }
    .frame(maxWidth: isWide ? PageLayout.headerColumn : .infinity)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension PlayShuffle where Trailing == EmptyView {
  init(play: @escaping () -> Void, shuffle: @escaping () -> Void) {
    self.init(play: play, shuffle: shuffle) { _ in EmptyView() }
  }
}

/// A running download in its round button: the share done as a ring
/// around a stop square, which opens Cancel.
private struct DownloadRing: View {
  let percent: Int

  @Environment(\.palette) private var palette

  var body: some View {
    ZStack {
      Circle().stroke(palette.hairline, lineWidth: 2.5)
      Circle()
        .trim(from: 0, to: CGFloat(percent) / 100)
        .stroke(palette.accent, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        .rotationEffect(.degrees(-90))
        .animation(.linear, value: percent)
      Image(systemName: "stop.fill").font(.system(size: 9))
    }
    .frame(width: 22, height: 22)
  }
}
