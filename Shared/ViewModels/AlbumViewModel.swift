//
//  AlbumViewModel.swift
//  Ownwave
//

import Combine
import Foundation

class AlbumViewModel: ObservableObject {
  @Published private(set) var artists: [Artist] = []
  @Published private(set) var playlists: [Playlist] = []
  /// Albums by artist id and when they came, so the screens of two artists
  /// (the phone's and the car's) never empty each other's.
  @Published private var artistAlbums: [String: (albums: [Album], loadedAt: Date)] = [:]
  @Published private(set) var albums: [Album] = []
  @Published private(set) var starredSongs: [Song] = []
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

    /// What a screen says of the list when the server has none of its kind.
    var emptyText: String {
      switch self {
      case .albums: "No albums yet"
      case .artists: "No artists yet"
      case .playlists: "No playlists yet"
      case .starredSongs: "No liked songs yet"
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
  /// Counts, by playlist id, the changes to a playlist's songs made here
  /// that its date in the list does not show: the list could not be read
  /// again after them.
  @Published private(set) var songsRevision: [String: Int] = [:]
  /// The playlist write under way or last made; the next waits for it.
  private var lastPlaylistWrite: Task<Void, Never>?
  private var downloadRemovals: AnyCancellable?

  init() {
    SessionEvents.onLogout { [weak self] in self?.handleLogout() }
    // Also sent when songs left a playlist's download. Not on each finished
    // song: the screens that list downloads read them again when they need.
    downloadRemovals = DownloadSession.shared.downloadsRemoved
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.fetchDownloadedAlbums() }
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
    songsRevision = [:]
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
  @MainActor func loadSongs(of album: Album) -> AsyncStream<CollectionSongs.List> {
    // Shown as an album it has no Update to offer, so the downloaded songs
    // that left the server's list stay in view after it.
    if album.isPlaylist { return loadPlaylistSongs(id: album.id, keepsDownload: true) }
    let id = album.id
    return Self.downloadedThenServer(DownloadStore.getSongsByAlbumId(albumId: id)) { local in
      Self.mergeAlbumSongs(local: local, remote: try await LibraryAPI.getSongFromAlbum(id: id))
    }
  }

  /// A playlist's downloaded songs at once, then the server's list with the
  /// downloads in place. The download is a snapshot that `PlaylistSync`
  /// alone changes: a song that left the list stays on the device until its
  /// update, and is not shown.
  @MainActor func loadSongs(of playlist: Playlist) -> AsyncStream<CollectionSongs.List> {
    loadPlaylistSongs(id: playlist.id, isSmart: playlist.isSmart)
  }

  private func loadPlaylistSongs(
    id: String, isSmart: Bool = false, keepsDownload: Bool = false
  ) -> AsyncStream<CollectionSongs.List> {
    Self.downloadedThenServer(DownloadStore.getPlaylistSongs(playlistId: id)) { local in
      let remote = try await LibraryAPI.getSongsByPlaylist(id: id)
      // A playlist of picked songs plays offline in the order it has now. A
      // smart one may be a day's random pick and keeps its update's order,
      // and a list without songs has no order to give a download. Shown as
      // an album its kind is not known, and it takes the server's order.
      if !isSmart, !remote.isEmpty {
        DownloadStore.setPlaylistPositions(playlistId: id, order: remote.map(\.mediaFileId))
      }
      let merged = Self.mergePlaylistSongs(local: local, remote: remote)
      guard keepsDownload else { return merged }
      let listed = Set(remote.map(\.mediaFileId))
      return merged + local.filter { !listed.contains($0.mediaFileId) }
    }
  }

  /// `local`, then as the server's list what `merge` makes of it with the
  /// server's answer. The request runs to its end when the screen leaves,
  /// so a playlist's download positions are still written. Without the
  /// server the downloaded songs stay; with none of those and the server
  /// last known to be away, it is probed first and asked only if it
  /// answers, since the request would otherwise wait out its timeout.
  private static func downloadedThenServer(
    _ local: [Song], merge: @escaping @MainActor ([Song]) async throws -> [Song]
  ) -> AsyncStream<CollectionSongs.List> {
    AsyncStream { continuation in
      continuation.yield((local, false))
      Task { @MainActor in
        let monitor = ConnectivityMonitor.shared
        var canAsk = !local.isEmpty || monitor.canReachServer
        if !canAsk { canAsk = await monitor.canStream(maxAge: 0) }
        guard canAsk else { return continuation.finish() }
        do {
          continuation.yield((try await merge(local), true))
        } catch {
          debugLog("collection songs failed: \(error)")
        }
        continuation.finish()
      }
    }
  }

  /// The downloaded songs with the server's others, in disc and track
  /// order. A download is shown with the like its server copy lists.
  static func mergeAlbumSongs(local: [Song], remote: [Song]) -> [Song] {
    let listed = Dictionary(remote.map { ($0.id, $0) }) { first, _ in first }
    let downloads = local.map { song in listed[song.id].map(song.liked(as:)) ?? song }
    let localIds = Set(local.map(\.id))
    return (downloads + remote.filter { !localIds.contains($0.id) }).sorted(by: Song.albumOrder)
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
    let epoch = AuthService.shared.sessionEpoch
    let cacheGeneration = LibraryCacheManager.shared.generation
    let playlistRevision = playlistRevision
    // A new attempt takes the list out of its error state.
    listStates[library] = ListState(isLoading: true)
    return Task { @MainActor in
      let result = await Result { try await request() }
      // A logout meanwhile: an answer for the previous account must not
      // refill the lists.
      guard AuthService.shared.sessionEpoch == epoch else { return }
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

  /// How many rows more than the songs known a Save takes out, so songs
  /// another device added since they were read go as well: the draft is the
  /// whole playlist.
  static let replaceMargin = 500

  /// The rows a Save takes out before it adds the draft: every song known
  /// or drafted, whichever is more, and the margin.
  static func rowsToRemove(known: Int, draft: Int) -> Int {
    max(known, draft) + replaceMargin
  }

  /// Runs `change` after the playlist write before it, so a Save never lands
  /// between another's request and its refresh. A logout while it waited
  /// ends it: the playlist is the previous account's. `change` gets the
  /// session it was asked in, `AuthService.sessionEpoch`.
  @MainActor private func write<Value: Sendable>(
    _ change: @escaping @MainActor (_ session: Int) async throws -> Value
  ) async throws -> Value {
    let previous = lastPlaylistWrite
    let session = AuthService.shared.sessionEpoch
    let task = Task { @MainActor in
      await previous?.value
      guard AuthService.shared.sessionEpoch == session else { throw CancellationError() }
      return try await change(session)
    }
    lastPlaylistWrite = Task { _ = await task.result }
    return try await task.value
  }

  /// Creates a smart playlist and returns it as the server lists it, or as
  /// it was sent when the list could not be read again.
  @MainActor func createPlaylist(name: String, rules: SmartRules) async throws -> Playlist {
    try await write { session in
      let id = try await LibraryAPI.createPlaylist(name: name, rules: rules)
      var created = Self.ownPlaylist(id: id, name: name)
      created.rules = rules
      return try await self.listed(created, session: session, evaluates: true)
    }
  }

  /// Creates a playlist of `songs` in their order.
  @MainActor func createPlaylist(name: String, songs: [Song]) async throws -> Playlist {
    try await write { session in
      let id = try await LibraryAPI.createPlaylist(name: name, songIds: songs.map(\.playbackID))
      var created = Self.ownPlaylist(id: id, name: name)
      created.songCount = songs.count
      return try await self.listed(created, session: session)
    }
  }

  /// The playlist as the list has it now: a screen may hold it from before
  /// an earlier change, which a later one must not take back, and shows a
  /// rename or new rules without being left.
  @MainActor func current(_ playlist: Playlist) -> Playlist {
    playlists.first { $0.id == playlist.id } ?? playlist
  }

  /// The library's playlist a downloaded playlist is, from the cached list
  /// offline too; nil for an album and for a playlist the library lost.
  @MainActor func playlist(ofDownload album: Album) -> Playlist? {
    album.isPlaylist ? playlists.first { $0.id == album.id } : nil
  }

  /// How many songs the playlist has as far as this device knows: the
  /// list's count, which every write here keeps up also when the list could
  /// not be read again.
  @MainActor private func knownCount(of playlist: Playlist) -> Int {
    max(current(playlist).songCount, playlist.songCount)
  }

  private static func ownPlaylist(id: String, name: String) -> Playlist {
    var playlist = Playlist(id: id, name: name)
    playlist.ownerId = AuthService.shared.signedInUserId ?? ""
    return playlist
  }

  /// Saves a smart playlist's name and rules.
  @MainActor func save(_ playlist: Playlist, name: String, rules: SmartRules) async throws
    -> Playlist
  {
    try await write { session in
      try await LibraryAPI.updatePlaylist(id: playlist.id, name: name, rules: rules)
      var saved = self.current(playlist)
      // Rules sent again unchanged, for a new name, pick no other songs.
      let rulesChanged = saved.rules?.tree != rules.tree
      saved.name = name
      saved.rules = rules
      return try await self.listed(
        saved, session: session, evaluates: true, songsChanged: rulesChanged)
    }
  }

  /// Saves a playlist's name and, when given, its songs, which become the
  /// whole playlist in their order. One request, so it is saved or not.
  @MainActor func save(_ playlist: Playlist, name: String, songs: [Song]?) async throws
    -> Playlist
  {
    try await write { session in
      try await LibraryAPI.changePlaylist(
        id: playlist.id, name: name,
        replacing: songs.map {
          Self.rowsToRemove(known: self.knownCount(of: playlist), draft: $0.count)
        } ?? 0,
        adding: songs?.map(\.playbackID) ?? [])
      var saved = self.current(playlist)
      saved.name = name
      if let songs { saved.songCount = songs.count }
      return try await self.listed(saved, session: session, songsChanged: songs != nil)
    }
  }

  /// Appends `songs` to a playlist of picked songs.
  @MainActor func add(_ songs: [Song], to playlist: Playlist) async throws {
    try await write { session in
      try await LibraryAPI.changePlaylist(id: playlist.id, adding: songs.map(\.playbackID))
      var added = self.current(playlist)
      added.songCount = self.knownCount(of: playlist) + songs.count
      _ = try await self.listed(added, session: session, songsChanged: true)
    }
  }

  @MainActor func rename(_ playlist: Playlist, to name: String) async throws {
    try await write { session in
      try await LibraryAPI.updatePlaylist(id: playlist.id, name: name)
      var renamed = self.current(playlist)
      renamed.name = name
      _ = try await self.listed(renamed, session: session)
    }
  }

  /// Deletes the playlist on the server, and with it its pin and its
  /// download on this device.
  @MainActor func delete(_ playlist: Playlist) async throws {
    try await write { session in
      try await LibraryAPI.deletePlaylist(id: playlist.id)
      guard AuthService.shared.sessionEpoch == session else { throw CancellationError() }
      self.playlistRevision += 1
      self.playlists.removeAll { $0.id == playlist.id }
      PinStore.shared.remove(playlist.id, .playlist)
      // An update still asking the server must not queue its songs again.
      PlaylistSync.shared.stop(playlist.id)
      if DownloadStore.hasRecord(collectionId: playlist.id) {
        self.removeDownload(id: playlist.id)
      }
      await self.refresh(.playlists)
    }
  }

  /// Shows `changed` in the list at once, then reads the list again, and
  /// lets its download on this device follow before the next write starts.
  /// `evaluates` reads a smart playlist's songs first: that is what makes
  /// the server build it, and its count and length in the list are from
  /// then. The change stands when the list cannot be read: it was saved.
  @MainActor private func listed(
    _ changed: Playlist, session: Int, evaluates: Bool = false, songsChanged: Bool = false
  ) async throws -> Playlist {
    guard AuthService.shared.sessionEpoch == session else { throw CancellationError() }
    playlistRevision += 1
    if let index = playlists.firstIndex(where: { $0.id == changed.id }) {
      playlists[index] = changed
    } else {
      playlists.append(changed)
    }
    if evaluates { _ = try? await LibraryAPI.getSongsByPlaylist(id: changed.id) }
    guard AuthService.shared.sessionEpoch == session else { throw CancellationError() }
    await refresh(.playlists)
    let current = playlists.first { $0.id == changed.id } ?? changed
    if songsChanged {
      songsRevision[changed.id] = Self.songsRevision(
        songsRevision[changed.id] ?? 0, saved: changed, listed: current)
    }
    // A logout meanwhile: the download is not the next account's to change.
    guard AuthService.shared.sessionEpoch == session else { return current }
    await followDownload(of: current, songsChanged: songsChanged)
    return current
  }

  /// A playlist's revision after a change to its songs here. Its screen
  /// reloads on a new date; the list not read again has none, and the
  /// revision counts on instead.
  static func songsRevision(_ revision: Int, saved: Playlist, listed: Playlist) -> Int {
    listed.updatedAt == saved.updatedAt ? revision + 1 : revision
  }

  /// What the playlist's screen reloads its songs on.
  func songsStamp(of playlist: Playlist) -> Playlist.SongsStamp {
    playlist.songsStamp(revision: songsRevision[playlist.id] ?? 0)
  }

  /// What a change made here means for the playlist's download on this
  /// device: its name at once, and for changed songs an update, which
  /// changing them here asked for. The update has read the server's list
  /// when this returns, so a later write's cannot be overtaken by it. The
  /// mosaic of its albums is fetched again.
  @MainActor private func followDownload(of playlist: Playlist, songsChanged: Bool) async {
    if songsChanged { CoverArtCacheManager.shared.forget(albumId: playlist.id) }
    guard DownloadStore.hasRecord(collectionId: playlist.id) else { return }
    DownloadStore.saveAlbum(Album(from: playlist))
    fetchDownloadedAlbums()
    if songsChanged { await PlaylistSync.shared.update(playlist) }
  }

  // MARK: - Fetch methods

  /// Removes a downloaded album or playlist, then calls `removed` on the
  /// main thread so its screen can load the server's songs instead.
  func removeDownload(id: String, removed: @escaping () -> Void = {}) {
    do {
      try DownloadStore.removeDownloadedCollection(id: id)
      // A turn later, when the list of downloads was read again
      // (`downloadRemovals`).
      DispatchQueue.main.async(execute: removed)
    } catch {
      RequestLog.shared.note("download not removed: \(error.localizedDescription)")
    }
  }

  func fetchAlbumsByArtist(id: String) {
    if let loadedAt = artistAlbums[id]?.loadedAt,
      Date().timeIntervalSince(loadedAt) < ListState.reloadAfter
    {
      return
    }
    let epoch = AuthService.shared.sessionEpoch
    Task { @MainActor in
      let result = await Result { try await LibraryAPI.getAlbumsByArtist(id: id) }
      // A logout meanwhile: the previous account's albums.
      guard AuthService.shared.sessionEpoch == epoch else { return }
      switch result {
      case .success(let albums):
        self.artistAlbums[id] = (albums, Date())
      case .failure(let error):
        debugLog("artist albums failed: \(error)")
      }
    }
  }

  /// The server's list of a playlist, with the downloaded songs in place of
  /// theirs so the rows show as downloaded, each with the like the list
  /// gives it. A song the list holds twice has its download once.
  static func mergePlaylistSongs(local: [Song], remote: [Song]) -> [Song] {
    var downloads = Dictionary(local.map { ($0.mediaFileId, $0) }) { first, _ in first }
    return remote.map { downloads.removeValue(forKey: $0.mediaFileId)?.liked(as: $0) ?? $0 }
  }

  /// `list` as loaded, or while it is empty its cached copy, read off the
  /// main thread. Never asks the server.
  @MainActor func loadedOrCached<T: Codable>(_ list: [T], _ library: Library) async -> [T] {
    guard list.isEmpty else { return list }
    return await Self.cached(library)
  }

  /// What Home shows on every return: the recent albums, and the lists pins
  /// are looked up in, each taken from its cached copy while none is
  /// loaded. That leaves the list's state alone, so its Library screen still
  /// asks the server. While the server answers, a list with no copy at all
  /// is asked for, and the artists are cached for Siri. False after a logout
  /// meanwhile.
  @MainActor func loadHomeLists() async -> Bool {
    let epoch = AuthService.shared.sessionEpoch
    await loadRecentAlbums()
    let albums = await loadedOrCached(self.albums, .albums)
    let artists = await loadedOrCached(self.artists, .artists)
    let playlists = await loadedOrCached(self.playlists, .playlists)
    guard AuthService.shared.sessionEpoch == epoch else { return false }
    // A list the server answered with meanwhile stays, an empty one too.
    func isUnloaded(_ library: Library) -> Bool { state(library).loadedAt == nil }
    if self.albums.isEmpty, isUnloaded(.albums), !albums.isEmpty { self.albums = albums }
    if self.artists.isEmpty, isUnloaded(.artists), !artists.isEmpty { self.artists = artists }
    if self.playlists.isEmpty, isUnloaded(.playlists), !playlists.isEmpty {
      self.playlists = playlists
    }
    // Not offline: a failed load would be asked again on every return.
    if ConnectivityMonitor.shared.canReachServer {
      if self.albums.isEmpty { fetch(.albums) }
      if self.artists.isEmpty { fetch(.artists) }
      if self.playlists.isEmpty { fetch(.playlists) }
    }
    return true
  }

  /// The album with this id from the downloads or the library, else one made
  /// of what the caller knows of it, so its screen can load the songs.
  @MainActor func album(id: String, name: String, artist: String) async -> Album {
    let library = await loadedOrCached(albums, .albums)
    return (downloadedAlbums + library).first { $0.id == id }
      ?? Album(id: id, name: name, albumArtist: artist, artist: artist)
  }

  /// The album liked as the library lists it: a downloaded copy, and one
  /// made for Go to Album, list no like of their own. StarStore's edits go
  /// over it as over any listed state.
  @MainActor func asListed(_ album: Album) -> Album {
    guard let listed = albums.first(where: { $0.id == album.id }) else { return album }
    var album = album
    album.starred = listed.starred
    return album
  }

  /// The cached copy of a library list, read off the main thread, for code
  /// without a view model (the App Intents).
  nonisolated(nonsending) static func cached<T: Codable>(_ library: Library) async -> [T] {
    await LibraryCacheManager.read { $0.load([T].self, forKey: library.cacheKey) ?? [] }
  }

  /// The albums played last, as many as the platform shows, from the server's mirrored plays and the
  /// local ones not mirrored yet. Never asks the server.
  @MainActor func loadRecentAlbums() async {
    let epoch = AuthService.shared.sessionEpoch
    async let mirrored = ListeningHistoryStore.shared.recentSongIds(limit: 100)
    async let journal = PlaybackJournal.shared.snapshot()
    async let index = SmartPlaybackService.shared.libraryIndex(allowSync: false)
    // A skip is no play: it rests the song in the mix but leaves Home alone.
    let plays = await mirrored + (await journal).playedAt.map { (id: $0.key, at: $0.value) }
    let songs = await index.songs
    let library = await loadedOrCached(albums, .albums)
    // A logout meanwhile must not show the previous account's albums.
    guard AuthService.shared.sessionEpoch == epoch else { return }
    let byId = Dictionary(library.map { ($0.id, $0) }) { first, _ in first }
    var seen = Set<String>()
    recentAlbums = Array(
      plays.sorted { $0.at > $1.at }
        .compactMap { songs[$0.id].flatMap { byId[$0.albumId] } }
        .filter { seen.insert($0.id).inserted }
        .prefix(AppPlatform.recentAlbumCount))
  }

  func fetchDownloadedAlbums() {
    // Listed only with a song whose file is here.
    let here = DownloadStore.downloadedSongCounts()
    downloadedAlbums = DownloadStore.downloadedAlbums().filter { here[$0.id] != nil }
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
