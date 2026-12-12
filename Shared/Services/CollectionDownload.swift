//
//  CollectionDownload.swift
//  Ownwave
//

import Foundation

/// The one Download of an album or playlist, from a menu or its screen: its
/// songs are asked first, then `DownloadSession` takes the ones still
/// missing here. Each app says a download that started its own way and the
/// other outcomes alike (`Outcome.message`).
enum CollectionDownload {
  enum Outcome {
    /// Handed to the download session.
    case ready
    /// No songs: the server is away and none are known.
    case unavailable
    /// The server lists it without songs, and none are here.
    case noSongs
    /// Every song is on the device already.
    case downloaded
    /// A logout or another login meanwhile: the songs are the previous
    /// account's.
    case accountChanged
    /// Started another way while the songs were asked, such as the iPhone
    /// sending it to the watch, or by an earlier tap still asking them.
    case underway
  }

  /// A collection's download as its screen shows it.
  enum State: Equatable {
    case none
    case downloading(percent: Int)
    /// The new songs of a playlist's update arriving.
    case updating(percent: Int)
    /// Sent to the watch by the iPhone, which alone can stop it.
    case receiving(percent: Int)
    /// An album with only some of its songs here.
    case partial(missing: Int)
    /// Songs the server would not deliver after their retries; a Download
    /// queues them again.
    case failed
    case done
  }

  /// What the device holds of a collection. Main thread.
  struct Stored: Equatable {
    /// Its record, which Downloads lists it by and a playlist's update
    /// follows.
    var hasRecord = false
    /// The media ids of its songs whose files are here.
    var ids: Set<String> = []

    init() {}

    init(collectionId: String) {
      hasRecord = DownloadStore.hasRecord(collectionId: collectionId)
      ids = DownloadStore.storedMediaFileIds(collectionId: collectionId)
    }
  }

  /// The state of a collection's download, songs on their way first: its own
  /// downloads, a playlist's update while `isUpdating`, then what the iPhone
  /// still sends (`receiving`, the percent that arrived), which is on its
  /// way and not missing, so it comes before a failure. Else by the files
  /// here, with or without the record, and before `songs` are loaded: an
  /// album that lacks some of the songs listed is partial, while a playlist
  /// is a snapshot whose songs missing here are new ones its update brings.
  static func state(
    status: DownloadSession.Status, receiving: Int?, stored: Stored, songs: [Song],
    isPlaylist: Bool, isUpdating: Bool
  ) -> State {
    if case .downloading(let percent) = status {
      return isUpdating ? .updating(percent: percent) : .downloading(percent: percent)
    }
    if let receiving { return .receiving(percent: receiving) }
    if status == .failed { return .failed }
    guard !stored.ids.isEmpty else { return .none }
    let missing = isPlaylist ? 0 : songs.filter { !stored.ids.contains($0.playbackID) }.count
    return missing > 0 ? .partial(missing: missing) : .done
  }

  /// Stops the collection's download: its jobs, and with them a playlist's
  /// update and its place in the daily sync, of which an album has none.
  @MainActor static func cancel(_ id: String) {
    DownloadSession.shared.cancel(collectionId: id)
    PlaylistSync.shared.stop(id)
  }

  /// The art id a collection's download takes its cover from: an album's
  /// own, and a playlist's as the library lists it, a cover of its own
  /// before the mosaic of its albums. `playlist` is the listed one when the
  /// caller has it; else the cached list is asked, and a playlist it does
  /// not know gets its mosaic.
  static func coverArtId(for id: String, isPlaylist: Bool, playlist: Playlist? = nil) -> String {
    guard isPlaylist else { return Album.coverArtId(for: id) }
    let listed =
      playlist
      ?? LibraryCacheManager.shared.load([Playlist].self, forKey: .playlists)?
      .first { $0.id == id }
    return listed?.artId ?? Playlist.mosaicId(for: id)
  }

  /// Downloads the album; `underway` tells, once its songs are known,
  /// whether it is on its way already.
  @MainActor static func start(
    _ album: Album, underway: (String) -> Bool = { _ in false }
  ) async -> Outcome {
    let cover = coverArtId(for: album.id, isPlaylist: album.isPlaylist)
    return await start(album, cover: cover, underway: underway) {
      DownloadSession.shared.enqueue($0, complete: $1)
    }
  }

  /// Downloads the playlist with its cover.
  @MainActor static func start(
    _ playlist: Playlist, underway: (String) -> Bool = { _ in false }
  ) async -> Outcome {
    // A downloaded playlist with songs here is brought to the songs it has
    // now, which also takes out those that left. Not when it has none now:
    // a Download or Try again is no wish to lose the download, as its Update
    // is. Rows without their record are no download the update would follow.
    if DownloadStore.hasRecord(collectionId: playlist.id),
      !DownloadStore.downloadedMediaFileIds(collectionId: playlist.id).isEmpty
    {
      switch await PlaylistSync.shared.update(playlist, by: .download) {
      case .started, .kept: return .ready
      case .updated, .upToDate: return .downloaded
      case .empty:
        // Nothing is wanted now: a song that failed has nothing to retry.
        DownloadSession.shared.cancel(collectionId: playlist.id)
        return .downloaded
      case .superseded: return .underway
      // Without the server's list nothing is removed, and the songs that
      // failed here are started again below.
      case .unavailable, .notSaved: break
      }
    }
    let cover = coverArtId(for: playlist.id, isPlaylist: true, playlist: playlist)
    let outcome = await start(Album(from: playlist), cover: cover, underway: underway) {
      album, complete in
      var playlist = playlist
      playlist.songs = album.songs
      DownloadSession.shared.enqueue(playlist, complete: complete)
    }
    // A playlist downloaded here is one the daily sync follows.
    if outcome == .ready || outcome == .downloaded {
      PlaylistSync.shared.enrol(playlist.id)
    }
    return outcome
  }

  /// The collections whose songs are being asked.
  @MainActor private static var preparing: Set<String> = []

  /// `enqueue` takes the album and whether its songs are the server's whole
  /// list of it; `cover` is the art id its enqueue fetches the cover with.
  @MainActor private static func start(
    _ album: Album, cover: String, underway: (String) -> Bool,
    enqueue: (Album, Bool) -> Void
  ) async -> Outcome {
    guard preparing.insert(album.id).inserted else { return .underway }
    defer { preparing.remove(album.id) }
    let (outcome, prepared, complete) = await prepare(album)
    // Every song is here but the record is missing (left by an older build,
    // or a save that failed): Downloads and the sync know a collection by it.
    if outcome == .downloaded, !DownloadStore.hasRecord(collectionId: album.id) {
      DownloadStore.saveAlbum(prepared)
      DownloadSession.downloadCover(artId: cover, as: album.id)
    }
    let next = followUp(
      outcome: outcome, complete: complete,
      hasFailed: DownloadSession.shared.hasFailed(collectionId: album.id))
    switch next {
    case .enqueue:
      guard !underway(album.id) else { return .underway }
      enqueue(prepared, complete)
    case .cancelJobs:
      DownloadSession.shared.cancel(collectionId: album.id)
    case .retryFailed:
      enqueue(album, false)
      return .ready
    case .nothing: break
    }
    return outcome
  }

  /// What a Download does once its outcome is known.
  enum FollowUp: Equatable {
    /// Queues the songs prepared.
    case enqueue
    /// Drops the collection's jobs.
    case cancelJobs
    /// Queues the collection as its screen shows it, which starts its
    /// failed songs again, and answers `.ready`.
    case retryFailed
    case nothing
  }

  /// The step after `outcome`; `complete` says the songs are the server's
  /// whole list, `hasFailed` that songs of the collection failed for good.
  static func followUp(
    outcome: Outcome, complete: Bool, hasFailed: @autoclosure () -> Bool
  ) -> FollowUp {
    switch outcome {
    case .ready: .enqueue
    // Every song the server lists is here: a job left over is for a song
    // it no longer has.
    case .downloaded where complete: .cancelJobs
    // Offline the songs known are only those here; the session restarts
    // the failed ones they do not list.
    case .unavailable, .downloaded: hasFailed() ? .retryFailed : .nothing
    // Nothing is listed: a song that failed has nothing to retry.
    case .noSongs: .cancelJobs
    case .accountChanged, .underway: .nothing
    }
  }

  /// The outcome for `album` (a playlist when `isPlaylist`) with its songs,
  /// with the account guard and the check for songs already here; `complete`
  /// when the songs are the list the server just gave.
  @MainActor private static func prepare(
    _ album: Album
  ) async -> (outcome: Outcome, album: Album, complete: Bool) {
    let account = AuthService.shared.accountKey
    let answer = await serverSongs(of: album)
    return outcome(
      answer: answer, album: album,
      here: DownloadStore.storedMediaFileIds(collectionId: album.id),
      accountChanged: AuthService.shared.accountKey != account)
  }

  /// The outcome for `album` once the server's `answer` is in (nil without
  /// one): the album with the songs to take, and whether they are the list
  /// the server gave. `here` are the media ids of its songs on the device.
  static func outcome(
    answer: [Song]?, album: Album, here: @autoclosure () -> Set<String>, accountChanged: Bool
  ) -> (outcome: Outcome, album: Album, complete: Bool) {
    var album = album
    // An empty answer keeps what is known of an album, which may be gone
    // there. A playlist that answers without songs has none.
    let listed = answer.flatMap { $0.isEmpty && !album.isPlaylist ? nil : $0 }
    album.songs = listed ?? album.songs
    let complete = listed != nil
    guard !accountChanged else { return (.accountChanged, album, complete) }
    guard !album.songs.isEmpty else {
      return (answer == nil ? .unavailable : .noSongs, album, complete)
    }
    // A song is here only with its file: a row whose file is gone, as after
    // a restore that left the downloads out, downloads again.
    let here = here()
    guard album.songs.contains(where: { !here.contains($0.playbackID) }) else {
      return (.downloaded, album, complete)
    }
    return (.ready, album, complete)
  }

  /// The album's whole track list from the server: an album screen may show
  /// only the songs downloaded here. A downloaded playlist opened as an album
  /// asks for the playlist's. Without the server, the songs known. Also what
  /// a send to the watch takes.
  static func songs(of album: Album) async -> [Song] {
    let answer = await serverSongs(of: album)
    return answer.flatMap { $0.isEmpty ? nil : $0 } ?? album.songs
  }

  /// The server's list of the album's songs; nil without the server and
  /// when the request failed.
  private static func serverSongs(of album: Album) async -> [Song]? {
    guard ConnectivityMonitor.shared.canReachServer else { return nil }
    let request = album.isPlaylist ? LibraryAPI.getSongsByPlaylist : LibraryAPI.getSongFromAlbum
    return try? await request(album.id)
  }
}

extension CollectionDownload.Outcome {
  /// What either app tells the user, with its word for the `device` it runs
  /// on; nil for nothing, and for `.ready`, which each app says its own way.
  func message(device: String) -> String? {
    switch self {
    case .unavailable: .notAvailableOffline
    case .noSongs: "No songs to download"
    case .downloaded: "Already on this \(device)"
    case .ready, .accountChanged, .underway: nil
    }
  }
}
