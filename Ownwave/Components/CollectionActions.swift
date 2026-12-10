//
//  CollectionActions.swift
//  Ownwave
//

import SwiftUI

/// The compact button row of an album or playlist: Play, then round
/// buttons for Shuffle, Download and Pin, and under them a note while a
/// download runs or has failed.
struct CollectionActions: View {
  /// The album or playlist, with the songs its screen loaded.
  private let target: MenuTarget
  /// As the player and the download record take it.
  private let collection: Album
  private let tint: Color?
  /// The songs arriving are a playlist update's, not a first download's.
  private let isUpdating: Bool
  /// Loads the screen again after its download was removed.
  private let reload: () -> Void

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloads: DownloadSession
  @EnvironmentObject private var pins: PinStore
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @State private var downloadedIds: Set<String> = []

  /// In a wide column the row fits the screen's header column, Shuffle
  /// says its name and Download joins the ••• in the navigation bar.
  private var isWide: Bool { PageLayout.isWide(width) }
  private var size: CGFloat { isWide ? 44 : 50 }

  /// Play takes the cover's tint.
  init(album: Album, tint: Color, reload: @escaping () -> Void) {
    target = .album(album)
    collection = album
    self.tint = tint
    isUpdating = false
    self.reload = reload
  }

  init(playlist: Playlist, isUpdating: Bool, reload: @escaping () -> Void) {
    target = .playlist(playlist)
    collection = Album(from: playlist)
    tint = nil
    self.isUpdating = isUpdating
    self.reload = reload
  }

  var body: some View {
    VStack(spacing: 18) {
      HStack(spacing: 10) {
        // Nothing to play until the screen has songs.
        let hasSongs = !collection.songs.isEmpty
        Button {
          scene.play(collection)
        } label: {
          Label("Play", systemImage: "play.fill")
        }
        .buttonStyle(FillButtonStyle(tint: tint, height: size))
        .disabled(!hasSongs)
        // Dimmed as Play's style dims itself.
        shuffleButton.disabled(!hasSongs).opacity(hasSongs ? 1 : 0.45)
        if !isWide {
          downloadButton.buttonStyle(CircleButtonStyle(size: size, foreground: downloadColor))
        }
        pinButton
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
    .onAppear { refreshDownloadState() }
    .onReceive(downloads.downloadFinished) { id in
      if id == collection.id { refreshDownloadState() }
    }
    .onReceive(downloads.songsRemoved) { id in
      if id == collection.id { refreshDownloadState() }
    }
    // An emptied playlist's update takes its whole download.
    .onReceive(downloads.downloadsRemoved) { refreshDownloadState() }
  }

  @ViewBuilder private var shuffleButton: some View {
    let shuffle = { scene.shuffle(collection) }
    if isWide {
      Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle") }
        .buttonStyle(PlatterButtonStyle(height: size))
    } else {
      Button(action: shuffle) { Image(systemName: "shuffle") }
        .buttonStyle(CircleButtonStyle(size: size))
        .accessibilityLabel("Shuffle")
    }
  }

  // MARK: - Pin

  private var actions: MenuActions {
    MenuActions(player: app.player, pins: pins, stars: StarStore.shared)
  }

  private var pinButton: some View {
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

  private enum DownloadState: Equatable {
    case none
    /// Some of its songs are on the device, not all.
    case partial
    case downloading(percent: Int)
    case failed, done
  }

  /// As the watch's download control: an interrupted album download leaves
  /// some songs behind, offers the rest and can be removed.
  private var downloadState: DownloadState {
    switch downloads.status(collectionId: collection.id) {
    case .downloading(let percent): return .downloading(percent: percent)
    case .failed: return .failed
    case .idle: break
    }
    // A playlist's download is a snapshot that its screen updates, so songs
    // added or matching since do not make it a missing download.
    if case .playlist = target, !downloadedIds.isEmpty { return .done }
    // Unknown until the songs are loaded.
    guard !collection.songs.isEmpty else { return .none }
    let missing = collection.songs.contains { !downloadedIds.contains($0.playbackID) }
    return !missing ? .done : downloadedIds.isEmpty ? .none : .partial
  }

  /// The download control without its look, which the row and the
  /// navigation bar each give it.
  @ViewBuilder private var downloadButton: some View {
    switch downloadState {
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
    case .downloading(let percent):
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
      .accessibilityLabel("\(isUpdating ? "Updating" : "Downloading"), \(percent) percent")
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
      refreshDownloadState()
    }
  }

  private var downloadColor: Color {
    switch downloadState {
    case .none, .partial, .downloading: palette.accent
    case .failed: .destructive
    case .done: .downloaded
    }
  }

  @ViewBuilder private var downloadNote: some View {
    switch downloadState {
    case .downloading(let percent):
      note(
        isUpdating ? "Updating" : "Downloading", detail: "\(percent)%", color: palette.accent,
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

  private func refreshDownloadState() {
    downloadedIds = DownloadStore.downloadedMediaFileIds(collectionId: collection.id)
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
