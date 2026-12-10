//
//  PlaylistEditor.swift
//  Ownwave
//

import SwiftUI

/// The editor of a playlist of picked songs, new or the server's: the name,
/// Add Songs, and the songs, each removed or moved on its own. Nothing is
/// sent before Save, which sends the name and the whole list at once.
struct PlaylistEditor: View {
  /// One song in the draft. A playlist can hold a song more than once, and
  /// each copy moves and goes on its own.
  struct Entry: Identifiable {
    let id = UUID()
    let song: Song
  }

  /// What this editor pushes inside its sheet; the smart one's is
  /// `EditorRoute`.
  enum Route: Hashable {
    case addSongs
  }

  let editing: SceneModel.PlaylistEditing
  /// The playlist whose songs are edited; nil for a new one.
  let playlist: Playlist?
  /// Add Songs opens by itself once the songs are read.
  var opensSearch = false
  /// Shows a playlist just created.
  let opened: (Playlist) -> Void

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albums: AlbumViewModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width
  // Not private: the debug launch hook fills and saves a draft.
  @State var name: String
  @State var entries: [Entry] = []
  /// The songs the draft started from, by id; nil until an existing
  /// playlist's were read.
  @State var loadedIds: [String]?
  @State private var loadFailed = false
  @State var path: [Route] = []
  @FocusState private var isNameFocused: Bool

  init(
    _ playlist: Playlist?, editing: SceneModel.PlaylistEditing, opensSearch: Bool = false,
    opened: @escaping (Playlist) -> Void
  ) {
    self.playlist = playlist
    self.opensSearch = opensSearch
    self.editing = editing
    self.opened = opened
    _name = State(initialValue: playlist?.name ?? "")
    _loadedIds = State(initialValue: playlist == nil ? [] : nil)
  }

  private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var songIds: [String] { entries.map(\.song.playbackID) }
  private var isChanged: Bool {
    name != (playlist?.name ?? "") || loadedIds.map { $0 != songIds } == true
  }

  /// Why Save is off, said under the form. A playlist without songs saves.
  private var saveHint: String? {
    if !connectivity.canReachServer { return .notAvailableOffline }
    if loadedIds == nil { return loadFailed ? "Load the songs to save." : "Loading the songs." }
    if trimmedName.isEmpty { return "Name the playlist to save." }
    return nil
  }

  var body: some View {
    EditorSheet(
      editing: editing, title: playlist == nil ? "New Playlist" : "Edit Playlist", path: $path,
      isChanged: isChanged, saveHint: saveHint, save: save
    ) {
      // The name and Add Songs sit in the songs' header: a list row would
      // clip them to its own corners.
      List {
        Section {
          songs
        } header: {
          VStack(alignment: .leading, spacing: 18) {
            EditorSection("Name") {
              EditorTextField(title: "Name", text: $name, focus: $isNameFocused)
                .submitLabel(.done)
            }
            addSongs
            Text(loadedIds == nil ? "Songs" : "Songs · \(entries.count)")
              .capsLabel()
              .foregroundStyle(palette.secondary)
              .padding(.horizontal, 4)
              .accessibilityAddTraits(.isHeader)
          }
          .font(.body)
          .foregroundStyle(palette.text)
          .textCase(nil)
          .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
        } footer: {
          if let saveHint {
            SaveHint(saveHint)
              .listRowInsets(EdgeInsets(top: 18, leading: 0, bottom: 0, trailing: 0))
          }
        }
      }
      .listStyle(.insetGrouped)
      .contentMargins(.horizontal, PageLayout.margin(width), for: .scrollContent)
      .contentMargins(.top, 12, for: .scrollContent)
      .scrollContentBackground(.hidden)
      // The drag handles always show; rows are removed by their own button.
      .environment(\.editMode, .constant(.active))
      .scrollDismissesKeyboard(.interactively)
    } destination: { route in
      switch route {
      case .addSongs: SongPicker(draft: $entries)
      }
    }
    .task {
      if playlist == nil { isNameFocused = true }
      await load()
    }
    #if DEBUG
      .task { await runDebugHooks() }
    #endif
  }

  /// Above the songs, so a long playlist does not hide it.
  private var addSongs: some View {
    Button {
      path.append(.addSongs)
    } label: {
      HStack(spacing: 14) {
        Image(systemName: "plus").font(.system(size: 20, weight: .medium))
        Text("Add Songs")
        Spacer(minLength: 8)
        Chevron()
      }
      .foregroundStyle(palette.accent)
      .frame(minHeight: 50)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .card(horizontal: 16, vertical: 0)
    // A song added before the playlist's own are read could be one it has.
    .disabled(loadedIds == nil)
    .opacity(loadedIds == nil ? 0.45 : 1)
  }

  @ViewBuilder private var songs: some View {
    if loadedIds == nil {
      if loadFailed {
        HStack {
          Text("Could not load the songs.").foregroundStyle(palette.secondary)
          Spacer(minLength: 8)
          Button("Try Again") { Task { await load() } }
            .buttonStyle(.borderless)
            .foregroundStyle(palette.accent)
        }
        .frame(minHeight: 50)
        .songRow(palette)
      } else {
        ProgressView().frame(maxWidth: .infinity, minHeight: 80).songRow(palette)
      }
    } else if entries.isEmpty {
      VStack(spacing: 6) {
        Text("No songs yet").font(.rowTitle).foregroundStyle(palette.text)
        Text("Add songs here, or later with Add to Playlist in any song’s or album’s menu.")
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
      }
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 22)
      .songRow(palette)
    } else {
      ForEach(entries) { entry in
        row(entry).songRow(palette)
      }
      .onMove { entries.move(fromOffsets: $0, toOffset: $1) }
      .deleteDisabled(true)
    }
  }

  private func row(_ entry: Entry) -> some View {
    let song = entry.song
    // A wide sheet has room for the album, which tells two versions apart.
    let subtitle =
      EditorLayout.isOneLine(width)
      ? [song.artist, song.albumName].filter { !$0.isEmpty }.joined(separator: " · ")
      : song.artist
    return HStack(spacing: 12) {
      Button {
        withAnimation { entries.removeAll { $0.id == entry.id } }
      } label: {
        Image(systemName: "minus.circle")
          .font(.system(size: 20))
          .foregroundStyle(palette.secondary)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Remove \(song.title)")
      ItemRow(
        art: .cover(albumId: song.albumId), title: song.title, subtitle: subtitle, artSize: 40)
    }
  }

  /// Reads an existing playlist's songs from the server.
  private func load() async {
    guard let playlist, loadedIds == nil else { return }
    loadFailed = false
    do {
      let songs = try await LibraryAPI.getSongsByPlaylist(id: playlist.id)
      entries = songs.map { Entry(song: $0) }
      loadedIds = songs.map(\.playbackID)
      if opensSearch, path.isEmpty { path = [.addSongs] }
    } catch {
      loadFailed = true
    }
  }

  /// Creates the playlist and shows it, or saves the one edited, its songs
  /// only when they changed; a failure keeps the sheet.
  func save() async throws {
    guard saveHint == nil else { return }
    let songs = entries.map(\.song)
    if let playlist {
      _ = try await albums.save(
        playlist, name: trimmedName, songs: songIds == loadedIds ? nil : songs)
      scene.closeEditor(editing)
    } else {
      let created = try await albums.createPlaylist(name: trimmedName, songs: songs)
      // Not over whatever replaced the sheet meanwhile.
      if scene.closeEditor(editing) { opened(created) }
    }
  }
}

extension View {
  /// A row of the songs' platter.
  fileprivate func songRow(_ palette: Palette) -> some View {
    listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
      .listRowBackground(palette.surface)
      .listRowSeparatorTint(palette.hairline)
  }
}
