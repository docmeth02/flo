//
//  AlbumViewModel.swift
//  Ownwave
//

import Foundation

class AlbumViewModel: ObservableObject {
  @Published var artists: [Artist] = []
  @Published var playlists: [Playlist] = []
  /// Albums by artist id and when they came, so the screens of two artists
  /// (the phone's and the car's) never empty each other's.
  @Published private var artistAlbums: [String: (albums: [Album], loadedAt: Date)] = [:]
  @Published var albums: [Album] = []
  @Published var starredSongs: [Song] = []
  @Published var downloadedAlbums: [Album] = []
  @Published private(set) var recentAlbums: [Album] = []

  /// A library list loaded from the server and cached on this device.
  enum Library: String {
    case albums, artists, playlists, starredSongs

    /// How long a loaded list is shown again without asking the server, so
    /// popping back from a detail screen does not reload the whole list.
    /// Liked songs change from Now Playing and always reload.
    var maxAge: TimeInterval { self == .starredSongs ? 0 : ListState.reloadAfter }

    var cacheKey: LibraryCacheManager.Key {
      switch self {
      case .albums: .albums
      case .artists: .artists
      case .playlists: .playlists
      case .starredSongs: .starredSongs
      }
    }
  }

  /// A whole library list from the server; run on the main actor so it can
  /// tell StarStore what the list says.
  private typealias ListRequest<T> = @MainActor () async throws -> [T]

  @Published private(set) var listStates: [Library: ListState] = [:]
  /// Counts the playlist changes made here: a list the server was asked for
  /// before one must not put the old playlists back.
  private var playlistRevision = 0

  init() {
    NotificationCenter.default.addObserver(forName: .didLogout, object: nil, queue: nil) {
      [weak self] _ in
      self?.handleLogout()
    }
  }

  /// The next account must not see this account's library.
  private func handleLogout() {
    artists = []
    playlists = []
    artistAlbums = [:]
    albums = []
    starredSongs = []
    recentAlbums = []
    listStates = [:]
  }

  func state(_ library: Library) -> ListState {
    listStates[library] ?? ListState()
  }

  func albums(byArtist id: String) -> [Album] {
    artistAlbums[id]?.albums ?? []
  }

  // MARK: - Album and playlist songs

  /// An album's songs for its screen: the downloaded ones at once, then the
  /// server's list with them in disc and track order. A downloaded playlist
  /// shown as an album loads as a playlist.
  @MainActor func loadSongs(of album: Album) -> AsyncStream<[Song]> {
    if album.isPlaylist { return loadPlaylistSongs(id: album.id) }
    let id = album.id
    return Self.downloadedThenServer(DownloadStore.getSongsByAlbumId(albumId: id)) { local in
      Self.mergeAlbumSongs(local: local, remote: try await LibraryAPI.getSongFromAlbum(id: id))
    }
  }

  /// A playlist's downloaded songs at once, then the server's order with the
  /// downloads in place. A smart playlist then shows the songs that match
  /// now: its download is a snapshot that `PlaylistSync` alone changes.
  @MainActor func loadSongs(of playlist: Playlist) -> AsyncStream<[Song]> {
    loadPlaylistSongs(id: playlist.id, isSmart: playlist.isSmart)
  }

  private func loadPlaylistSongs(id: String, isSmart: Bool = false) -> AsyncStream<[Song]> {
    Self.downloadedThenServer(DownloadStore.getPlaylistSongs(playlistId: id)) { local in
      let remote = try await LibraryAPI.getSongsByPlaylist(id: id)
      if isSmart {
        return Self.mergePlaylistSongs(local: local, remote: remote, keepsUnlisted: false)
      }
      let merged = Self.mergePlaylistSongs(local: local, remote: remote)
      DownloadStore.setPlaylistPositions(playlistId: id, order: merged.map(\.mediaFileId))
      return merged
    }
  }

  /// `local`, then what `merge` makes of it with the server's answer. The
  /// request runs to its end when the screen leaves, so a playlist's
  /// download positions are still written. Without the server the
  /// downloaded songs stay.
  private static func downloadedThenServer(
    _ local: [Song], merge: @escaping @MainActor ([Song]) async throws -> [Song]
  ) -> AsyncStream<[Song]> {
    AsyncStream { continuation in
      continuation.yield(local)
      Task { @MainActor in
        do {
          continuation.yield(try await merge(local))
        } catch {
          debugLog("collection songs failed: \(error)")
        }
        continuation.finish()
      }
    }
  }

  /// The downloaded songs with the server's others, in disc and track order.
  static func mergeAlbumSongs(local: [Song], remote: [Song]) -> [Song] {
    let localIds = Set(local.map(\.id))
    return (local + remote.filter { !localIds.contains($0.id) }).sorted(by: Song.albumOrder)
  }

  // MARK: - Library lists

  /// Shows the cached list right away when nothing is loaded yet, then
  /// replaces it with the server's unless that is under way or younger than
  /// `maxAge`, the list's own by default.
  func fetch(_ library: Library, maxAge: TimeInterval? = nil) {
    load(library, ifOlderThan: maxAge ?? library.maxAge)
  }

  /// Asks the server for the list whatever its state; returns once the
  /// answer is shown.
  @MainActor func refresh(_ library: Library) async {
    await load(library, ifOlderThan: nil)?.value
  }

  /// The list's request, nil when `maxAge` says the list is fresh enough or
  /// a request is under way; without `maxAge` it always asks.
  @discardableResult
  private func load(_ library: Library, ifOlderThan maxAge: TimeInterval?) -> Task<Void, Never>? {
    switch library {
    case .albums: load(library, \.albums, Self.albumsRequest, ifOlderThan: maxAge)
    case .artists: load(library, \.artists, Self.artistsRequest, ifOlderThan: maxAge)
    case .playlists: load(library, \.playlists, LibraryAPI.getPlaylists, ifOlderThan: maxAge)
    case .starredSongs:
      load(library, \.starredSongs, Self.starredSongsRequest, ifOlderThan: maxAge)
    }
  }

  /// Requests the list, assigns it and caches it on the main thread; the
  /// task ends when that is done. An empty answer is a real answer (e.g.
  /// every song unliked) and replaces the cached list too.
  private func load<T: Codable>(
    _ library: Library, _ list: ReferenceWritableKeyPath<AlbumViewModel, [T]>,
    _ request: @escaping ListRequest<T>, ifOlderThan maxAge: TimeInterval?
  ) -> Task<Void, Never>? {
    if let maxAge {
      let state = state(library)
      if state.isLoading { return nil }
      if let loadedAt = state.loadedAt, Date().timeIntervalSince(loadedAt) < maxAge {
        return nil
      }
      if self[keyPath: list].isEmpty,
        let cached = LibraryCacheManager.shared.load([T].self, forKey: library.cacheKey)
      {
        self[keyPath: list] = cached
      }
    }
    let cacheGeneration = LibraryCacheManager.shared.generation
    let playlistRevision = playlistRevision
    // A new attempt takes the list out of its error state.
    listStates[library] = ListState(isLoading: true)
    return Task { @MainActor in
      let result = await Result { try await request() }
      // Logout clears the cache and bumps its generation; an answer for the
      // previous account must not refill the lists either.
      guard LibraryCacheManager.shared.generation == cacheGeneration else { return }
      // Asked before a playlist was changed here: the request that change
      // started brings the list.
      guard library != .playlists || self.playlistRevision == playlistRevision else { return }
      switch result {
      case .success(let items):
        debugLog("\(library.rawValue) loaded: \(items.count)")
        self[keyPath: list] = items
        self.listStates[library] = ListState(loadedAt: Date())
        DispatchQueue.global(qos: .utility).async {
          LibraryCacheManager.shared.save(
            items, forKey: library.cacheKey, generation: cacheGeneration)
          // Siri reads the artist names for "Play <artist>" from this cache.
          if library == .artists { OwnwaveShortcuts.updateAppShortcutParameters() }
        }
      case .failure:
        self.listStates[library] = ListState(failed: true)
      }
    }
  }

  /// The server's Liked Songs, which also tell StarStore what is starred now
  /// (the cached copy shown meanwhile does not).
  @MainActor private static func starredSongsRequest() async throws -> [Song] {
    let since = StarStore.shared.listRevision
    let songs = try await LibraryAPI.getStarred().songs
    StarStore.shared.adoptServerStars(songs.map(\.playbackID), since: since)
    return songs
  }

  private static let albumsRequest = adoptingStars(LibraryAPI.getAlbum) {
    ($0.id, $0.starred)
  }
  private static let artistsRequest = adoptingStars(LibraryAPI.getArtists) {
    ($0.id, $0.starred)
  }

  /// A full list of albums or artists, which also tells StarStore which of
  /// them are starred now.
  private static func adoptingStars<T>(
    _ request: @escaping () async throws -> [T],
    star: @escaping (T) -> (id: String, starred: Bool)
  ) -> ListRequest<T> {
    {
      let since = StarStore.shared.listRevision
      let items = try await request()
      StarStore.shared.adoptServerList(items.map(star), since: since)
      return items
    }
  }

  // MARK: - Playlist changes

  /// Creates a smart playlist and returns it as the server lists it, or as
  /// it was sent when the list could not be read again.
  @MainActor func createPlaylist(name: String, rules: SmartRules) async throws -> Playlist {
    let account = LibraryCacheManager.shared.generation
    let id = try await LibraryAPI.createPlaylist(name: name, rules: rules)
    var created = Playlist(id: id, name: name)
    created.rules = rules
    created.ownerId = AuthService.shared.signedInUserId ?? ""
    return try await listed(created, account: account)
  }

  /// Saves a smart playlist's name and rules.
  @MainActor func save(_ playlist: Playlist, name: String, rules: SmartRules) async throws
    -> Playlist
  {
    let account = LibraryCacheManager.shared.generation
    try await LibraryAPI.updatePlaylist(id: playlist.id, name: name, rules: rules)
    var saved = playlist
    saved.name = name
    saved.rules = rules
    return try await listed(saved, account: account)
  }

  @MainActor func rename(_ playlist: Playlist, to name: String) async throws {
    let account = LibraryCacheManager.shared.generation
    try await LibraryAPI.updatePlaylist(id: playlist.id, name: name)
    var renamed = playlist
    renamed.name = name
    _ = try await listed(renamed, account: account, evaluates: false)
  }

  /// Deletes the playlist on the server, and with it its pin and its
  /// download on this device.
  @MainActor func delete(_ playlist: Playlist) async throws {
    let account = LibraryCacheManager.shared.generation
    try await LibraryAPI.deletePlaylist(id: playlist.id)
    guard LibraryCacheManager.shared.generation == account else { throw CancellationError() }
    playlistRevision += 1
    playlists.removeAll { $0.id == playlist.id }
    PinStore.shared.remove(playlist.id, .playlist)
    // An update still asking the server must not queue its songs again.
    PlaylistSync.shared.stop(playlist.id)
    if DownloadStore.hasRecord(collectionId: playlist.id) {
      removeDownload(id: playlist.id) { [weak self] in self?.fetchDownloadedAlbums() }
    }
    await refresh(.playlists)
  }

  /// Shows `changed` in the list at once, then reads the list again. A smart
  /// playlist's songs are read first: that is what makes the server build
  /// it, and its count and length in the list are from then. The change
  /// stands when the list cannot be read: it was saved.
  @MainActor private func listed(
    _ changed: Playlist, account: Int, evaluates: Bool = true
  ) async throws -> Playlist {
    guard LibraryCacheManager.shared.generation == account else { throw CancellationError() }
    playlistRevision += 1
    if let index = playlists.firstIndex(where: { $0.id == changed.id }) {
      playlists[index] = changed
    } else {
      playlists.append(changed)
    }
    if evaluates { _ = try? await LibraryAPI.getSongsByPlaylist(id: changed.id) }
    guard LibraryCacheManager.shared.generation == account else { throw CancellationError() }
    await refresh(.playlists)
    return playlists.first { $0.id == changed.id } ?? changed
  }

  // MARK: - Fetch methods

  /// Removes a downloaded album or playlist, then calls `removed` on the
  /// main thread so its screen can load the server's songs instead.
  func removeDownload(id: String, removed: @escaping () -> Void = {}) {
    DownloadStore.removeDownloadedCollection(id: id) { result in
      DispatchQueue.main.async {
        switch result {
        case .success:
          removed()
        case .failure(let error):
          debugLog("removing download failed: \(error)")
        }
      }
    }
  }

  func fetchAlbumsByArtist(id: String) {
    if let loadedAt = artistAlbums[id]?.loadedAt,
      Date().timeIntervalSince(loadedAt) < ListState.reloadAfter
    {
      return
    }
    let cacheGeneration = LibraryCacheManager.shared.generation
    Task { @MainActor in
      let result = await Result { try await LibraryAPI.getAlbumsByArtist(id: id) }
      // A logout meanwhile: the previous account's albums.
      guard LibraryCacheManager.shared.generation == cacheGeneration else { return }
      switch result {
      case .success(let albums):
        self.artistAlbums[id] = (albums, Date())
      case .failure(let error):
        debugLog("artist albums failed: \(error)")
      }
    }
  }

  /// Preserves the server-defined playlist order, substituting locally downloaded
  /// versions in place so the download indicator/offline playback still work.
  /// `keepsUnlisted` adds the downloaded songs the server no longer lists.
  static func mergePlaylistSongs(
    local: [Song], remote: [Song], keepsUnlisted: Bool = true
  ) -> [Song] {
    var localByMediaFileId: [String: Song] = [:]

    for song in local where localByMediaFileId[song.mediaFileId] == nil {
      localByMediaFileId[song.mediaFileId] = song
    }

    var merged: [Song] = []
    var consumedMediaFileIds = Set<String>()

    for remoteSong in remote {
      if let localSong = localByMediaFileId[remoteSong.mediaFileId],
        !consumedMediaFileIds.contains(remoteSong.mediaFileId)
      {
        merged.append(localSong)
        consumedMediaFileIds.insert(remoteSong.mediaFileId)
      } else {
        merged.append(remoteSong)
      }
    }

    // Keep any downloaded songs that are no longer part of the server playlist.
    for localSong in local
    where keepsUnlisted && !consumedMediaFileIds.contains(localSong.mediaFileId) {
      merged.append(localSong)
    }

    return merged
  }

  /// `list` as loaded, or while it is empty its cached copy, read off the
  /// main thread. Never asks the server.
  @MainActor func loadedOrCached<T: Codable>(_ list: [T], _ library: Library) async -> [T] {
    guard list.isEmpty else { return list }
    return await Self.cached(library)
  }

  /// What Home shows on every return: the recent albums, and the lists pins
  /// are looked up in, loaded or cached. While the server answers, a list
  /// with no copy at all is asked for, and the artists are cached for Siri.
  /// Nil after a logout meanwhile.
  @MainActor func loadHomeLists() async -> (
    albums: [Album], artists: [Artist], playlists: [Playlist]
  )? {
    let cacheGeneration = LibraryCacheManager.shared.generation
    await loadRecentAlbums()
    let albums = await loadedOrCached(self.albums, .albums)
    let artists = await loadedOrCached(self.artists, .artists)
    let playlists = await loadedOrCached(self.playlists, .playlists)
    guard LibraryCacheManager.shared.generation == cacheGeneration else { return nil }
    // Kept, so the next return to Home does not read the cache again.
    if self.artists.isEmpty, !artists.isEmpty { self.artists = artists }
    // Not offline: a failed load would be asked again on every return.
    if ConnectivityMonitor.shared.canReachServer {
      if albums.isEmpty { fetch(.albums) }
      if artists.isEmpty { fetch(.artists) }
      if playlists.isEmpty { fetch(.playlists) }
    }
    return (albums, artists, playlists)
  }

  /// The album with this id from the downloads or the library, else one made
  /// of what the caller knows of it, so its screen can load the songs.
  @MainActor func album(id: String, name: String, artist: String) async -> Album {
    let library = await loadedOrCached(albums, .albums)
    return (downloadedAlbums + library).first { $0.id == id }
      ?? Album(id: id, name: name, albumArtist: artist, artist: artist)
  }

  /// The cached copy of a library list, read off the main thread, for code
  /// without a view model (the App Intents).
  nonisolated(nonsending) static func cached<T: Codable>(_ library: Library) async -> [T] {
    await LibraryCacheManager.read { $0.load([T].self, forKey: library.cacheKey) ?? [] }
  }

  /// The albums played last, as many as the platform shows, from the server's mirrored plays and the
  /// local ones not mirrored yet. Never asks the server.
  @MainActor func loadRecentAlbums() async {
    let cacheGeneration = LibraryCacheManager.shared.generation
    async let mirrored = ListeningHistoryStore.shared.recentSongIds(limit: 100)
    async let journal = PlaybackJournal.shared.snapshot()
    async let index = SmartPlaybackService.shared.libraryIndex(allowSync: false)
    // A skip is no play: it rests the song in the mix but leaves Home alone.
    let plays = await mirrored + (await journal).playedAt.map { (id: $0.key, at: $0.value) }
    let songs = await index.songs
    let library = await loadedOrCached(albums, .albums)
    // A logout meanwhile must not show the previous account's albums.
    guard LibraryCacheManager.shared.generation == cacheGeneration else { return }
    let byId = Dictionary(library.map { ($0.id, $0) }) { first, _ in first }
    var seen = Set<String>()
    recentAlbums = Array(
      plays.sorted { $0.at > $1.at }
        .compactMap { songs[$0.id].flatMap { byId[$0.albumId] } }
        .filter { seen.insert($0.id).inserted }
        .prefix(AppPlatform.recentAlbumCount))
  }

  func fetchDownloadedAlbums() {
    // One row per album is enough to tell it still has songs.
    downloadedAlbums = DownloadStore.downloadedAlbums().filter { album in
      !CoreDataManager.shared.getRecordByKey(
        entity: SongEntity.self, key: \SongEntity.albumId, value: album.id, limit: 1
      ).isEmpty
    }
  }
}

// MARK: - Liked

extension AlbumViewModel {
  /// The liked songs as last listed, less those unliked since, which leave
  /// at once. Views showing them observe StarStore for those changes.
  @MainActor func likedSongs(_ player: PlayerViewModel) -> [Song] {
    starredSongs.filter { player.isStarred($0) }
  }

  /// Liked albums and artists out of the library lists, StarStore's edits
  /// over their listed stars.
  @MainActor var likedAlbums: [Album] {
    albums.filter { StarStore.shared.isStarred($0.id, listed: $0.starred) }
  }

  @MainActor var likedArtists: [Artist] {
    artists.filter { StarStore.shared.isStarred($0.id, listed: $0.starred) }
  }
}
