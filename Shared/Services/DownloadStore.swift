//
//  DownloadStore.swift
//  Ownwave
//

import Foundation

/// The downloaded albums and playlists: their records in Core Data and their
/// files and covers on disk.
enum DownloadStore {
  // Downloads live in one folder per collection (album or playlist) named by
  // its id, with files named by media file id, so equal titles or track
  // numbers can never overwrite each other. Covers are stored once per album
  // or playlist id.
  static func downloadPath(collectionId: String, mediaFileId: String, suffix: String) -> String {
    "\(collectionFolder(id: collectionId))/\(mediaFileId).\(suffix)"
  }

  private static func collectionFolder(id: String) -> String {
    "\(LocalFileManager.mediaFolder)/\(id)"
  }

  static func coverPath(id: String) -> String {
    "\(LocalFileManager.mediaFolder)/covers/\(id).png"
  }

  /// The downloaded file for a media id, if one exists on disk. Main thread.
  static func downloadedFileURL(mediaFileId id: String) -> URL? {
    // A song downloaded in two collections has two rows; one whose file is
    // gone must not hide the other's.
    guard
      let localPath = CoreDataManager.shared.getRecordByKey(
        entity: SongEntity.self, key: \SongEntity.mediaFileId, value: id
      ).first(where: hasFile)?.fileURL
    else { return nil }

    return LocalFileManager.shared.fileURL(for: localPath)
  }

  /// A downloaded or stream-cached copy of the song, if one exists. Main thread.
  static func localFileURL(mediaFileId id: String) -> URL? {
    downloadedFileURL(mediaFileId: id) ?? StreamCacheManager.shared.cachedFileURL(mediaFileId: id)
  }

  /// The downloaded albums and playlists, each as an album.
  static func downloadedAlbums() -> [Album] {
    CoreDataManager.shared.getRecordsByEntity(entity: PlaylistEntity.self).map { entity in
      var album = Album(from: entity)
      album.isPlaylist = isPlaylistDownload(id: album.id)
      return album
    }
  }

  static func getSongsByAlbumId(albumId: String) -> [Song] {
    let sortByDiscNumber = NSSortDescriptor(key: "discNumber", ascending: true)
    let sortByTrackNumber = NSSortDescriptor(key: "trackNumber", ascending: true)

    return CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: albumId,
      sortDescriptors: [sortByDiscNumber, sortByTrackNumber]
    ).map(Song.init)
  }

  static func getPlaylistSongs(playlistId: String) -> [Song] {
    let sortByPosition = NSSortDescriptor(key: "position", ascending: true)
    let sortByTrackNumber = NSSortDescriptor(key: "trackNumber", ascending: true)

    let songs = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: playlistId,
      sortDescriptors: [sortByPosition, sortByTrackNumber]
    ).map(Song.init)
    return repeats.load()[playlistId].map { ordered(songs, by: $0) } ?? songs
  }

  /// `songs` as `sequence` (media ids) lists them, one as often as it names
  /// it, then those it does not name.
  static func ordered(_ songs: [Song], by sequence: [String]) -> [Song] {
    let byMediaFileId = Dictionary(songs.map { ($0.mediaFileId, $0) }) { first, _ in first }
    let listed = Set(sequence)
    return sequence.compactMap { byMediaFileId[$0] }
      + songs.filter { !listed.contains($0.mediaFileId) }
  }

  /// The order (media ids) of each downloaded playlist that holds a song
  /// more than once. A download has one row and one file per song, so the
  /// rows alone cannot say where a song plays again.
  static let repeats = JSONFile<[String: [String]]>(
    fileURL: URL.applicationSupportDirectory.appendingPathComponent("playlist-repeats.json"),
    label: "playlist repeats", empty: [:])

  private static func setRepeats(_ sequence: [String]?, of playlistId: String) {
    var sequences = repeats.load()
    guard sequences[playlistId] != sequence else { return }
    sequences[playlistId] = sequence
    repeats.save(sequences)
  }

  /// A playlist's downloaded song is stored as "pl:<playlist>:<media file>",
  /// so a song in two playlists, or in a playlist and its album, has a row
  /// in each.
  private static let playlistSongPrefix = "pl:"

  static func isPlaylistDownload(id: String) -> Bool {
    let songs = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: id, limit: 1)

    return songs.first?.id?.hasPrefix(playlistSongPrefix) ?? false
  }

  /// The album's downloaded cover, if one is on disk.
  static func downloadedCoverPath(albumId: String) -> String? {
    guard !albumId.isEmpty else { return nil }
    let path = LocalFileManager.shared.fileURL(for: Self.coverPath(id: albumId)).path
    return FileManager.default.fileExists(atPath: path) ? path : nil
  }

  /// The path of the album's cover on the device: its download, else the
  /// cover cache, else empty. The views fetch a missing one themselves.
  static func coverURL(albumId: String) -> String {
    downloadedCoverPath(albumId: albumId)
      ?? CoverArtCacheManager.shared.cachedFilePath(albumId: albumId) ?? ""
  }

  /// `suffix` and `bitRate` describe the file as downloaded, which may be
  /// converted from the song's original.
  /// False when the record could not be saved.
  @discardableResult
  static func saveDownload(
    albumId: String, albumName: String?, song: Song, suffix: String, bitRate: Int,
    isFromPlaylist: Bool = false, playlistIndex: Int = -1
  ) -> Bool {
    let songId = isFromPlaylist ? "\(playlistSongPrefix)\(albumId):\(song.mediaFileId)" : song.id
    let position = isFromPlaylist ? Int32(playlistIndex) : Int32(-1)

    let checkExistingSong = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.id, value: songId, limit: 1)

    let fileURL = Self.downloadPath(
      collectionId: albumId, mediaFileId: isFromPlaylist ? song.mediaFileId : song.id,
      suffix: suffix)

    let resolvedAlbumName = !song.albumName.isEmpty ? song.albumName : (albumName ?? "")

    // A download at another bitrate has another suffix; the old file goes.
    var replacedFile: String?
    if let existingSong = checkExistingSong.first {
      if let old = existingSong.fileURL, !old.isEmpty, old != fileURL { replacedFile = old }
      existingSong.fileURL = fileURL
      existingSong.albumName = resolvedAlbumName
      existingSong.songAlbumId = song.albumId
      existingSong.suffix = suffix
      existingSong.bitRate = Int64(bitRate)
      existingSong.position = position
      existingSong.explicitStatus = song.explicitStatus.rawValue
    } else {
      let downloadedSong = SongEntity(context: CoreDataManager.shared.viewContext)

      downloadedSong.albumId = albumId
      downloadedSong.songAlbumId = song.albumId
      downloadedSong.albumName = resolvedAlbumName
      downloadedSong.id = songId
      downloadedSong.title = song.title
      downloadedSong.artistName = song.artist
      downloadedSong.bitRate = Int64(bitRate)
      downloadedSong.sampleRate = Int32(song.sampleRate)
      downloadedSong.discNumber = Int16(song.discNumber)
      downloadedSong.trackNumber = Int16(song.trackNumber)
      downloadedSong.suffix = suffix
      downloadedSong.duration = song.duration
      downloadedSong.fileURL = fileURL
      downloadedSong.mediaFileId = isFromPlaylist ? song.mediaFileId : song.id
      downloadedSong.position = position
      downloadedSong.explicitStatus = song.explicitStatus.rawValue
    }

    guard CoreDataManager.shared.saveRecord() else { return false }
    if let replacedFile {
      try? FileManager.default.removeItem(at: LocalFileManager.shared.fileURL(for: replacedFile))
    }
    return true
  }

  /// The downloaded collection record for `id`, reused when it exists so a
  /// repeated download updates it instead of colliding with it.
  private static func collectionEntity(id: String) -> PlaylistEntity {
    CoreDataManager.shared.getRecordByKey(
      entity: PlaylistEntity.self, key: \PlaylistEntity.id, value: id, limit: 1
    ).first ?? PlaylistEntity(context: CoreDataManager.shared.viewContext)
  }

  /// Whether the collection has its record, with or without songs.
  static func hasRecord(collectionId: String) -> Bool {
    !CoreDataManager.shared.getRecordByKey(
      entity: PlaylistEntity.self, key: \PlaylistEntity.id, value: collectionId, limit: 1
    ).isEmpty
  }

  static func saveAlbum(_ albumToDownload: Album) {
    let album = collectionEntity(id: albumToDownload.id)

    album.id = albumToDownload.id
    album.name = albumToDownload.name
    album.genre = albumToDownload.genre
    album.minYear = Int64(albumToDownload.minYear)
    album.artistName = albumToDownload.artist
    album.albumArtist = albumToDownload.albumArtist
    album.explicitStatus = albumToDownload.explicitStatus.rawValue

    if !CoreDataManager.shared.saveRecord() {
      RequestLog.shared.note("download record \(albumToDownload.name) not saved")
    }
  }

  /// Media ids of the collection's downloaded songs.
  static func downloadedMediaFileIds(collectionId: String) -> Set<String> {
    Set(
      CoreDataManager.shared.getRecordByKey(
        entity: SongEntity.self, key: \SongEntity.albumId, value: collectionId
      ).compactMap(\.mediaFileId))
  }

  /// Media ids of the collection's songs whose files are on disk: what a
  /// removal of its other songs may count on.
  static func storedMediaFileIds(collectionId: String) -> Set<String> {
    Set(
      CoreDataManager.shared.getRecordByKey(
        entity: SongEntity.self, key: \SongEntity.albumId, value: collectionId
      ).withFiles().compactMap(\.mediaFileId))
  }

  private static func hasFile(_ song: SongEntity) -> Bool {
    guard let path = song.fileURL, !path.isEmpty else { return false }
    return LocalFileManager.shared.fileExists(fileName: path)
  }

  /// Which of `paths` (relative to `root`) have their file, with one listing
  /// per folder rather than one look per file: a collection's songs share
  /// its folder. A folder that cannot be listed holds none.
  static func existing(
    _ paths: [String], in root: URL = LocalFileManager.shared.documentsDirectory
  ) -> Set<String> {
    var listings: [String: Set<String>] = [:]
    return Set(
      paths.filter { path in
        let folder = (path as NSString).deletingLastPathComponent
        let names =
          listings[folder]
          ?? Set(
            (try? FileManager.default.contentsOfDirectory(
              atPath: root.appendingPathComponent(folder).path)) ?? [])
        listings[folder] = names
        return names.contains((path as NSString).lastPathComponent)
      })
  }

  /// Drops the collection's rows whose file is gone, so those songs are
  /// downloaded again instead of counted as here.
  static func dropRowsWithoutFiles(collectionId: String) {
    let rows = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: collectionId
    ).filter { !hasFile($0) }
    guard !rows.isEmpty else { return }
    rows.forEach(CoreDataManager.shared.viewContext.delete)
    CoreDataManager.shared.saveRecord()
  }

  enum RemovalError: Error { case notSaved }

  /// Removes a downloaded playlist's songs other than `keeping` (media ids):
  /// their rows, then their files and the covers no row or collection uses
  /// any more. The playlist's record, folder and own cover stay. Throws
  /// while the rows could not be removed, with nothing changed; a file left
  /// behind only takes space until the download is removed.
  @discardableResult
  static func removeSongs(collectionId: String, keeping: Set<String>) throws -> Bool {
    let removed = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: collectionId
    ).filter { !keeping.contains($0.mediaFileId ?? "") }
    guard !removed.isEmpty else { return false }
    let files = removed.compactMap(\.fileURL).filter { !$0.isEmpty }
    let albums = Set(removed.compactMap(\.songAlbumId)).filter { !$0.isEmpty }

    removed.forEach(CoreDataManager.shared.viewContext.delete)
    guard CoreDataManager.shared.saveRecord() else { throw RemovalError.notSaved }

    // After the save: the rows left and every record still stand for theirs.
    let songs = CoreDataManager.shared.getRecordsByEntity(entity: SongEntity.self)
    let records = CoreDataManager.shared.getRecordsByEntity(entity: PlaylistEntity.self)
    let covers = unusedCovers(
      among: albums, songAlbums: songs.compactMap(\.songAlbumId), records: records.compactMap(\.id))
    for path in files + covers.map({ coverPath(id: $0) }) {
      let url = LocalFileManager.shared.fileURL(for: path)
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      do {
        try FileManager.default.removeItem(at: url)
      } catch {
        RequestLog.shared.note("download file not removed: \(error.localizedDescription)")
      }
    }
    DownloadSession.shared.songsRemoved.send(collectionId)
    DownloadSession.shared.downloadsRemoved.send()
    return true
  }

  /// The ids among `candidates` whose cover nothing uses any more. Covers
  /// are kept per album id: a playlist stores those of its tracks' albums,
  /// the same files a download of such an album uses. `songAlbums` are the
  /// albums of the songs that stay downloaded, `records` the collections
  /// that stay.
  static func unusedCovers(
    among candidates: Set<String>, songAlbums: [String], records: [String]
  ) -> Set<String> {
    candidates.subtracting(songAlbums).subtracting(records).filter { !$0.isEmpty }
  }

  /// Puts a downloaded playlist's songs in `order` (media ids): the songs
  /// the order does not name go after them as they were ordered, and an
  /// order that names a song twice is kept whole for `getPlaylistSongs`. Nothing is kept for a
  /// playlist that is not downloaded.
  static func setPlaylistPositions(playlistId: String, order: [String]) {
    guard hasRecord(collectionId: playlistId) else { return }
    setRepeats(repeatSequence(order), of: playlistId)
    let rows = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: playlistId,
      sortDescriptors: [NSSortDescriptor(key: "position", ascending: true)])
    let places = positions(rows: rows.map { $0.mediaFileId ?? "" }, order: order)
    var changed = false
    for (row, position) in zip(rows, places) where row.position != position {
      row.position = position
      changed = true
    }
    if changed { CoreDataManager.shared.saveRecord() }
  }

  /// The position of each of a playlist's `rows` (media ids, as they are
  /// ordered now) under `order`: where the order first names it, and for
  /// the songs it does not name the places after it, in the order they had.
  static func positions(rows: [String], order: [String]) -> [Int32] {
    let place = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
    var next = order.count
    return rows.map { id in
      if let named = place[id] { return Int32(named) }
      defer { next += 1 }
      return Int32(next)
    }
  }

  /// The order to keep whole for a playlist that names a song more than
  /// once; nil for one that does not, whose rows say it all.
  static func repeatSequence(_ order: [String]) -> [String]? {
    Set(order).count < order.count ? order : nil
  }

  /// The number of downloaded songs per collection id (album or playlist),
  /// counted as `storedMediaFileIds` counts them, in one fetch and one
  /// listing per collection folder. A collection without songs is missing.
  static func downloadedSongCounts() -> [String: Int] {
    var ids: [String: Set<String>] = [:]
    for song in CoreDataManager.shared.getRecordsByEntity(entity: SongEntity.self).withFiles() {
      guard let collection = song.albumId, let mediaFileId = song.mediaFileId else { continue }
      ids[collection, default: []].insert(mediaFileId)
    }
    return ids.mapValues(\.count)
  }

  /// Media ids that play without the server: downloaded with their file
  /// here, or stream cached.
  static func localMediaFileIds() -> Set<String> {
    Set(
      CoreDataManager.shared.getRecordsByEntity(entity: SongEntity.self).withFiles()
        .compactMap(\.mediaFileId)
    )
    .union(StreamCacheManager.shared.readyMediaFileIds())
  }

  /// The songs that can play now: all of them while the server answers,
  /// else those `localMediaFileIds` holds.
  static func playableNow(_ songs: [Song]) -> [Song] {
    guard !ConnectivityMonitor.shared.canReachServer else { return songs }
    let local = localMediaFileIds()
    return songs.filter { local.contains($0.playbackID) }
  }

  /// Whether the collection has its record and a song with its file here.
  static func checkIfAlbumDownloaded(albumID: String) -> Bool {
    hasRecord(collectionId: albumID)
      && !CoreDataManager.shared.getRecordByKey(
        entity: SongEntity.self, key: \SongEntity.albumId, value: albumID
      ).withFiles().isEmpty
  }

  /// Removes a downloaded album or playlist: every song file at its stored
  /// path, the collection folder and the covers no other download uses, then
  /// its records. Records go even when a folder is already missing, so
  /// nothing is left dangling. Throws for a file that could not be removed,
  /// with the records kept, and for records that could not.
  static func removeDownloadedCollection(id: String) throws {
    // A song still downloading would bring the collection back.
    DownloadSession.shared.cancel(collectionId: id)

    let songs = CoreDataManager.shared.getRecordByKey(
      entity: SongEntity.self, key: \SongEntity.albumId, value: id)

    // Before the rows go: the other collections' songs and records stay.
    let others = CoreDataManager.shared.getRecordsByEntity(entity: SongEntity.self)
      .filter { $0.albumId != id }
    let records = CoreDataManager.shared.getRecordsByEntity(entity: PlaylistEntity.self)
      .compactMap(\.id).filter { $0 != id }
    let covers = unusedCovers(
      among: Set([id] + songs.compactMap(\.songAlbumId)),
      songAlbums: others.compactMap(\.songAlbumId), records: records)

    var paths = songs.compactMap(\.fileURL).filter { !$0.isEmpty }
    paths += [collectionFolder(id: id)] + covers.map { Self.coverPath(id: $0) }

    for path in paths {
      let url = LocalFileManager.shared.fileURL(for: path)
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      try FileManager.default.removeItem(at: url)
    }

    // Rows and record in one save, so neither is left without the other.
    let context = CoreDataManager.shared.viewContext
    songs.forEach(context.delete)
    CoreDataManager.shared.getRecordByKey(
      entity: PlaylistEntity.self, key: \PlaylistEntity.id, value: id
    ).forEach(context.delete)
    guard CoreDataManager.shared.saveRecord() else {
      // The files are gone all the same, which the screens must show.
      DownloadSession.shared.downloadsRemoved.send()
      throw RemovalError.notSaved
    }
    setRepeats(nil, of: id)
    DownloadSession.shared.downloadsRemoved.send()
  }

  /// Removes every download with its records, also when the media folder is
  /// already missing.
  static func removeAllDownloads() {
    // A song still downloading would come back.
    DownloadSession.shared.cancelAll()
    LocalFileManager.shared.deleteDownloadedAlbums { result in
      switch result {
      case .success:
        CoreDataManager.shared.clearDownloads()
        repeats.save([:])
        DownloadSession.shared.downloadsRemoved.send()
      case .failure(let error):
        RequestLog.shared.note("downloads not removed: \(error.localizedDescription)")
      }
    }
  }
}

extension [SongEntity] {
  /// The download rows whose file is on disk: a song is here only with it.
  func withFiles() -> [SongEntity] {
    let present = DownloadStore.existing(compactMap(\.fileURL).filter { !$0.isEmpty })
    return filter { $0.fileURL.map(present.contains) ?? false }
  }
}
