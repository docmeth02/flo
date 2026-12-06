//
//  PlaylistPicker.swift
//  Ownwave
//

import SwiftUI

extension View {
  /// Add to Playlist's sheet for the window's `scene.adding`, presented here
  /// while `isOnTop`: a sheet under Now Playing's cover could not show.
  func playlistPicker(isOnTop: Bool) -> some View {
    modifier(PlaylistPickerSheet(isOnTop: isOnTop))
  }
}

private struct PlaylistPickerSheet: ViewModifier {
  let isOnTop: Bool

  @EnvironmentObject private var scene: SceneModel

  func body(content: Content) -> some View {
    content.sheet(
      item: Binding {
        isOnTop ? scene.adding : nil
      } set: {
        if $0 == nil, isOnTop { scene.adding = nil }
      }
    ) { addition in
      // The editor's sheet size.
      PlaylistPicker(addition: addition)
        .measuresContentWidth()
        .presentationSizing(.form)
    }
  }
}

/// Add to Playlist: New Playlist… first, then the playlists whose songs can
/// be picked here. It asks its own questions, the songs a playlist holds
/// already and a new playlist's name, so nothing presents under it. One
/// read or write runs at a time; afterwards the user stays where they were.
struct PlaylistPicker: View {
  let addition: SceneModel.PlaylistAddition

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albums: AlbumViewModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette
  @AppStorage(PlaylistOrder.storageKey) private var playlistOrder = PlaylistOrder.initial
  // The last sort, so a redraw sorts again only when the list or order changed.
  @State private var playlistSort = SortMemo<PlaylistOrder>()

  /// The row whose read or write runs: a playlist's id, or `newRow`.
  @State private var busyRow: String?
  /// The write was sent, so Cancel can no longer take it back.
  @State private var isWriting = false
  @State private var work: Task<Void, Never>?
  /// The songs added, once read: an album's are asked for on the first pick.
  @State private var songs: [Song]?
  // Not private: the debug launch hook asks the name and picks a playlist.
  @State var asksName = false
  @State private var name: String
  @State private var duplicates: Duplicates?
  /// The question's title, kept while it closes.
  @State private var duplicatesTitle = ""

  private static let newRow = "new"

  init(addition: SceneModel.PlaylistAddition) {
    self.addition = addition
    _name = State(initialValue: addition.suggestedName)
  }

  /// The listed playlists that can take songs, in the Library's order.
  private var playlists: [Playlist] {
    playlistSort.sorted(albums.playlists, by: playlistOrder).filter(\.hasEditableSongs)
  }

  private var isOffline: Bool { !connectivity.canReachServer }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          ItemRow(
            art: .cover(albumId: addition.coverAlbumId), title: addition.title,
            subtitle: addition.detail, artSize: 46
          )
          .padding(.horizontal, 4)
          rows
          footnote
        }
        .pageMargins()
        .padding(.vertical, 12)
      }
      .navigationTitle("Add to Playlist")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") {
            work?.cancel()
            close()
          }
          .disabled(isWriting)
        }
      }
      .containerBackground(palette.background, for: .navigation)
    }
    .interactiveDismissDisabled(isWriting)
    .toastOverlay(scene.toast, bottom: 16)
    .alert("New Playlist", isPresented: $asksName) {
      TextField("Name", text: $name)
      Button("Cancel", role: .cancel) {}
      Button("Create") { create() }
        .disabled(trimmedName.isEmpty)
    } message: {
      Text(addition.detail)
    }
    .alert(
      duplicatesTitle,
      isPresented: Binding {
        duplicates != nil
      } set: {
        if !$0 { duplicates = nil }
      },
      presenting: duplicates
    ) { asked in
      if !asked.new.isEmpty {
        Button(asked.addNewTitle) { add(asked.new, to: asked.playlist) }
      }
      Button(asked.addAllTitle) { add(asked.all, to: asked.playlist) }
      Button("Cancel", role: .cancel) {}
    } message: { asked in
      Text(asked.message)
    }
    .onAppear { albums.fetch(.playlists) }
    #if DEBUG
      .task { await runDebugHooks() }
    #endif
  }

  private var rows: some View {
    let playlists = playlists
    return LazyPlatter(count: playlists.count + 1) {
      Button {
        asksName = true
      } label: {
        NewItemLabel(title: "New Playlist…") { spinner(for: Self.newRow) }
      }
      .platterRow(0)
      ForEach(Array(playlists.enumerated()), id: \.element.id) { index, playlist in
        Button {
          pick(playlist)
        } label: {
          PlaylistRow(playlist: playlist) { spinner(for: playlist.id) }
        }
        .platterRow(index + 1)
      }
    }
    .buttonStyle(.plain)
    .disabled(busyRow != nil || isOffline)
    .opacity(isOffline ? 0.45 : 1)
  }

  @ViewBuilder private func spinner(for row: String) -> some View {
    if busyRow == row { ProgressView() }
  }

  /// Why smart playlists are missing, while there are any; offline why
  /// nothing can be picked.
  @ViewBuilder private var footnote: some View {
    Group {
      if isOffline {
        Text(String.notAvailableOffline).frame(maxWidth: .infinity)
      } else if albums.playlists.contains(where: \.isSmart) {
        Label {
          Text("Smart playlists pick their own songs and are not listed.")
        } icon: {
          Image(systemName: Glyph.smartPlaylist)
        }
        .padding(.horizontal, 4)
      }
    }
    .font(.meta)
    .foregroundStyle(palette.secondary)
  }

  private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

  // MARK: - Adding

  /// What the user is asked when the playlist holds some of the songs.
  private struct Duplicates {
    let playlist: Playlist
    let all: [Song]
    /// Those the playlist does not hold, each once.
    let new: [Song]
    /// How many of `all` it holds.
    let held: Int

    var message: String {
      if all.count == 1 { return "“\(all[0].title)” is already in this playlist." }
      if new.isEmpty { return "All \(all.count) songs are already in this playlist." }
      return "\(held) of these \(all.count) songs \(held == 1 ? "is" : "are") already in this "
        + "playlist."
    }

    var addNewTitle: String { "Add \(new.count) New \(new.count == 1 ? "Song" : "Songs")" }
    var addAllTitle: String { all.count == 1 ? "Add Anyway" : "Add All \(all.count)" }
  }

  /// An album the server lists without songs.
  private struct NoSongs: Error {}

  /// Reads the playlist's songs and adds those of the addition, asking first
  /// when it holds some of them already. Not private: the debug launch hook
  /// picks a playlist.
  func pick(_ playlist: Playlist) {
    run(playlist.id) {
      let songs = try await resolvedSongs()
      let held = try await LibraryAPI.getSongsByPlaylist(id: playlist.id)
      try Task.checkCancellation()
      let new = Playlist.newSongs(in: songs, notIn: held)
      let heldIds = Set(held.map(\.playbackID))
      let heldCount = songs.filter { heldIds.contains($0.playbackID) }.count
      if heldCount == 0 {
        try await write { try await albums.add(songs, to: playlist) }
        finish(added: songs.count, to: playlist.name)
      } else {
        busyRow = nil
        duplicatesTitle = "Already in “\(playlist.name)”"
        duplicates = Duplicates(playlist: playlist, all: songs, new: new, held: heldCount)
      }
    } failed: {
      "Could not add to the playlist"
    }
  }

  private func add(_ songs: [Song], to playlist: Playlist) {
    run(playlist.id) {
      try await write { try await albums.add(songs, to: playlist) }
      finish(added: songs.count, to: playlist.name)
    } failed: {
      "Could not add to the playlist"
    }
  }

  /// A new playlist of the songs as they are, repeats included. A failure
  /// keeps the name for the next try.
  private func create() {
    let name = trimmedName
    guard !name.isEmpty else { return }
    run(Self.newRow) {
      let songs = try await resolvedSongs()
      try await write { _ = try await albums.createPlaylist(name: name, songs: songs) }
      finish(added: songs.count, to: name)
    } failed: {
      "Could not create the playlist"
    }
  }

  /// Runs `step` with `row` busy; a failure frees the rows and says
  /// `failure()`, or that the server cannot be reached.
  private func run(
    _ row: String, _ step: @escaping @MainActor () async throws -> Void,
    failed failure: @escaping () -> String
  ) {
    guard busyRow == nil else { return }
    busyRow = row
    work = Task {
      do {
        try await step()
      } catch {
        busyRow = nil
        isWriting = false
        guard !Task.isCancelled else { return }
        scene.show(connectivity.canReachServer ? failure() : .notAvailableOffline)
      }
    }
  }

  /// The write, after which Cancel has nothing left to stop.
  private func write(_ change: () async throws -> Void) async throws {
    try Task.checkCancellation()
    isWriting = true
    try await change()
  }

  /// The addition's songs: an album's full track list in its order, read
  /// once.
  private func resolvedSongs() async throws -> [Song] {
    if let songs { return songs }
    let resolved: [Song]
    switch addition.source {
    case .songs(let songs): resolved = songs
    case .album(let album):
      resolved = try await LibraryAPI.getSongFromAlbum(id: album.id).sorted(by: Song.albumOrder)
    }
    try Task.checkCancellation()
    guard !resolved.isEmpty else { throw NoSongs() }
    songs = resolved
    return resolved
  }

  private func finish(added count: Int, to name: String) {
    close()
    scene.show(count == 1 ? "Added to “\(name)”" : "Added \(count) to “\(name)”")
  }

  /// Closes the sheet unless something else replaced it meanwhile.
  private func close() {
    if scene.adding?.id == addition.id { scene.adding = nil }
  }
}
