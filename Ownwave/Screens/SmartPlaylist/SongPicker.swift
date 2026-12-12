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
  @State private var albumTask: Task<Void, Never>?
  /// The query `found` answers; another is still being searched.
  @State private var searched = ""

  /// What a search depends on: it runs again when the query or a list
  /// changes.
  private struct Input: Equatable {
    let query: String
    let albums: [Album]
    let songs: [Song]?
  }

  /// The songs the draft holds, by id: made once for all rows of a search.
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
    .asking($question, add: add)
    .onAppear { isFieldFocused = true }
    .task {
      albums.fetch(.albums)
      let songs = await SmartPlaybackService.shared.searchableSongs()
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
        LibrarySearch.search(
          query, artists: [], albums: albumList, playlists: [], songs: library, limits: .phone)
      }.value
      guard !Task.isCancelled else { return }
      found = results
      searched = query
    }
    .onDisappear { albumTask?.cancel() }
    #if DEBUG
      .task { await runDebugHooks() }
    #endif
  }

  @ViewBuilder private var results: some View {
    if library == nil {
      ProgressView().frame(maxWidth: .infinity).padding(.vertical, 24)
    } else if let found {
      if found.songs.isEmpty && found.albums.isEmpty, searched == query {
        note("Nothing matches “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”.")
      }
      if !found.songs.isEmpty {
        EditorSection("Songs") {
          Platter {
            let held = held
            ForEach(found.songs) { songRow($0, isHeld: held.contains($0.playbackID)) }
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

  private func songRow(_ song: Song, isHeld: Bool) -> some View {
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

  /// The album's full track list, from the server; leaving the picker
  /// before it is here adds nothing.
  func offer(_ album: Album) {
    fetchingAlbum = album.id
    albumTask = Task {
      defer { fetchingAlbum = nil }
      do {
        let songs = try await album.tracks()
        guard !Task.isCancelled else { return }
        offer(songs)
      } catch {
        // Left meanwhile: nothing to say, but that the album has no songs.
        guard !Task.isCancelled || error is Album.NoTracks else { return }
        scene.showFailure("Could not load the album", for: error)
      }
    }
  }

  private func add(_ songs: [Song]) {
    draft += songs.map { PlaylistEditor.Entry(song: $0) }
    if songs.count > 1 { scene.show("Added \(counted(songs.count, "song"))") }
  }

}
