//
//  PlaylistView.swift
//  Ownwave
//

import SwiftUI

struct PlaylistView: View {
  let playlist: Playlist

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloads: DownloadSession
  @ObservedObject private var sync = PlaylistSync.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width
  @Environment(\.dismiss) private var dismiss

  @StateObject private var loader = CollectionSongs()
  /// The media ids of its songs on the device; nil while it has no
  /// download here.
  @State private var stored: Set<String>?

  /// As the server lists it now, so a rename or a rules edit shows here.
  private var current: Playlist {
    albumViewModel.playlists.first { $0.id == playlist.id } ?? playlist
  }

  /// The playlist with the songs shown, for downloading and the menu.
  private var loaded: Playlist {
    var loaded = current
    loaded.songs = loader.songs
    return loaded
  }

  private var isWide: Bool { PageLayout.isWide(width) }

  /// The server's list of playlists, loaded this session, no longer has it.
  private var isGone: Bool {
    albumViewModel.state(.playlists).loadedAt != nil
      && !albumViewModel.playlists.contains { $0.id == playlist.id }
  }

  var body: some View {
    let current = current
    Group {
      if isWide {
        HeaderColumns {
          VStack(alignment: .leading, spacing: 0) {
            HeaderCover(
              cover: CoverArt(albumId: current.id, artId: current.artId, radius: 14),
              title: current.name)
            meta.padding(.top, 6)
            details(current).padding(.top, 10)
            actions.padding(.top, 18)
            updateBanner.padding(.top, 18)
          }
        } songs: {
          songs(current)
        }
      } else {
        ScrollView {
          VStack(spacing: 18) {
            CoverArt(albumId: current.id, artId: current.artId, radius: 24)
              .frame(width: 216, height: 216)
              .shadow(color: .black.opacity(0.35), radius: 20, y: 18)
            VStack(spacing: 4) {
              Text(current.name)
                .font(.heroTitle)
                .multilineTextAlignment(.center)
              meta
              details(current).padding(.top, 6)
            }
            actions
            updateBanner
            songs(current)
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
    .task(id: loader.reloads) {
      await loader.load { albumViewModel.loadSongs(of: current) }
      #if DEBUG
        runDebugAction()
      #endif
    }
    // What the server builds it from changed.
    .onChange(of: current.rules) { loader.reload() }
    .onChange(of: current.updatedAt) { loader.reload() }
    .onAppear { refreshDownload() }
    .onChange(of: isGone) { leaveIfGone() }
    .onReceive(downloads.downloadFinished) { id in
      guard id == playlist.id else { return }
      refreshDownload()
      // Once, when its last song is here: the list then shows the files.
      if downloads.status(collectionId: id) == .idle { loader.reload() }
    }
    .onReceive(downloads.songsRemoved) { id in
      guard id == playlist.id else { return }
      refreshDownload()
      loader.reload()
    }
    .onReceive(downloads.downloadsRemoved) { refreshDownload() }
  }

  /// "Smart · 25 songs · 1 h 38 min" for a smart playlist.
  private var meta: some View {
    let meta = current.meta(loaded: loader.songs)
    return PlaylistLine(
      text: current.isSmart ? "Smart" + meta.dropFirst("Playlist".count) : meta,
      isSmart: current.isSmart
    )
    .font(.rowSubtitle)
    .foregroundStyle(palette.secondary)
    .lineLimit(1)
  }

  /// A smart playlist's rules, and why they cannot be edited here; a note
  /// for a download whose playlist the server no longer has.
  @ViewBuilder private func details(_ current: Playlist) -> some View {
    let alignment: TextAlignment = isWide ? .leading : .center
    VStack(alignment: isWide ? .leading : .center, spacing: 6) {
      if let rules = current.rules {
        SmartRulesText(playlist: current, rules: rules).multilineTextAlignment(alignment)
      }
      if isGone, stored != nil {
        Text("No longer on your server. This download stays until you remove it.")
          .multilineTextAlignment(alignment)
      }
    }
    .font(.meta)
    .foregroundStyle(palette.secondary)
  }

  private var actions: some View {
    CollectionActions(playlist: loaded, reload: loader.reload)
  }

  // MARK: - Update

  /// How its download differs from the songs that match now: for a smart
  /// playlist with a download, once the server gave its list.
  private var drift: PlaylistSync.Drift? {
    guard current.isSmart, let download, loader.isListed else { return nil }
    let drift = PlaylistSync.Drift(server: loader.songs.map(\.mediaFileId), here: download)
    return drift.isEmpty ? nil : drift
  }

  /// "3 new · 2 no longer match" with Update, or "Updating" while the songs
  /// of an update arrive.
  @ViewBuilder private var updateBanner: some View {
    let status = downloads.status(collectionId: playlist.id)
    // A song that failed for good ends the wait: Update asks again. A first
    // download is no update, and its own button shows how far it is.
    let isUpdating = sync.isPending(playlist.id) && status != .failed
    let drift = status == .idle || status == .failed ? drift : nil
    if isUpdating || drift != nil {
      HStack(spacing: 12) {
        if isUpdating {
          Text("Updating")
          Spacer(minLength: 0)
          ProgressView()
        } else if let drift {
          let parts = [(drift.new, "new"), (drift.gone, "no longer match")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
          // On one line, else a line each in a narrow column.
          ViewThatFits(in: .horizontal) {
            Text(parts.joined(separator: " · ")).fixedSize()
            VStack(alignment: .leading, spacing: 2) {
              ForEach(parts, id: \.self) { Text($0) }
            }
          }
          Spacer(minLength: 0)
          Button {
            scene.update(current)
          } label: {
            Text("Update").padding(.horizontal, 16)
          }
          .buttonStyle(FillButtonStyle(height: 34))
          .fixedSize()
        }
      }
      .font(.rowSubtitle.weight(.medium))
      .foregroundStyle(palette.text)
      .frame(minHeight: 34)
      .card(horizontal: 14, vertical: 12)
    }
  }

  // MARK: - Songs

  @ViewBuilder private func songs(_ current: Playlist) -> some View {
    if !loader.songs.isEmpty {
      // Songs an update would bring, while a download holds the others.
      let download = current.isSmart ? download : nil
      TrackList {
        // A playlist can hold a song twice.
        ForEach(Array(loader.songs.enumerated()), id: \.offset) { index, song in
          PlaylistTrackRow(
            song: song, menu: .song(song, context: current.name, isFromPlaylist: true),
            isNew: download.map { !$0.contains(song.mediaFileId) } ?? false
          ) {
            scene.play(Album(from: loaded), startingAt: index)
          }
        }
      }
    } else if current.isSmart, loader.isListed {
      VStack(spacing: 0) {
        StateView(kind: .empty("No songs match these rules"), systemImage: Glyph.smartPlaylist)
        if current.hasEditableRules {
          EditRulesButton(playlist: current)
        }
      }
    }
  }

  // MARK: - Download

  /// Its download as the screen compares it with the list.
  private var download: Set<String>? {
    #if DEBUG
      if let debug = Self.debugDownload(of: loader.songs) { return debug }
    #endif
    return stored
  }

  private func refreshDownload() {
    let id = playlist.id
    stored =
      DownloadStore.hasRecord(collectionId: id)
      ? DownloadStore.downloadedMediaFileIds(collectionId: id) : nil
    leaveIfGone()
  }

  /// A playlist deleted on the server leaves its screen, unless its download
  /// stays here.
  private func leaveIfGone() {
    if isGone, stored == nil { dismiss() }
  }
}

/// A smart playlist's rules in a line or a few, ending in Edit rules where
/// they can be changed here, else the reason they cannot.
private struct SmartRulesText: View {
  let playlist: Playlist
  let rules: SmartRules

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette

  /// Opens the editor from the link in the text.
  private static let editURL = URL(string: "ownwave-edit-rules:")!

  var body: some View {
    if let note {
      Text(note)
    } else {
      Text(text)
        .environment(
          \.openURL,
          OpenURLAction { url in
            guard url == Self.editURL else { return .systemAction }
            scene.editRules(of: playlist)
            return .handled
          })
    }
  }

  /// Why rules the editor could change are not changed here; nothing for
  /// someone else's playlist.
  private var note: String? {
    guard !playlist.hasEditableRules else { return nil }
    if playlist.isImported { return "Imported from a file on your server." }
    if playlist.isOwned, rules.tree == nil {
      return "Made in another app. Its rules cannot be changed here."
    }
    return nil
  }

  private var text: AttributedString {
    var text = AttributedString(
      rules.summary { id in albumViewModel.playlists.first { $0.id == id }?.name })
    guard playlist.hasEditableRules else { return text }
    var edit = AttributedString("Edit rules")
    // Offline it stays in the text, without the link.
    if connectivity.canReachServer {
      edit.link = Self.editURL
      edit.foregroundColor = palette.accent
    }
    text += AttributedString(" · ") + edit
    return text
  }
}

/// Edit Rules under a smart playlist that no song matches; offline it waits.
private struct EditRulesButton: View {
  let playlist: Playlist

  @EnvironmentObject private var scene: SceneModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared

  var body: some View {
    Button("Edit Rules") { scene.editRules(of: playlist) }
      .buttonStyle(PlatterButtonStyle(height: 44))
      .frame(maxWidth: 200)
      .disabled(!connectivity.canReachServer)
  }
}

/// A playlist song: its cover, the title with a waveform in the accent
/// while it plays, the artist, its length and the ••• menu.
private struct PlaylistTrackRow: View {
  let song: Song
  let menu: MenuTarget
  /// A song of a smart playlist that its download does not hold yet.
  var isNew = false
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
      if isNew {
        Text("New").capsLabel().foregroundStyle(palette.accent)
      }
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

#if DEBUG
  extension PlaylistView {
    /// FLO_DEBUG_SMART_DRIFT=<new>:<gone>: the download as if it lacked the
    /// first <new> songs listed and held <gone> songs that left.
    fileprivate static func debugDownload(of songs: [Song]) -> Set<String>? {
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_SMART_DRIFT"] else {
        return nil
      }
      let counts = value.split(separator: ":").compactMap { Int($0) }
      guard counts.count == 2 else { return nil }
      return Set(songs.dropFirst(counts[0]).map(\.mediaFileId))
        .union((0..<counts[1]).map { "gone-\($0)" })
    }

    /// FLO_DEBUG_SMART_ACTION=download|update: taps Download or Update once
    /// the songs are loaded.
    fileprivate func runDebugAction() {
      switch ProcessInfo.processInfo.environment["FLO_DEBUG_SMART_ACTION"] {
      case "download": scene.download(loaded)
      case "update": scene.update(current)
      default: break
      }
    }
  }
#endif
