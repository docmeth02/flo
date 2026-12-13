import CoreData
import SwiftUI
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class ModelTests: XCTestCase {
  /// Subsonic answers a failure with HTTP 200 and no lists, which must not
  /// read as nothing liked.
  func testFailedStarredAnswerIsAFailure() throws {
    func decode(_ json: String) throws -> SubsonicEnvelope<Starred2> {
      try JSONDecoder().decode(SubsonicEnvelope<Starred2>.self, from: Data(json.utf8))
    }
    let failed = try decode(
      #"{"subsonic-response":{"status":"failed","error":{"code":40,"message":"Wrong password"}}}"#)
    XCTAssertEqual(failed.failure?.code, 40)
    XCTAssertNil(failed.data)
    XCTAssertThrowsError(try failed.payload { $0?.songs ?? [] })

    let ok = try decode(
      #"{"subsonic-response":{"status":"ok","starred2":{"album":[{"id":"al"}]}}}"#)
    XCTAssertNil(ok.failure)
    XCTAssertEqual(ok.data?.collections.albums, ["al"])
    XCTAssertEqual(try ok.payload { $0?.collections.albums }, ["al"])

    XCTAssertEqual(SubsonicError(status: "failed", error: nil)?.code, 0)
    XCTAssertNil(SubsonicError(status: "ok", error: nil))
  }

  /// A song keeps the server's track gain through the library cache; a file
  /// without the tag has none.
  func testSongKeepsItsTrackGain() throws {
    func song(_ gain: String) throws -> Song {
      let json =
        #"{"id":"m1","title":"T","artist":"A","albumId":"al","trackNumber":1,"discNumber":1,"#
        + #""bitRate":320,"sampleRate":44100,"suffix":"mp3","duration":200\#(gain)}"#
      return try JSONDecoder().decode(Song.self, from: Data(json.utf8))
    }
    let tagged = try song(#","rgTrackGain":-10.43"#)
    XCTAssertEqual(tagged.trackGain, -10.43)
    let cached = try JSONDecoder().decode(Song.self, from: JSONEncoder().encode(tagged))
    XCTAssertEqual(cached.trackGain, -10.43)
    // The server sends a whole number without a fraction.
    XCTAssertEqual(try song(#","rgTrackGain":-13"#).trackGain, -13)
    XCTAssertNil(try song(#","rgTrackGain":null"#).trackGain)
    XCTAssertNil(try song("").trackGain)
  }

  /// A song is turned down to the reference level and never amplified; one
  /// without a gain plays at the library's median, and a library without
  /// tags is left alone.
  func testLoudnessLevels() {
    XCTAssertEqual(Loudness.volume(gain: 0), 1)
    XCTAssertEqual(Loudness.volume(gain: -20), 0.1, accuracy: 1e-6)
    XCTAssertEqual(Loudness.volume(gain: -6), 0.501, accuracy: 1e-3)
    XCTAssertEqual(Loudness.volume(gain: 2.5), 1)
    // A boost raises the level songs are turned down to, never a song above
    // its own.
    XCTAssertEqual(Loudness.volume(gain: -10, boost: 6), Loudness.volume(gain: -4))
    XCTAssertEqual(Loudness.volume(gain: -6, boost: 6), 1)
    XCTAssertEqual(Loudness.volume(gain: -3, boost: 6), 1)
    XCTAssertEqual(Loudness.volume(gain: 2.5, boost: 6), 1)
    XCTAssertEqual(Loudness.boosts.map(Loudness.label), ["Off", "+3 dB", "+6 dB"])
    // A broken tag does not mute its song.
    XCTAssertEqual(Loudness.volume(gain: -60), Loudness.volume(gain: Loudness.lowestGain))
    XCTAssertEqual(
      Loudness.volume(gain: -60, boost: 6), Loudness.volume(gain: Loudness.lowestGain + 6))

    func song(_ id: String, _ gain: Double?) -> Song {
      var song = Song(
        id: id, title: id, albumId: "al", albumName: "", artist: "A", trackNumber: 1,
        discNumber: 1, bitRate: 320, sampleRate: 44100, suffix: "mp3", duration: 200,
        mediaFileId: "")
      song.trackGain = gain
      return song
    }
    let table = Loudness.Table([song("a", -12), song("b", -10), song("c", 2), song("d", nil)])
    XCTAssertEqual(table.gains, ["a": -12, "b": -10, "c": 2])
    XCTAssertEqual(table.typical, -10)
    XCTAssertEqual(table.gain(for: "a"), -12)
    XCTAssertEqual(table.gain(for: "d"), -10)
    XCTAssertEqual(table.gain(for: "unknown"), -10)

    let untagged = Loudness.Table([song("d", nil)])
    XCTAssertNil(untagged.typical)
    XCTAssertNil(untagged.gain(for: "d"))
  }

  /// A song cache one format behind still builds the library index; one from
  /// before the metadata, or without a format, does not.
  func testOlderSongCacheStillHoldsTheIndexFields() {
    XCTAssertTrue(LibraryStamp(total: 1, newestUpdatedAt: nil).holdsIndexFields)
    XCTAssertTrue(LibraryStamp(total: 1, newestUpdatedAt: nil, format: 2).holdsIndexFields)
    XCTAssertFalse(LibraryStamp(total: 1, newestUpdatedAt: nil, format: 1).holdsIndexFields)
    XCTAssertFalse(LibraryStamp(total: 1, newestUpdatedAt: nil, format: nil).holdsIndexFields)
    // A stamp behind the current format never equals the server's, which is
    // what the sync takes for an unchanged library.
    XCTAssertNotEqual(
      LibraryStamp(total: 1, newestUpdatedAt: nil, format: 2),
      LibraryStamp(total: 1, newestUpdatedAt: nil))
  }

  /// A song downloaded with a playlist keeps its own album; a record from
  /// before model 6 only knows the collection.
  func testDownloadedSongKeepsItsAlbum() {
    let container = CoreDataManager.inMemoryContainer()
    let entity = SongEntity(context: container.viewContext)
    entity.id = "pl:pl-1:m1"
    entity.albumId = "pl-1"
    entity.songAlbumId = "al-1"
    XCTAssertEqual(Song(from: entity).albumId, "al-1")
    entity.songAlbumId = nil
    XCTAssertEqual(Song(from: entity).albumId, "pl-1")
  }

  /// An album screen shows the downloaded songs with the server's others,
  /// in disc and track order.
  func testAlbumSongsMergeInDiscAndTrackOrder() {
    let local = [Song.fixture("b", disc: 1, track: 2), Song.fixture("c", disc: 2, track: 1)]
    let remote = [
      Song.fixture("c", disc: 2, track: 1), Song.fixture("a", disc: 1, track: 1),
      Song.fixture("b", disc: 1, track: 2), Song.fixture("d", disc: 2, track: 2),
    ]
    XCTAssertEqual(
      AlbumViewModel.mergeAlbumSongs(local: local, remote: remote).map(\.id), ["a", "b", "c", "d"])
    XCTAssertEqual(AlbumViewModel.mergeAlbumSongs(local: local, remote: []).map(\.id), ["b", "c"])
  }

  /// An album's songs split into its discs, each with its songs' places in
  /// the whole list; one disc, or no disc number at all, is a single disc,
  /// a song without a number counts to the first, and a disc keeps its
  /// number where one between is missing.
  func testAnAlbumsSongsSplitIntoItsDiscs() {
    func discs(_ numbers: Int...) -> [Song.Disc] {
      Song.discs(
        of: numbers.enumerated().map { Song.fixture("\($0.offset)", disc: $0.element) }
          .sorted(by: Song.albumOrder))
    }
    XCTAssertEqual(discs(), [])
    XCTAssertEqual(discs(1, 1, 1), [Song.Disc(number: 1, songs: 0..<3)])
    XCTAssertEqual(discs(0, 0), [Song.Disc(number: 1, songs: 0..<2)])
    XCTAssertEqual(
      discs(1, 1, 2, 2, 2),
      [Song.Disc(number: 1, songs: 0..<2), Song.Disc(number: 2, songs: 2..<5)])
    XCTAssertEqual(discs(0, 1, 1), [Song.Disc(number: 1, songs: 0..<3)])
    XCTAssertEqual(
      discs(0, 2, 2), [Song.Disc(number: 1, songs: 0..<1), Song.Disc(number: 2, songs: 1..<3)])
    XCTAssertEqual(
      discs(3, 1, 3), [Song.Disc(number: 1, songs: 0..<1), Song.Disc(number: 3, songs: 1..<3)])

    // Headings are for more than one disc.
    func headed(_ numbers: Int...) -> Int {
      Song.headedDiscs(of: numbers.map { Song.fixture("\($0)", disc: $0) }).count
    }
    XCTAssertEqual(headed(1, 1), 0)
    XCTAssertEqual(headed(1, 2), 2)
  }

  /// A playlist keeps the server's order, a song it holds twice and its
  /// downloads in place; a download it no longer holds is not shown.
  func testPlaylistSongsKeepTheServerOrder() {
    let local = [
      Song.fixture("pl:p:m2", mediaFileId: "m2"), Song.fixture("pl:p:m9", mediaFileId: "m9"),
    ]
    let remote = [
      Song.fixture("m1", mediaFileId: "m1"), Song.fixture("m2", mediaFileId: "m2"),
      Song.fixture("m2", mediaFileId: "m2"),
    ]
    XCTAssertEqual(
      AlbumViewModel.mergePlaylistSongs(local: local, remote: remote).map(\.id),
      ["m1", "pl:p:m2", "m2"])
  }

  /// A downloaded copy keeps no like of its own: beside the server's list it
  /// shows the like its copy there has, by the song's id in an album and by
  /// its media file in a playlist, and a song the server lists unliked none.
  func testADownloadedSongTakesTheLikeOfTheServersCopy() {
    func liked(_ song: Song, since date: String? = nil) -> Song {
      var song = song
      song.starred = date == nil
      song.starredAt = date
      return song
    }
    let album = AlbumViewModel.mergeAlbumSongs(
      local: [.fixture("a", track: 1), .fixture("b", track: 2), .fixture("c", track: 3)],
      remote: [
        liked(.fixture("a", track: 1)), .fixture("b", track: 2),
        liked(.fixture("c", track: 3), since: "2026-12-01T10:00:00Z"),
        liked(.fixture("d", track: 4)),
      ])
    XCTAssertEqual(album.map(\.isListedLiked), [true, false, true, true])
    XCTAssertEqual(album[2].starredAt, "2026-12-01T10:00:00Z")
    // Without the server's list the copies say nothing.
    XCTAssertEqual(
      AlbumViewModel.mergeAlbumSongs(local: [.fixture("a")], remote: []).map(\.isListedLiked),
      [false])

    let playlist = AlbumViewModel.mergePlaylistSongs(
      local: [.fixture("pl:p:m1", mediaFileId: "m1"), .fixture("pl:p:m2", mediaFileId: "m2")],
      remote: [
        liked(.fixture("1", mediaFileId: "m1")), .fixture("2", mediaFileId: "m2"),
        liked(.fixture("3", mediaFileId: "m1")),
      ])
    XCTAssertEqual(playlist.map(\.id), ["pl:p:m1", "pl:p:m2", "3"])
    XCTAssertEqual(playlist.map(\.isListedLiked), [true, false, true])
  }

  /// A row marks a liked song with the heart and, of the ratings, only a
  /// Boost and an Avoid, with the star and the thumb the watch's player
  /// shows for them.
  func testARowMarksALikedSongAndOnlyABoostOrAnAvoid() {
    XCTAssertEqual(SongMark.marks(isLiked: false, rating: 0), [])
    XCTAssertEqual(SongMark.marks(isLiked: true, rating: 0), [.liked])
    XCTAssertEqual(SongMark.marks(isLiked: true, rating: RatingStore.boost), [.liked, .boosted])
    XCTAssertEqual(SongMark.marks(isLiked: false, rating: RatingStore.avoid), [.avoided])
    for rating in 2...4 {
      XCTAssertEqual(SongMark.marks(isLiked: true, rating: rating), [.liked])
      XCTAssertNil(SongMark(rating: rating))
    }
    XCTAssertEqual(
      SongMark.allCases.map(\.systemImage), ["heart.fill", "star.fill", "hand.thumbsdown.fill"])
    XCTAssertEqual(SongMark.allCases.map(\.title), ["Liked", "Boosted", "Avoided"])
    XCTAssertEqual(SongMark.allCases.map(\.color), [.liked, .warning, .destructive])
  }

  /// Off first, then rising to the most the device has room for, with the
  /// default among them.
  func testStreamCacheLimits() {
    let bytes = StreamCacheManager.cacheLimits.map(\.bytes)
    XCTAssertEqual(bytes.first, 0)
    XCTAssertEqual(bytes, bytes.sorted())
    XCTAssertEqual(bytes.last, AppPlatform.largestStreamCache)
    XCTAssertTrue(bytes.contains(524_288_000))
  }

  /// Over its limit the cache drops the copies played longest ago until the
  /// rest fits, and never the copy of the song playing.
  func testTheCacheDropsItsOldestCopiesButNotTheSongPlaying() {
    let copies: [(mediaFileId: String?, size: Int64)] = [
      ("a", 40), ("b", 30), ("c", 20), ("d", 10),
    ]
    XCTAssertNil(StreamCacheManager.victims(copies, limit: 100, playing: nil))
    XCTAssertEqual(StreamCacheManager.victims(copies, limit: 60, playing: nil), [0])
    XCTAssertEqual(StreamCacheManager.victims(copies, limit: 25, playing: nil), [0, 1, 2])
    // The oldest plays: the next ones go in its place.
    XCTAssertEqual(StreamCacheManager.victims(copies, limit: 60, playing: "a"), [1, 2])
    // Every copy of it is spared, and a limit it breaks alone stays broken.
    XCTAssertEqual(StreamCacheManager.victims([("a", 40), ("a", 30)], limit: 10, playing: "a"), [])
    XCTAssertNil(StreamCacheManager.victims([], limit: 10, playing: nil))
  }

  /// A copy cached at another bitrate plays only while nothing can stream.
  func testACopyAtAnotherBitratePlaysOnlyWithoutAStream() {
    func uses(_ canReachServer: Bool, _ bitRate: String?) -> Bool {
      StreamCacheManager.usesAnyBitrate(canReachServer: canReachServer, streamingBitRate: bitRate)
    }
    XCTAssertFalse(uses(true, "192"))
    XCTAssertTrue(uses(false, "192"))
    // Streaming is off on this network.
    XCTAssertTrue(uses(true, nil))
    XCTAssertTrue(uses(false, nil))
  }

  /// A cached copy is named by its record's key; a download is none.
  func testOnlyAFileInTheCacheFolderNamesACacheRecord() {
    let cache = URL(fileURLWithPath: "/caches/StreamCache", isDirectory: true)
    XCTAssertEqual(
      StreamCacheManager.recordKey(of: cache.appendingPathComponent("m1_192.mp3"), in: cache),
      "m1_192")
    XCTAssertNil(
      StreamCacheManager.recordKey(
        of: URL(fileURLWithPath: "/documents/Media/al/m1.mp3"), in: cache))
    XCTAssertNil(
      StreamCacheManager.recordKey(of: cache.appendingPathComponent("sub/m1_192.mp3"), in: cache))
  }

  /// Go to Album and Go to Artist lead anywhere but the screen they are on;
  /// an album names its own artist, a compilation's track artist only
  /// without one.
  func testGoToRulesLeaveOutTheScreenShown() {
    var song = Song.fixture("s", album: "al1")
    song.artistId = "ar1"
    let target = MenuTarget.song(song, context: "", isFromPlaylist: false)
    XCTAssertTrue(target.offersAlbum(except: nil))
    XCTAssertFalse(target.offersAlbum(except: "al1"))
    XCTAssertTrue(target.offersArtist(except: "al1"))
    XCTAssertFalse(target.offersArtist(except: "ar1"))

    let compilation = MenuTarget.album(
      Album(id: "al2", albumArtist: "Various", artist: "Band", artistId: "ar2"))
    XCTAssertEqual(compilation.carriedArtistId, "ar2")
    XCTAssertEqual(compilation.carriedArtistName, "Band")
    XCTAssertFalse(compilation.offersArtist(except: "ar2"))
    XCTAssertFalse(compilation.offersAlbum(except: nil))
    // A downloaded playlist keeps no artist.
    XCTAssertFalse(MenuTarget.album(Album(id: "pl-1")).offersArtist(except: nil))
  }

  /// A row of Up Next has the menu of its song, which can be queued, liked
  /// and rated and leads to its album and, by its name alone, its artist;
  /// with it comes the row, which no song listed elsewhere has. A song the
  /// queue holds twice has a menu for each row.
  func testAQueueRowsMenuIsItsSongsWithTheRow() throws {
    let container = CoreDataManager.inMemoryContainer()
    let service = PlaybackService(context: container.viewContext)
    let entries = service.addToQueue(
      item: SongCollection(
        id: "pl", name: "Mix", songs: [.fixture("s", album: "al1"), .fixture("s", album: "al1")],
        isPlaylist: true))
    let target = MenuTarget.queued(entries[0])
    XCTAssertEqual(target.queueRow, entries[0].objectID)
    guard case .song(let song, let context, let isFromPlaylist, _) = target else {
      return XCTFail("a queue row is a song")
    }
    XCTAssertEqual([song.playbackID, song.albumId, context], ["s", "al1", "Mix"])
    XCTAssertTrue(isFromPlaylist)

    XCTAssertTrue(target.canQueue)
    XCTAssertTrue(target.canLike)
    XCTAssertTrue(target.canRate)
    XCTAssertNil(target.pin)
    XCTAssertTrue(target.offersAlbum(except: nil))
    XCTAssertNil(target.carriedArtistId)
    XCTAssertTrue(target.offersArtist(except: "ar1"))

    XCTAssertNotEqual(target.id, MenuTarget.queued(entries[1]).id)
    XCTAssertNil(MenuTarget.song(song, context: context, isFromPlaylist: true).queueRow)
    XCTAssertNil(MenuTarget.album(Album(id: "al1")).queueRow)
  }

  /// A playlist's screen counts the songs loaded, else the server's counts.
  func testPlaylistMetaLine() {
    var playlist = Playlist(id: "p", name: "Mix")
    XCTAssertEqual(playlist.meta(loaded: []), "Playlist")
    playlist.songCount = 3
    playlist.duration = 960
    XCTAssertEqual(playlist.meta(loaded: []), "Playlist · 3 songs · 16 min")
    XCTAssertEqual(playlist.meta(loaded: [.fixture("a")]), "Playlist · 1 song · 3 min")
  }

  /// The server lists every credited name; an artist's roles and picture
  /// come with it and survive the library cache.
  func testArtistKeepsRolesAndPicture() throws {
    func decode(_ json: String) throws -> Artist {
      try JSONDecoder().decode(Artist.self, from: Data(json.utf8))
    }
    let band = try decode(
      #"{"id":"a1","name":"BABYMETAL","albumCount":82,"imageHash":"abc","#
        + #""stats":{"albumartist":{"albumCount":81},"artist":{"albumCount":82}}}"#)
    XCTAssertEqual(band.roles, ["albumartist", "artist"])
    XCTAssertTrue(band.isAlbumArtist)
    XCTAssertTrue(band.hasImage)
    XCTAssertEqual(band.imageId, "ar-a1")

    let credit = try decode(
      #"{"id":"a2","name":"A. Lee & B. Moody","albumCount":1,"stats":{"artist":{}}}"#)
    XCTAssertFalse(credit.isAlbumArtist)
    XCTAssertFalse(credit.hasImage)

    let cached = try JSONDecoder().decode(Artist.self, from: JSONEncoder().encode(credit))
    XCTAssertEqual(cached.roles, ["artist"])
    XCTAssertFalse(cached.isAlbumArtist)
    let cachedBand = try JSONDecoder().decode(Artist.self, from: JSONEncoder().encode(band))
    XCTAssertTrue(cachedBand.hasImage)

    // A list cached before the roles were kept hides nobody, and is not the
    // list the server then answers with.
    let old = try decode(#"{"id":"a2","name":"A. Lee & B. Moody","albumCount":1}"#)
    XCTAssertTrue(old.isAlbumArtist)
    XCTAssertNotEqual(old, credit)
    XCTAssertEqual(old.hashValue, credit.hashValue)
  }

  /// A stored login reads with or without the fields nothing uses, and is
  /// stored with what earlier builds need to read it.
  func testStoredLoginKeepsWhatEarlierBuildsRead() throws {
    let stored = try JSONDecoder().decode(
      UserAuth.self,
      from: Data(
        #"{"id":"u1","name":"Me","username":"me","isAdmin":true,"lastFMApiKey":"k","#
          .appending(#""subsonicSalt":"s","subsonicToken":"t","token":"j"}"#).utf8))
    XCTAssertEqual(stored.token, "j")
    let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(stored))
    XCTAssertEqual((written as? [String: Any])?["isAdmin"] as? Bool, true)

    let answer = try JSONDecoder().decode(
      UserAuth.self,
      from: Data(
        #"{"id":"u1","name":"Me","username":"me","subsonicSalt":"s","subsonicToken":"t"}"#.utf8))
    XCTAssertFalse(answer.isAdmin)
    XCTAssertEqual(answer.token, "")
  }
}
