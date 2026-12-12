//
//  LibraryAPI.swift
//  Ownwave
//

import Alamofire
import Foundation

private struct UpdatedAtOnly: Decodable {
  let updatedAt: String?
}

/// The library's requests to the server: albums, artists, playlists and songs,
/// stars and ratings, the play log, and song and cover downloads.
enum LibraryAPI {
  /// Whether the server has the song starred; nil when it could not tell.
  static func isStarred(songId: String) async -> Bool? {
    let params: [String: Any] = [
      "_start": 0, "_end": 1, "id": songId,
    ]

    let response: DataResponse<[Song], AFError> =
      await APIManager.shared.ndRequest(endpoint: API.NDEndpoint.getSong, parameters: params)
    return response.value.map { $0.first?.starred ?? false }
  }

  /// Stars a song, album or artist; Navidrome takes all three as `id`.
  static func star(id: String) async throws {
    try await APIManager.shared.subsonicAction(
      endpoint: API.SubsonicEndpoint.star, parameters: ["id": id])
  }

  static func unstar(id: String) async throws {
    try await APIManager.shared.subsonicAction(
      endpoint: API.SubsonicEndpoint.unstar, parameters: ["id": id])
  }

  /// Rates a song, album or artist 1 to 5; 0 removes its rating. Navidrome
  /// takes all three as `id`.
  static func setRating(id: String, rating: Int) async throws {
    try await APIManager.shared.subsonicAction(
      endpoint: API.SubsonicEndpoint.setRating, parameters: ["id": id, "rating": rating])
  }

  /// Every song the account rated, with its rating.
  static func getRatedSongs() async throws -> [Song] {
    try await ndList(API.NDEndpoint.getSong, ["has_rating": "true", "_start": 0, "_end": 0])
  }

  /// Every album the account rated, with its rating.
  static func getRatedAlbums() async throws -> [Album] {
    try await ndList(API.NDEndpoint.getAlbum, ["has_rating": "true", "_start": 0, "_end": 0])
  }

  /// Every artist the account rated, with its rating.
  static func getRatedArtists() async throws -> [Artist] {
    try await ndList(API.NDEndpoint.getArtists, ["has_rating": "true", "_start": 0, "_end": 0])
  }

  /// The server's version, nil when it does not say or does not answer.
  static func serverVersion() async -> String? {
    let response: DataResponse<SubsonicEnvelope<BasicResponse>, AFError> =
      await APIManager.shared.subsonicRequest(endpoint: API.SubsonicEndpoint.ping, parameters: nil)
    return response.value?.subsonicResponse.serverVersion
  }

  /// Every liked song, album and artist of the account.
  static func getStarred() async throws -> (songs: [Song], collections: StarredCollections) {
    let response: DataResponse<SubsonicEnvelope<Starred2>, AFError> =
      await APIManager.shared.subsonicRequest(
        endpoint: API.SubsonicEndpoint.getStarred2, parameters: nil)
    let starred = try response.result.get()
      .payload { $0 ?? Starred2(song: nil, album: nil, artist: nil) }
    return (starred.songs, starred.collections)
  }

  /// An album's songs in its track order.
  static func getSongFromAlbum(id: String) async throws -> [Song] {
    let songs: [Song] = try await ndList(
      API.NDEndpoint.getSong,
      ["_start": 0, "_end": 0, "_order": "ASC", "_sort": "album", "album_id": id])
    return songs.sorted(by: Song.albumOrder)
  }

  static func getAlbum() async throws -> [Album] {
    try await ndList(
      API.NDEndpoint.getAlbum, ["_start": 0, "_end": 0, "_order": "ASC", "_sort": "name"])
  }

  static func getArtists() async throws -> [Artist] {
    try await ndList(
      API.NDEndpoint.getArtists, ["_start": 0, "_end": 0, "_order": "ASC", "_sort": "name"])
  }

  static func getAlbumsByArtist(id: String) async throws -> [Album] {
    try await ndList(
      API.NDEndpoint.getAlbum,
      [
        "_start": 0, "_end": 0, "_order": "ASC", "_sort": "max_year desc,date desc",
        "artist_id": id,
      ])
  }

  static func getPlaylists() async throws -> [Playlist] {
    try await ndList(
      API.NDEndpoint.getPlaylists, ["_start": 0, "_end": 0, "_order": "ASC", "_sort": "name"])
  }

  /// A playlist's songs in its order. Reading them is what makes the server
  /// build a smart playlist from its rules again.
  static func getSongsByPlaylist(id: String) async throws -> [Song] {
    try await ndList(
      "\(API.NDEndpoint.getPlaylists)/\(id)/tracks",
      ["playlist_id": id, "_start": 0, "_end": 0, "_order": "ASC", "_sort": "id"])
  }

  /// Creates a smart playlist, private to its owner; the server's id of it.
  static func createPlaylist(name: String, rules: SmartRules) async throws -> String {
    struct Created: Decodable { let id: String }
    let data = try await APIManager.shared.ndWrite(
      .post, endpoint: API.NDEndpoint.getPlaylists,
      body: .object(["name": .string(name), "public": .bool(false), "rules": rules.raw]))
    return try JSONDecoder().decode(Created.self, from: data).id
  }

  /// Changes a playlist's name and, when given, its rules, which replace the
  /// stored ones whole. What is not sent stays as it is.
  static func updatePlaylist(id: String, name: String, rules: SmartRules? = nil) async throws {
    var body: [String: JSONValue] = ["name": .string(name)]
    if let rules { body["rules"] = rules.raw }
    try await APIManager.shared.ndWrite(
      .put, endpoint: "\(API.NDEndpoint.getPlaylists)/\(id)", body: .object(body))
  }

  /// Creates a playlist of `songIds` in their order, private to its owner;
  /// the server's id of it.
  static func createPlaylist(name: String, songIds: [String]) async throws -> String {
    let response: DataResponse<SubsonicEnvelope<CreatedPlaylist>, AFError> =
      await APIManager.shared.subsonicPost(
        endpoint: API.SubsonicEndpoint.createPlaylist,
        form: PlaylistForm.Create(name: name, songId: songIds))
    guard let id = try response.result.get().payload({ $0?.id }) else {
      throw AFError.responseSerializationFailed(reason: .inputDataNilOrZeroLength)
    }
    return id
  }

  /// Changes a playlist of picked songs in one request: a new name when
  /// given, its first `replacing` songs taken out, then `adding` appended in
  /// their order. With `replacing` at or above its length the playlist
  /// becomes `adding`; rows past its end are ignored by the server.
  static func changePlaylist(
    id: String, name: String? = nil, replacing: Int = 0, adding songIds: [String]
  ) async throws {
    let response: DataResponse<SubsonicEnvelope<BasicResponse>, AFError> =
      await APIManager.shared.subsonicPost(
        endpoint: API.SubsonicEndpoint.updatePlaylist,
        form: PlaylistForm.Change(
          playlistId: id, name: name, songIndexToRemove: Array(0..<replacing),
          songIdToAdd: songIds))
    if let failure = try response.result.get().failure { throw failure }
  }

  static func deletePlaylist(id: String) async throws {
    try await APIManager.shared.ndWrite(
      .delete, endpoint: "\(API.NDEndpoint.getPlaylists)/\(id)")
  }

  /// The genre names of the library, by name.
  static func getGenres() async throws -> [String] {
    struct Genre: Decodable { let name: String }
    let genres: [Genre] = try await ndList(
      API.NDEndpoint.getGenres, ["_start": 0, "_end": 0, "_order": "ASC", "_sort": "name"])
    return genres.map(\.name)
  }

  /// A whole list from Navidrome's own API.
  private static func ndList<T: Decodable>(
    _ endpoint: String, _ parameters: [String: Any]
  ) async throws -> [T] {
    let response: DataResponse<[T], AFError> =
      await APIManager.shared.ndRequest(endpoint: endpoint, parameters: parameters)
    return try response.result.get()
  }

  /// The stamp of the server's `entity` list ("song", "album", ...), from a
  /// one item request.
  static func getLibraryStamp(entity: String) async throws -> LibraryStamp {
    let params: [String: Any] = ["_start": 0, "_end": 1, "_sort": "updated_at", "_order": "DESC"]

    let response: DataResponse<[UpdatedAtOnly], AFError> =
      await APIManager.shared.ndRequest(endpoint: "/api/\(entity)", parameters: params)
    let items = try response.result.get()
    let total = response.response?.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
    return LibraryStamp(total: total, newestUpdatedAt: items.first?.updatedAt)
  }

  /// One page of the song library, most recently changed first.
  static func getSongsPage(start: Int, end: Int) async throws -> [SongPageItem] {
    let params: [String: Any] = [
      "_start": start, "_end": end, "_sort": "updated_at", "_order": "DESC",
    ]

    return try await ndList(API.NDEndpoint.getSong, params)
  }

  /// One page of the server's play log, highest id first, with the log's size.
  static func getScrobblePage(start: Int, end: Int) async throws -> (
    rows: [ScrobbleRow], total: Int?
  ) {
    let params: [String: Any] = ["_start": start, "_end": end, "_sort": "id", "_order": "DESC"]

    let response: DataResponse<[ScrobbleRow], AFError> =
      await APIManager.shared.ndRequest(endpoint: API.NDEndpoint.getScrobbles, parameters: params)
    let rows = try response.result.get()
    let total = response.response?.value(forHTTPHeaderField: "X-Total-Count").flatMap(Int.init)
    return (rows, total)
  }

  /// The plays the server logged from `from` to `to`, Unix seconds, both
  /// included.
  static func getScrobbles(from: Int64, to: Int64) async throws -> [ScrobbleRow] {
    let params: [String: Any] = [
      "_start": 0, "_end": 50, "_sort": "id", "_order": "DESC", "from": from, "to": to,
    ]

    let response: DataResponse<[ScrobbleRow], AFError> =
      await APIManager.shared.ndRequest(endpoint: API.NDEndpoint.getScrobbles, parameters: params)
    return try response.result.get()
  }

  /// Downloads the cover art `artId` as the stored cover of `id`; without
  /// `overwrite` a cover already stored stays.
  static func downloadCover(artId: String, as id: String, overwrite: Bool = true) async throws {
    let params: [String: Any] = ["id": artId, "size": AppPlatform.coverArtSize]

    let tempFile = try await APIManager.shared.subsonicDownload(
      endpoint: API.SubsonicEndpoint.coverArt, parameters: params)
    try LocalFileManager.shared.moveFile(
      source: tempFile,
      target: LocalFileManager.shared.fileURL(for: DownloadStore.coverPath(id: id)),
      forceOverride: overwrite)
  }

  /// The download of one song for `DownloadSession`: the original file for
  /// `kbps` 0, else an MP3 the server converts, which has no length.
  static func downloadRequest(mediaFileId: String, kbps: Int) -> URLRequest? {
    guard !UserDefaultsManager.serverBaseURL.isEmpty else { return nil }
    let format = TranscodingSettings.convertedFormat(kbps: kbps) ?? TranscodingSettings.sourceFormat
    let params: [String: Any] = ["id": mediaFileId, "format": format, "bitrate": kbps]
    return URL(string: subsonicURL(endpoint: API.SubsonicEndpoint.download, parameters: params))
      .map { URLRequest(url: $0) }
  }
}

/// The bodies of the Subsonic playlist writes, their fields in the order
/// sent.
enum PlaylistForm {
  struct Create: Encodable {
    let name: String
    let songId: [String]
  }

  struct Change: Encodable {
    let playlistId: String
    let name: String?
    let songIndexToRemove: [Int]
    let songIdToAdd: [String]
  }
}
