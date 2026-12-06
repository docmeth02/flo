//
//  SongPicker.swift
//  Ownwave
//

import SwiftUI

/// Add songs, pushed in the playlist editor: searches the songs and albums
/// on this device and adds a song, or an album's whole track list, to the
/// end of the draft. What the draft holds already is asked about first.
struct SongPicker: View {
  @Binding var draft: [PlaylistEditor.Entry]

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var albums: AlbumViewModel
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.palette) private var palette
  // Not private: the debug launch hook types a query and taps a result.
  @State var query = ""
  /// Nil while there is nothing to search.
  @State var found: LibrarySearch.Results?
  @FocusState private var isFieldFocused: Bool
  /// The cached song library, nil until it is read.
  @State private var library: [Song]?
  /// How many songs each album has in `library`, for the album rows' label.
  @State private var albumCounts: [String: Int] = [:]
  /// The album whose track list is being asked for.
  @State private var fetchingAlbum: String?
  @State private var question: DuplicateQuestion?

  /// What a search depends on: it runs again when the query or a list
  /// changes.
  private struct Input: Equatable {
    let query: String
    let albums: [Album]
    let songs: [Song]?
  }

  private var held: Set<String> { Set(draft.map(\.song.playbackID)) }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        EditorSection("Search your library") {
          EditorTextField(
            title: "Search", text: $query, focus: $isFieldFocused,
            systemImage: "magnifyingglass", prompt: "Songs, artists, albums"
          )
          .autocorrectionDisabled()
          .submitLabel(.search)
        }
        results
        Text("Added songs go to the end of the playlist. Nothing is saved until you tap Save.")
          .font(.footnote)
          .foregroundStyle(palette.secondary)
          .padding(.horizontal, 4)
      }
      .pageMargins()
      .padding(.vertical, 12)
    }
    .scrollDismissesKeyboard(.interactively)
    .navigationTitle("Add Songs")
    .navigationBarTitleDisplayMode(.inline)
    .containerBackground(palette.background, for: .navigation)
    .alert(
      question?.title ?? "", isPresented: isAsking, presenting: question
    ) { question in
      ForEach(question.choices, id: \.label) { choice in
        Button(choice.label) { add(choice.songs) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { question in
      Text(question.message)
    }
    .onAppear { isFieldFocused = true }
    .task {
      albums.fetch(.albums)
      let songs = await SmartPlaybackService.shared.loadCachedLibrary().songs
      albumCounts = songs.reduce(into: [:]) { $0[$1.albumId, default: 0] += 1 }
      library = songs
    }
    .task(id: Input(query: query, albums: albums.albums, songs: library)) {
      guard let library else { return }
      // Only a query left alone for a moment is searched, as on Search.
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      let (query, albumList) = (query, albums.albums)
      let results = await Task.detached {
        LibrarySearch.search(query, artists: [], albums: albumList, songs: library, limits: .phone)
      }.value
      guard !Task.isCancelled else { return }
      found = results
    }
    #if DEBUG
      .task { await runDebugHooks() }
    #endif
  }

  private var isAsking: Binding<Bool> {
    Binding {
      question != nil
    } set: {
      if !$0 { question = nil }
    }
  }

  @ViewBuilder private var results: some View {
    if library == nil {
      ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
    } else if let found {
      if found.songs.isEmpty && found.albums.isEmpty {
        note("Nothing matches “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”.")
      }
      if !found.songs.isEmpty {
        EditorSection("Songs") {
          Platter {
            ForEach(found.songs) { songRow($0) }
          }
        }
      }
      if !found.albums.isEmpty {
        EditorSection("Albums") {
          Platter {
            ForEach(found.albums) { albumRow($0) }
          }
        }
      }
    } else {
      note("Find songs and albums by title or artist.")
    }
  }

  private func note(_ text: String) -> some View {
    Text(text)
      .font(.rowSubtitle)
      .foregroundStyle(palette.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 24)
  }

  private func songRow(_ song: Song) -> some View {
    let isHeld = held.contains(song.playbackID)
    // The album tells two versions of one title apart.
    let subtitle = [song.artist, song.albumName].filter { !$0.isEmpty }.joined(separator: " · ")
    return Button {
      offer([song])
    } label: {
      ItemRow(
        art: .cover(albumId: song.albumId), title: song.title, subtitle: subtitle, artSize: 40
      ) {
        if isHeld {
          HStack(spacing: 8) {
            Text("Already added").font(.rowSubtitle).foregroundStyle(palette.secondary)
            Image(systemName: "checkmark")
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(palette.accent)
          }
        } else {
          Image(systemName: "plus.circle")
            .font(.system(size: 22))
            .foregroundStyle(palette.accent)
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(song.title)
    .accessibilityValue(isHeld ? "Already added" : "")
    .accessibilityHint("Adds it to the playlist")
  }

  private func albumRow(_ album: Album) -> some View {
    let artist = album.albumArtist.isEmpty ? album.artist : album.albumArtist
    let subtitle = [artist, album.minYear > 0 ? String(album.minYear) : ""]
      .filter { !$0.isEmpty }.joined(separator: " · ")
    let label = albumCounts[album.id].map { "Add \($0)" } ?? "Add"
    return Button {
      offer(album)
    } label: {
      ItemRow(art: .cover(albumId: album.id), title: album.name, subtitle: subtitle, artSize: 40) {
        if fetchingAlbum == album.id {
          ProgressView()
        } else {
          Text(label)
            .font(.rowSubtitle.weight(.medium))
            .foregroundStyle(palette.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(palette.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
      }
    }
    .buttonStyle(.plain)
    .disabled(fetchingAlbum != nil)
    .accessibilityLabel(album.name)
    .accessibilityHint("Adds its songs to the playlist")
  }

  /// Adds the songs, or asks first when the draft holds some of them.
  func offer(_ songs: [Song]) {
    if let question = DuplicateQuestion(adding: songs, to: draft.map(\.song)) {
      self.question = question
    } else {
      add(songs)
    }
  }

  /// The album's full track list, from the server, in album order.
  func offer(_ album: Album) {
    fetchingAlbum = album.id
    Task {
      defer { fetchingAlbum = nil }
      do {
        let songs = try await LibraryAPI.getSongFromAlbum(id: album.id)
        guard !songs.isEmpty else { return scene.show("No songs found on this album") }
        offer(songs.sorted(by: Song.albumOrder))
      } catch {
        scene.show(connectivity.canReachServer ? "Could not load the album" : .notAvailableOffline)
      }
    }
  }

  private func add(_ songs: [Song]) {
    draft += songs.map { PlaylistEditor.Entry(song: $0) }
    if songs.count > 1 { scene.show("Added \(counted(songs.count, "song"))") }
  }

}

/// What adding songs to a playlist that holds some of them already asks:
/// whether to add a song again, or an album's new songs or all of them.
struct DuplicateQuestion {
  struct Choice {
    let label: String
    let songs: [Song]
  }

  let title: String
  let message: String
  let choices: [Choice]

  /// Nil when the playlist holds none of `songs`.
  init?(adding songs: [Song], to held: [Song]) {
    let new = Playlist.newSongs(in: songs, notIn: held)
    guard new.count < songs.count else { return nil }
    title = "Already in this playlist"
    if songs.count == 1, let song = songs.first {
      message = "Add “\(song.title)” again?"
      choices = [Choice(label: "Add Again", songs: songs)]
    } else if new.isEmpty {
      message = "All \(songs.count) songs are already in this playlist."
      choices = [Choice(label: "Add All \(songs.count)", songs: songs)]
    } else {
      let present = songs.count - new.count
      message =
        "\(present) of these \(songs.count) songs \(present == 1 ? "is" : "are") already in "
        + "this playlist."
      choices = [
        Choice(label: "Add \(counted(new.count, "New Song"))", songs: new),
        Choice(label: "Add All \(songs.count)", songs: songs),
      ]
    }
  }
}
