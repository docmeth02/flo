import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class DownloadSessionTests: XCTestCase {
  private func song(_ id: String, mediaFileId: String) -> Song {
    Song(
      id: id, title: "Song \(id)", albumId: "al", albumName: "Album", artist: "Artist",
      trackNumber: 1, discNumber: 1, bitRate: 900, sampleRate: 44100, suffix: "flac",
      duration: 200, mediaFileId: mediaFileId)
  }

  func testPlaylistDuplicateIsOneJobAndCountsOnce() {
    // Playlist entries have their own ids; the media file is what is fetched.
    let playlist = Album(
      id: "pl", name: "Mix",
      songs: [
        song("1", mediaFileId: "m1"), song("2", mediaFileId: "m2"), song("3", mediaFileId: "m1"),
      ])
    let jobs = DownloadJob.jobs(for: playlist, isPlaylist: true, kbps: 192, downloaded: [])
    XCTAssertEqual(jobs.map(\.id), ["pl:m1", "pl:m2"])
    XCTAssertEqual(jobs.map(\.playlistIndex), [0, 1])
    XCTAssertEqual(jobs.map(\.suffix), ["mp3", "mp3"])

    let batch = Set(jobs.map(\.id))
    XCTAssertEqual(DownloadProgress.fraction(batch: batch, pending: batch), 0)
    XCTAssertEqual(DownloadProgress.fraction(batch: batch, pending: ["pl:m2"]), 0.5)
    XCTAssertEqual(DownloadProgress.fraction(batch: batch, pending: []), 1)
    XCTAssertEqual(DownloadProgress.fraction(batch: [], pending: []), 0)
  }

  func testDownloadedSongsAreSkipped() {
    let album = Album(
      id: "al", name: "Album", songs: [song("a", mediaFileId: "a"), song("b", mediaFileId: "b")])
    let jobs = DownloadJob.jobs(for: album, isPlaylist: false, kbps: 0, downloaded: ["a"])
    XCTAssertEqual(jobs.map(\.id), ["al:b"])
    XCTAssertEqual(jobs.first?.suffix, "flac")
    XCTAssertEqual(jobs.first?.playlistIndex, -1)
  }

  func testConnectionErrorsGoAgainUncounted() {
    let connection: [URLError.Code] = [
      .networkConnectionLost, .timedOut, .notConnectedToInternet, .cancelled,
      .secureConnectionFailed,
    ]
    for code in connection {
      XCTAssertEqual(DownloadFailure.classify(error: URLError(code)), .connection, "\(code)")
    }
    XCTAssertEqual(DownloadFailure.classify(error: URLError(.serverCertificateUntrusted)), .counted)
  }

  func testResponsesAreClassified() {
    func classify(_ status: Int, errorBody: Bool = false, code: Int? = nil, bytes: Int64 = 4096)
      -> DownloadFailure?
    {
      DownloadFailure.classify(
        status: status, isErrorBody: errorBody, subsonicCode: code, bytes: bytes)
    }
    XCTAssertNil(classify(200))
    XCTAssertEqual(classify(503), .counted)
    XCTAssertEqual(classify(200, bytes: 0), .counted)
    XCTAssertEqual(classify(200, errorBody: true, code: 70), .counted)
    XCTAssertEqual(classify(200, errorBody: true), .counted)
    XCTAssertEqual(classify(200, errorBody: true, code: 40), .final)
  }

  func testBackoffThenFailed() {
    XCTAssertEqual(DownloadRetry.delay(afterAttempts: 0), 30)
    XCTAssertEqual(DownloadRetry.delay(afterAttempts: 1), 120)
    XCTAssertEqual(DownloadRetry.delay(afterAttempts: 2), 300)
    XCTAssertNil(DownloadRetry.delay(afterAttempts: 3))
  }

  func testJobStoreRoundTrip() throws {
    let store = JSONFile<[DownloadJob]>.jobs(
      at: try makeTemporaryFolder().appendingPathComponent("jobs.json"), label: "download jobs")
    XCTAssertEqual(store.load(), [])

    let album = Album(
      id: "al", name: "Album", songs: [song("a", mediaFileId: "a"), song("b", mediaFileId: "b")])
    var jobs = DownloadJob.jobs(for: album, isPlaylist: false, kbps: 192, downloaded: [])
    jobs[0].attempts = 2
    jobs[0].retryAt = Date(timeIntervalSince1970: 1_800_000_000)
    jobs[1].failed = true
    jobs[1].startedAt = Date(timeIntervalSince1970: 1_700_000_000)
    store.save(jobs)
    XCTAssertEqual(store.load(), jobs)

    // An unreadable file is told from a missing one.
    try Data("not json".utf8).write(to: store.fileURL)
    XCTAssertEqual(store.load(), [])
    XCTAssertThrowsError(try store.read())
    try FileManager.default.removeItem(at: store.fileURL)
    XCTAssertEqual(try store.read(), [])
  }

  /// The job file as build 59 wrote it, a failed playlist song with every
  /// field and an album song with the fewest. A file that no longer reads
  /// leaves the transfers alone, and the next download starts the list over.
  func testJobFileOfBuild59StillReads() throws {
    let store = JSONFile<[DownloadJob]>.jobs(
      at: try makeTemporaryFolder().appendingPathComponent("jobs.json"), label: "download jobs")
    try Data(
      #"""
      [{"attempts":2,"collectionId":"pl","collectionName":"Mix","failed":true,"id":"pl:m1",
        "isPlaylist":true,"kbps":192,"playlistIndex":4,"retryAt":812000000,
        "song":{"album":"Album","albumArtistId":"ar2","albumId":"a1","artist":"Artist",
          "artistId":"ar1","bitRate":900,"discNumber":1,"duration":201.5,
          "explicitStatus":"explicit","genre":"Metal","genres":[{"name":"Metal"},{"name":"J-Pop"}],
          "id":"s1","mediaFileId":"m1","playCount":7,"rating":5,"rgTrackGain":-10.4,
          "sampleRate":44100,"starred":true,"starredAt":"2026-01-02T03:04:05Z","suffix":"flac",
          "title":"Title","trackNumber":2,"year":2014},
        "startedAt":811999000.5,"suffix":"mp3"},
       {"attempts":0,"collectionId":"a1","collectionName":"Album","failed":false,"id":"a1:s2",
        "isPlaylist":false,"kbps":0,"playlistIndex":-1,
        "song":{"album":"Album","albumId":"a1","artist":"Artist","bitRate":320,"discNumber":1,
          "duration":180,"explicitStatus":"","id":"s2","mediaFileId":"","sampleRate":44100,
          "starred":false,"suffix":"mp3","title":"Other","trackNumber":3},
        "suffix":"mp3"}]
      """#.utf8
    ).write(to: store.fileURL)

    var tagged = Song(
      id: "s1", title: "Title", albumId: "a1", albumName: "Album", artist: "Artist",
      trackNumber: 2, discNumber: 1, bitRate: 900, sampleRate: 44100, suffix: "flac",
      duration: 201.5, mediaFileId: "m1", explicitStatus: .explicit)
    tagged.starred = true
    tagged.genre = "Metal"
    tagged.genres = ["Metal", "J-Pop"]
    tagged.year = 2014
    tagged.playCount = 7
    tagged.rating = 5
    tagged.starredAt = "2026-01-02T03:04:05Z"
    tagged.artistId = "ar1"
    tagged.albumArtistId = "ar2"
    tagged.trackGain = -10.4
    let plain = Song(
      id: "s2", title: "Other", albumId: "a1", albumName: "Album", artist: "Artist",
      trackNumber: 3, discNumber: 1, bitRate: 320, sampleRate: 44100, suffix: "mp3",
      duration: 180, mediaFileId: "")
    XCTAssertEqual(
      try store.read(),
      [
        DownloadJob(
          id: "pl:m1", collectionId: "pl", collectionName: "Mix", isPlaylist: true,
          playlistIndex: 4, song: tagged, suffix: "mp3", kbps: 192, attempts: 2, failed: true,
          retryAt: Date(timeIntervalSinceReferenceDate: 812_000_000),
          startedAt: Date(timeIntervalSinceReferenceDate: 811_999_000.5)),
        DownloadJob(
          id: "a1:s2", collectionId: "a1", collectionName: "Album", isPlaylist: false,
          playlistIndex: -1, song: plain, suffix: "mp3", kbps: 0),
      ])
  }

  /// A download's cover is an album's own, and a playlist's as it is
  /// listed: a cover of its own before the mosaic of its albums.
  func testADownloadTakesAPlaylistsOwnCoverBeforeItsMosaic() throws {
    XCTAssertEqual(CollectionDownload.coverArtId(for: "a1", isPlaylist: false), "al-a1")
    let plain = Playlist(id: "p1", name: "Mix")
    XCTAssertEqual(
      CollectionDownload.coverArtId(for: "p1", isPlaylist: true, playlist: plain), "pl-p1")
    let own = try JSONDecoder().decode(
      Playlist.self,
      from: Data(
        #"{"id":"p1","name":"Mix","comment":"","ownerName":"","coverArtId":"pl-own"}"#.utf8))
    XCTAssertEqual(
      CollectionDownload.coverArtId(for: "p1", isPlaylist: true, playlist: own), "pl-own")
  }

  func testBackgroundEventsCompleteOnce() {
    let events = BackgroundEventCompletions()
    var completed = 0
    events.hold { completed += 1 }
    events.hold { completed += 1 }
    events.complete()
    events.complete()
    XCTAssertEqual(completed, 2)
  }

  /// A song is here only with its file, read per collection folder: a song
  /// two collections hold is here through the one whose file exists.
  func testOnlyFilesOnDiskCountAsHere() throws {
    let root = try makeTemporaryFolder()
    let album = root.appendingPathComponent("Media/al")
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: album.appendingPathComponent("m1.mp3"))

    let paths = ["Media/al/m1.mp3", "Media/al/m2.mp3", "Media/pl/m1.mp3", "Media/gone/m3.mp3"]
    XCTAssertEqual(DownloadStore.existing(paths, in: root), ["Media/al/m1.mp3"])
  }
}
