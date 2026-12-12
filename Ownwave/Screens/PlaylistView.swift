//
//  PlaylistView.swift
//  Ownwave
//

import SwiftUI

struct PlaylistView: View {
  let playlist: Playlist

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @EnvironmentObject private var downloads: DownloadSession
  @ObservedObject private var sync = PlaylistSync.shared
  // Redraw the songs' marks when one is liked or rated from its menu.
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase

  @StateObject private var loader = CollectionSongs()
  /// What the device holds of it, for the download control too.
  @State private var stored = CollectionDownload.Stored()

  /// As the server lists it now, so a rename or a rules edit shows here.
  private var current: Playlist {
    albumViewModel.current(playlist)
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
    let notice = notice(current)
    Group {
      if isWide {
        HeaderColumns {
          VStack(alignment: .leading, spacing: 0) {
            HeaderCover(
              cover: CoverArt(albumId: current.id, artId: current.artId, radius: 14),
              title: current.name)
            meta.padding(.top, 6)
            details(current, top: 10)
            actions(isUpdating: notice == .updating).padding(.top, 18)
            updateBanner(notice).padding(.top, 18)
          }
        } songs: {
          songs(current, notice: notice)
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
              details(current, top: 6)
            }
            actions(isUpdating: notice == .updating)
            updateBanner(notice)
            songs(current, notice: notice)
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
          ItemMenuItems(target: .playlist(loaded), isGone: isGone)
        } label: {
          Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
      }
    }
    .task(id: loader.reloads) {
      await loader.load { albumViewModel.loadSongs(of: current) }
      #if DEBUG
        Self.runDebugAction(scene: scene, playlist: loaded)
      #endif
    }
    // Saved again here or elsewhere: its songs may differ.
    .onChange(of: albumViewModel.songsStamp(of: current)) { loader.refresh() }
    // Back in front: a change made elsewhere meanwhile shows.
    .onChange(of: scenePhase) {
      guard $1 == .active else { return }
      albumViewModel.fetch(.playlists)
      loader.refreshIfStale()
    }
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

  /// "Smart · 25 songs · 1 h 38 min" for a smart playlist; one whose songs
  /// can be picked here ends in Edit playlist.
  @ViewBuilder private var meta: some View {
    let text = current.meta(loaded: loader.songs, isListed: loader.isListed)
    Group {
      // A playlist gone from the server has nothing left to change.
      if current.hasEditableSongs, !isGone {
        EditLink(text: text, link: "Edit playlist") { scene.editSongs(of: current) }
          .multilineTextAlignment(isWide ? .leading : .center)
          .lineLimit(2)
      } else {
        PlaylistLine(text: text, isSmart: current.isSmart).lineLimit(1)
      }
    }
    .font(.rowSubtitle)
    .foregroundStyle(palette.secondary)
  }

  /// A smart playlist's rules; why a playlist of the user's cannot be edited
  /// here; a note for a download whose playlist the server no longer has.
  /// Nothing, and no room taken, for any other playlist.
  @ViewBuilder private func details(_ current: Playlist, top: CGFloat) -> some View {
    let isKeptDownload = isGone && stored.hasRecord
    let note = current.editNote
    if current.isSmart || note != nil || isKeptDownload {
      let alignment: TextAlignment = isWide ? .leading : .center
      VStack(alignment: isWide ? .leading : .center, spacing: 6) {
        if let note {
          Text(note).multilineTextAlignment(alignment)
        } else if let rules = current.rules {
          SmartRulesText(playlist: current, rules: rules, isGone: isGone)
            .multilineTextAlignment(alignment)
        }
        if isKeptDownload {
          Text("No longer on your server. This download stays until you remove it.")
            .multilineTextAlignment(alignment)
        }
      }
      .font(.meta)
      .foregroundStyle(palette.secondary)
      .padding(.top, top)
    }
  }

  /// The download control's note says "Updating" while an update's songs
  /// arrive.
  private func actions(isUpdating: Bool) -> some View {
    CollectionActions(
      playlist: loaded, stored: stored, isUpdating: isUpdating, reload: loader.reload)
  }

  // MARK: - Update

  /// What the download says against the list: how it differs, or that an
  /// update's songs arrive.
  private func notice(_ current: Playlist) -> PlaylistSync.Notice? {
    sync.notice(
      for: playlist.id, isSmart: current.isSmart, listed: loader.isListed ? loader.songs : nil,
      here: download, status: downloads.status(collectionId: playlist.id))
  }

  /// "3 new · 2 removed", or "3 new · 2 no longer match" for a smart
  /// playlist, with Update.
  @ViewBuilder private func updateBanner(_ notice: PlaylistSync.Notice?) -> some View {
    if case .differs(let drift) = notice {
      HStack(spacing: 12) {
        // On one line, else a line each in a narrow column.
        ViewThatFits(in: .horizontal) {
          let text = drift.text(isSmart: current.isSmart)
          Text(text).fixedSize()
          VStack(alignment: .leading, spacing: 2) {
            ForEach(text.components(separatedBy: " · "), id: \.self) { Text($0) }
          }
        }
        Spacer(minLength: 0)
        Button {
          Task {
            await scene.update(current)
            // The list shown may be older than the one the update had.
            loader.refresh()
          }
        } label: {
          Text("Update").padding(.horizontal, 16)
        }
        .buttonStyle(FillButtonStyle(height: 34))
        .fixedSize()
      }
      .font(.rowSubtitle.weight(.medium))
      .foregroundStyle(palette.text)
      .frame(minHeight: 34)
      .card(horizontal: 14, vertical: 12)
    }
  }

  // MARK: - Songs

  @ViewBuilder private func songs(_ current: Playlist, notice: PlaylistSync.Notice?) -> some View {
    if !loader.songs.isEmpty {
      // Songs an update would bring or is bringing, while a download holds
      // the others; none during a first download.
      let download = notice == nil ? nil : download
      TrackList {
        // A playlist can hold a song twice.
        ForEach(Array(loader.songs.enumerated()), id: \.offset) { index, song in
          PlaylistTrackRow(
            song: song, marks: player.marks(of: song),
            menu: .song(song, context: current.name, isFromPlaylist: true),
            isNew: download.map { !$0.contains(song.mediaFileId) } ?? false
          ) {
            scene.play(Album(from: loaded), startingAt: index)
          }
        }
      }
    } else if loader.isListed {
      VStack(spacing: 0) {
        StateView(kind: .empty(current.emptyText), systemImage: glyph(current))
        if current.hasEditableRules {
          EmptyPlaylistButton(title: "Edit Rules", playlist: current)
        } else if current.hasEditableSongs {
          EmptyPlaylistButton(title: "Add Songs", playlist: current)
        }
      }
    } else if loader.isLoading {
      StateView(kind: .loading)
    } else if loader.isUnavailable {
      StateView(kind: .empty(CollectionSongs.unavailableText), systemImage: glyph(current))
    }
  }

  private func glyph(_ playlist: Playlist) -> String {
    playlist.isSmart ? Glyph.smartPlaylist : Glyph.playlist
  }

  // MARK: - Download

  /// Its download as the screen compares it with the list: the songs here
  /// under its record, which an update follows; none without it.
  private var download: Set<String> {
    #if DEBUG
      if let debug = Self.debugDownload(of: loader.songs) { return debug }
    #endif
    return stored.hasRecord ? stored.ids : []
  }

  private func refreshDownload() {
    stored = CollectionDownload.Stored(collectionId: playlist.id)
    leaveIfGone()
  }

  /// A playlist deleted on the server leaves its screen, unless its download
  /// stays here.
  private func leaveIfGone() {
    if isGone, !stored.hasRecord { dismiss() }
  }
}

extension Playlist {
  /// Why the playlist cannot be changed here; nil when it can, and while
  /// its owner is not known.
  fileprivate var editNote: String? {
    guard isOwned else {
      let isKnown = AuthService.shared.signedInUserId != nil && !ownerId.isEmpty
      return isKnown && !ownerName.isEmpty
        ? "Shared by \(ownerName). Only its owner can change it." : nil
    }
    if isImported { return "Imported from a file on your server. Edit it there." }
    if let rules, rules.tree == nil {
      return "Made in another app. Its rules cannot be changed here."
    }
    return nil
  }
}

/// A smart playlist's rules in a line or a few, ending in Edit rules where
/// they can be changed here.
private struct SmartRulesText: View {
  let playlist: Playlist
  let rules: SmartRules
  /// The server no longer has it: its rules can only be read.
  let isGone: Bool

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel

  var body: some View {
    let summary = rules.summary { id in albumViewModel.playlists.first { $0.id == id }?.name }
    if playlist.hasEditableRules, !isGone {
      EditLink(text: summary, link: "Edit rules") { scene.editRules(of: playlist) }
    } else {
      Text(summary)
    }
  }
}

/// A line about a playlist ending in a link to its editor, in the accent;
/// offline the words stay in the text without the link.
private struct EditLink: View {
  let text: String
  let link: String
  let edit: () -> Void

  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette

  /// Opens the editor from the link in the text.
  private static let editURL = URL(string: "ownwave-edit-playlist:")!

  var body: some View {
    Text(attributed)
      .environment(
        \.openURL,
        OpenURLAction { url in
          guard url == Self.editURL else { return .systemAction }
          edit()
          return .handled
        })
  }

  private var attributed: AttributedString {
    var edit = AttributedString(link)
    if connectivity.canReachServer {
      edit.link = Self.editURL
      edit.foregroundColor = palette.accent
    }
    return AttributedString(text + " · ") + edit
  }
}

/// Under a playlist without songs: Edit Rules for a smart one, Add Songs
/// for one of picked songs; offline it waits.
private struct EmptyPlaylistButton: View {
  let title: String
  let playlist: Playlist

  @EnvironmentObject private var scene: SceneModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared

  var body: some View {
    Button(title) {
      if playlist.isSmart {
        scene.editRules(of: playlist)
      } else {
        scene.editSongs(of: playlist, adding: true)
      }
    }
    .buttonStyle(PlatterButtonStyle(height: 44))
    .frame(maxWidth: 200)
    .disabled(!connectivity.canReachServer)
  }
}

/// A playlist song: its cover, the title with a waveform in the accent
/// while it plays, the artist, its marks, its length and the ••• menu.
private struct PlaylistTrackRow: View {
  let song: Song
  let marks: [SongMark]
  let menu: MenuTarget
  /// A song that the playlist's download does not hold yet.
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
      SongMarks(marks: marks)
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
