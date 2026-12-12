//
//  Song.swift
//  Ownwave
//

import Foundation

struct Song: Codable, Identifiable, Hashable {
  let id: String
  let title: String
  let artist: String
  let albumId: String
  let albumName: String
  let trackNumber: Int
  let discNumber: Int
  let bitRate: Int
  let sampleRate: Int
  let suffix: String
  let duration: Double
  let explicitStatus: ExplicitStatus

  var mediaFileId: String = ""
  var starred: Bool = false

  // Server metadata for smart shuffle, absent from downloads and the queue.
  var genre: String?
  var genres: [String]?
  var year: Int?
  var playCount: Int?
  var rating: Int?
  var starredAt: String?
  var artistId: String?
  var albumArtistId: String?
  /// The ReplayGain track gain in dB (Loudness); nil for a file without the tag.
  var trackGain: Double?

  var isExplicit: Bool {
    explicitStatus.isExplicit
  }

  enum CodingKeys: String, CodingKey {
    case id
    case title
    case artist
    case albumId
    case albumName = "album"
    case trackNumber
    case discNumber
    case bitRate
    case sampleRate
    case suffix
    case duration
    case mediaFileId
    case starred
    case explicitStatus
    case genre
    case genres
    case year
    case playCount
    case rating
    case starredAt
    case artistId
    case albumArtistId
    case trackGain = "rgTrackGain"
  }

  /// The shape of an entry in the server's `genres` list; only the name is kept.
  private struct GenreName: Codable {
    let name: String
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.id = try container.decode(String.self, forKey: .id)
    self.title = try container.decode(String.self, forKey: .title)
    self.artist = try container.decode(String.self, forKey: .artist)
    self.albumId = try container.decode(String.self, forKey: .albumId)
    self.albumName = try container.decodeIfPresent(String.self, forKey: .albumName) ?? ""

    self.trackNumber = try container.decode(Int.self, forKey: .trackNumber)
    self.discNumber = try container.decode(Int.self, forKey: .discNumber)
    self.bitRate = try container.decode(Int.self, forKey: .bitRate)
    self.sampleRate = try container.decode(Int.self, forKey: .sampleRate)
    self.suffix = try container.decode(String.self, forKey: .suffix)
    self.duration = try container.decode(Double.self, forKey: .duration)
    self.mediaFileId = try container.decodeIfPresent(String.self, forKey: .mediaFileId) ?? ""
    self.starred = try container.decodeIfPresent(Bool.self, forKey: .starred) ?? false
    self.explicitStatus = ExplicitStatus(
      from: try container.decodeIfPresent(String.self, forKey: .explicitStatus))
    // Metadata is optional: a field of an unexpected type must not fail the song.
    self.genre = try? container.decodeIfPresent(String.self, forKey: .genre)
    self.genres = (try? container.decodeIfPresent([GenreName].self, forKey: .genres))?.map(\.name)
    self.year = try? container.decodeIfPresent(Int.self, forKey: .year)
    self.playCount = try? container.decodeIfPresent(Int.self, forKey: .playCount)
    self.rating = try? container.decodeIfPresent(Int.self, forKey: .rating)
    self.starredAt = try? container.decodeIfPresent(String.self, forKey: .starredAt)
    self.artistId = try? container.decodeIfPresent(String.self, forKey: .artistId)
    self.albumArtistId = try? container.decodeIfPresent(String.self, forKey: .albumArtistId)
    self.trackGain = try? container.decodeIfPresent(Double.self, forKey: .trackGain)
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)

    try container.encode(id, forKey: .id)
    try container.encode(title, forKey: .title)
    try container.encode(artist, forKey: .artist)
    try container.encode(albumId, forKey: .albumId)
    try container.encode(albumName, forKey: .albumName)
    try container.encode(trackNumber, forKey: .trackNumber)
    try container.encode(discNumber, forKey: .discNumber)
    try container.encode(bitRate, forKey: .bitRate)
    try container.encode(sampleRate, forKey: .sampleRate)
    try container.encode(suffix, forKey: .suffix)
    try container.encode(duration, forKey: .duration)
    try container.encode(mediaFileId, forKey: .mediaFileId)
    try container.encode(starred, forKey: .starred)
    try container.encode(explicitStatus.rawValue, forKey: .explicitStatus)
    try container.encodeIfPresent(genre, forKey: .genre)
    try container.encodeIfPresent(genres?.map(GenreName.init), forKey: .genres)
    try container.encodeIfPresent(year, forKey: .year)
    try container.encodeIfPresent(playCount, forKey: .playCount)
    try container.encodeIfPresent(rating, forKey: .rating)
    try container.encodeIfPresent(starredAt, forKey: .starredAt)
    try container.encodeIfPresent(artistId, forKey: .artistId)
    try container.encodeIfPresent(albumArtistId, forKey: .albumArtistId)
    try container.encodeIfPresent(trackGain, forKey: .trackGain)
  }

  init(
    id: String, title: String, albumId: String, albumName: String, artist: String,
    trackNumber: Int, discNumber: Int,
    bitRate: Int,
    sampleRate: Int,
    suffix: String, duration: Double, mediaFileId: String,
    explicitStatus: ExplicitStatus = .unknown
  ) {
    self.id = id
    self.title = title
    self.artist = artist
    self.albumId = albumId
    self.albumName = albumName
    self.trackNumber = trackNumber
    self.discNumber = discNumber
    self.bitRate = bitRate
    self.sampleRate = sampleRate
    self.suffix = suffix
    self.duration = duration
    self.mediaFileId = mediaFileId
    self.explicitStatus = explicitStatus
  }

  init(from cache: CacheEntity) {
    self.id = cache.mediaFileId ?? ""
    self.title = cache.title ?? "Unknown"
    self.artist = cache.artistName ?? "Unknown"
    self.albumId = cache.albumId ?? ""
    self.albumName = cache.albumName ?? ""
    self.trackNumber = 0
    self.discNumber = 0
    self.bitRate = Int(cache.bitRate)
    self.sampleRate = Int(cache.sampleRate)
    self.suffix = cache.suffix ?? ""
    self.duration = cache.duration
    self.mediaFileId = cache.mediaFileId ?? ""
    self.explicitStatus = ExplicitStatus(from: cache.explicitStatus)
  }

  init(from queue: QueueEntity) {
    self.id = queue.id ?? ""
    self.title = queue.title
    self.artist = queue.artist
    self.albumId = queue.albumId ?? ""
    self.albumName = queue.albumName ?? ""
    self.trackNumber = 0
    self.discNumber = 0
    self.bitRate = Int(queue.bitRate)
    self.sampleRate = Int(queue.sampleRate)
    self.suffix = queue.suffix ?? ""
    self.duration = queue.duration
    self.explicitStatus = ExplicitStatus(from: queue.explicitStatus)
  }

  init(from song: SongEntity) {
    self.id = song.id ?? ""
    self.title = song.title ?? "N/A"
    self.artist = song.artistName ?? "N/A"
    // `albumId` is the collection the song was downloaded with, a playlist's
    // id for a playlist download; records older than model 6 only have that.
    self.albumId = song.songAlbumId ?? song.albumId ?? ""
    self.albumName = song.albumName ?? ""
    self.trackNumber = Int(song.trackNumber)
    self.discNumber = Int(song.discNumber)
    self.bitRate = Int(song.bitRate)
    self.sampleRate = Int(song.sampleRate)
    self.suffix = song.suffix ?? "N/A"
    self.duration = song.duration
    self.mediaFileId = song.mediaFileId ?? ""
    self.explicitStatus = ExplicitStatus(from: song.explicitStatus)
  }
}

extension Song {
  /// The id the queue, the server's play log and the ratings use for a song.
  var playbackID: String {
    mediaFileId.isEmpty ? id : mediaFileId
  }

  /// Whether the list the song came in says it is liked. A downloaded copy
  /// and a queue row never do: StarStore knows of those.
  var isListedLiked: Bool { starred || starredAt != nil }

  /// The song with the like `listed`, the server's copy of it, has.
  func liked(as listed: Song) -> Song {
    var song = self
    song.starred = listed.starred
    song.starredAt = listed.starredAt
    return song
  }

  /// An album's track order: by disc, then by track.
  static func albumOrder(_ lhs: Song, _ rhs: Song) -> Bool {
    (lhs.discNumber, lhs.trackNumber) < (rhs.discNumber, rhs.trackNumber)
  }

  /// A disc of an album: its number, and where its songs are in the
  /// album's list.
  struct Disc: Hashable {
    let number: Int
    let songs: Range<Int>
  }

  /// The discs of an album's `songs`, which are in `albumOrder`, each with
  /// the range of its songs there, so a row still plays from its place in
  /// the whole list. A song without a disc number counts to the first
  /// disc. An album that names one disc or none is one disc.
  static func discs(of songs: [Song]) -> [Disc] {
    var discs: [Disc] = []
    for (index, song) in songs.enumerated() {
      let number = max(song.discNumber, 1)
      if let last = discs.last, last.number == number {
        discs[discs.count - 1] = Disc(number: number, songs: last.songs.lowerBound..<index + 1)
      } else {
        discs.append(Disc(number: number, songs: index..<index + 1))
      }
    }
    return discs
  }

  /// The discs to put a heading over: an album's when it has more than
  /// one. Not for a playlist shown as an album, whose songs are in its own
  /// order and carry their albums' disc numbers.
  static func headedDiscs(of songs: [Song]) -> [Disc] {
    let discs = discs(of: songs)
    return discs.count > 1 ? discs : []
  }

  /// Whether the song is by this artist: by id, or by the same artist as
  /// ArtistIdentity tells them apart. `keys` maps server artist ids to their
  /// identity keys (LibraryIndex.artistKeys, every artist with songs in the
  /// cache). A song known by name only (downloads and the stream cache keep
  /// no artist id), or an artist without cached songs, matches by name.
  func isBy(artistId: String, name: String, keys: [String: String]) -> Bool {
    if let ownId = self.artistId, !ownId.isEmpty {
      if ownId == artistId { return true }
      // Both artists known: their identities decide, a shared name does not.
      if let own = keys[ownId], let wanted = keys[artistId] { return own == wanted }
    }
    guard let own = ArtistIdentity.key(name: artist, mbid: nil) else { return false }
    return own == ArtistIdentity.key(name: name, mbid: nil)
  }
}

/// What a song's row says of the listener's verdict on it: a heart for a
/// liked song, and Boosted or Avoided for the two ratings that steer Smart
/// Shuffle. Any other rating makes no statement.
enum SongMark: Hashable, CaseIterable {
  case liked, boosted, avoided

  /// The mark of a rating, 0 for unrated: only a Boost and an Avoid have one.
  init?(rating: Int) {
    switch rating {
    case RatingStore.boost: self = .boosted
    case RatingStore.avoid: self = .avoided
    default: return nil
    }
  }

  /// A row's marks in the order it shows them.
  static func marks(isLiked: Bool, rating: Int) -> [SongMark] {
    (isLiked ? [.liked] : []) + [SongMark(rating: rating)].compactMap { $0 }
  }

  var title: String {
    switch self {
    case .liked: "Liked"
    case .boosted: "Boosted"
    case .avoided: "Avoided"
    }
  }
}
