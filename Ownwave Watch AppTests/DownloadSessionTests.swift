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

  /// The jobs of an album "al" for `ids`, as a Download queues them.
  private func jobs(_ ids: [String], collection: String = "al") -> [DownloadJob] {
    DownloadJob.jobs(
      for: Album(id: collection, name: "Album", songs: ids.map { song($0, mediaFileId: $0) }),
      isPlaylist: false, kbps: 192, downloaded: [])
  }

  /// Offline a screen lists only the songs on the device, so a failed song
  /// it does not list goes again; the server's whole list, or the song
  /// arriving another way, ends its job.
  func testAFailedSongTheServerDroppedGoesOnlyFromAWholeList() {
    var queued = jobs(["a", "gone"])
    queued[1].failed = true
    func merged(complete: Bool, downloaded: Set<String> = []) -> [String] {
      DownloadSession.merged(
        jobs: queued, wanted: jobs(["a"]), collectionId: "al", complete: complete,
        downloaded: downloaded
      ).map(\.id)
    }
    XCTAssertEqual(merged(complete: false), ["al:a", "al:gone"])
    XCTAssertEqual(merged(complete: true), ["al:a"])
    XCTAssertEqual(merged(complete: false, downloaded: ["gone"]), ["al:a"])
  }

  /// A Download starts every job of its collection over: no retry wait, a
  /// failed one with its retries back, at the bitrate of now when it is
  /// listed. A song still going keeps its job, and other collections theirs.
  func testATapResetsFailedJobsAndRetryWaits() {
    let later = Date(timeIntervalSinceReferenceDate: 900_000_000)
    var queued = jobs(["a", "b", "c"]) + jobs(["x"], collection: "other")
    queued[0].attempts = 2
    queued[0].retryAt = later
    queued[1].failed = true
    queued[1].attempts = 3
    queued[2].failed = true
    queued[3].failed = true
    queued[3].retryAt = later

    var wanted = DownloadJob.jobs(
      for: Album(id: "al", name: "Album", songs: ["a", "b"].map { song($0, mediaFileId: $0) }),
      isPlaylist: false, kbps: 320, downloaded: [])
    let merged = DownloadSession.merged(
      jobs: queued, wanted: wanted, collectionId: "al", complete: false, downloaded: [])

    // The waiting song keeps its job and its count, the failed one listed
    // is queued anew behind the unlisted one, which starts over as it was.
    wanted[0] = queued[0]
    wanted[0].retryAt = nil
    var unlisted = queued[2]
    unlisted.failed = false
    XCTAssertEqual(merged, [wanted[0], unlisted, queued[3], wanted[1]])
    XCTAssertEqual(merged.map(\.kbps), [192, 192, 192, 320])
  }

  /// A playlist's update drops the jobs of the songs that left it, and no
  /// other collection's.
  func testCancelKeepsTheSongsStillListed() {
    let queued = jobs(["a", "b", "c"]) + jobs(["a"], collection: "other")
    XCTAssertEqual(
      DownloadSession.cancelled(of: queued, collectionId: "al", keeping: ["b"]),
      ["al:a", "al:c"])
    XCTAssertEqual(
      DownloadSession.cancelled(of: queued, collectionId: "al", keeping: []),
      ["al:a", "al:b", "al:c"])
    XCTAssertEqual(
      DownloadSession.cancelled(of: queued, collectionId: "al", keeping: ["a", "b", "c"]), [])
  }

  func testReconcileAdoptsRunningCancelsOrphansAndLeavesFinishedOnes() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    var queued = jobs(["run", "done", "late", "wait", "due", "lost", "failed", "mine"])
    queued[3].retryAt = now.addingTimeInterval(60)
    queued[4].retryAt = now.addingTimeInterval(-1)
    queued[6].failed = true
    func task(_ id: String?, _ identifier: Int, completed: Bool = false, held: Bool = false)
      -> DownloadSession.RunningTask
    {
      DownloadSession.RunningTask(
        jobId: id.map { "al:\($0)" }, identifier: identifier, isCompleted: completed,
        isHeld: held)
    }
    let running = [
      task("run", 1),
      // A second task for a job that just got one.
      task("run", 2),
      // Finished since the snapshot, its delivery still queued.
      task("done", 3, completed: true),
      // Finished and delivered, with a failure that left its job.
      task("late", 4, completed: true),
      // No job any more, and none ever.
      task("removed", 5),
      task(nil, 6),
      // Beside the task this process holds for the job.
      task("mine", 7),
      task("mine", 8, held: true),
    ]
    let plan = DownloadSession.plan(
      jobs: queued, running: running, held: ["al:mine"], delivered: [4], now: now)

    XCTAssertEqual(plan.adopt, [0, 7])
    XCTAssertEqual(plan.cancel, [1, 4, 5, 6])
    // The finished one waits for its delivery; the failed one stays failed.
    XCTAssertEqual(plan.retry, ["al:wait": now.addingTimeInterval(60)])
    XCTAssertEqual(plan.resubmit, ["al:late", "al:due", "al:lost"])
  }

  /// A dead zone never uses up the retries: a task that broke right after
  /// its submit waits, one that ran a while goes again at once.
  func testAConnectionBreakRightAfterSubmitWaitsUncounted() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func step(startedAgo seconds: TimeInterval?, attempts: Int = 0) -> DownloadRetry.Step {
      DownloadRetry.step(
        after: .connection, attempts: attempts,
        startedAt: seconds.map { now.addingTimeInterval(-$0) }, now: now)
    }
    XCTAssertEqual(step(startedAgo: 2), .retry(at: now.addingTimeInterval(30)))
    XCTAssertEqual(step(startedAgo: 29), .retry(at: now.addingTimeInterval(30)))
    XCTAssertEqual(step(startedAgo: 30), .submitNow)
    XCTAssertEqual(step(startedAgo: 600), .submitNow)
    XCTAssertEqual(step(startedAgo: nil), .submitNow)
    // Whatever was spent on failures that count.
    XCTAssertEqual(step(startedAgo: 2, attempts: 3), .retry(at: now.addingTimeInterval(30)))
  }

  func testCountedFailuresEndFailedAfterTheLastDelay() {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    func step(_ failure: DownloadFailure, attempts: Int) -> DownloadRetry.Step {
      DownloadRetry.step(after: failure, attempts: attempts, startedAt: now, now: now)
    }
    XCTAssertEqual(step(.counted, attempts: 0), .retry(at: now.addingTimeInterval(30)))
    XCTAssertEqual(step(.counted, attempts: 1), .retry(at: now.addingTimeInterval(120)))
    XCTAssertEqual(step(.counted, attempts: 2), .retry(at: now.addingTimeInterval(300)))
    XCTAssertEqual(step(.counted, attempts: 3), .failed)
    // The server refused the credentials: no retry can help.
    XCTAssertEqual(step(.final, attempts: 0), .failed)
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

  /// The state a collection's screen shows, by the songs listed "a" and "b"
  /// and the files here.
  private func state(
    _ status: DownloadSession.Status = .idle, receiving: Int? = nil, here: Set<String> = [],
    hasRecord: Bool = true, listed: [String] = ["a", "b"], isPlaylist: Bool = false,
    isUpdating: Bool = false
  ) -> CollectionDownload.State {
    var stored = CollectionDownload.Stored()
    stored.hasRecord = hasRecord
    stored.ids = here
    return CollectionDownload.state(
      status: status, receiving: receiving, stored: stored,
      songs: listed.map { song($0, mediaFileId: $0) }, isPlaylist: isPlaylist,
      isUpdating: isUpdating)
  }

  /// Songs on their way show before anything the device holds, a playlist's
  /// update by its own name.
  func testSongsDownloadingShowFirstAndAnUpdateAsOne() {
    XCTAssertEqual(state(.downloading(percent: 40)), .downloading(percent: 40))
    XCTAssertEqual(
      state(.downloading(percent: 40), receiving: 10, here: ["a"]), .downloading(percent: 40))
    XCTAssertEqual(
      state(.downloading(percent: 40), here: ["a"], isPlaylist: true, isUpdating: true),
      .updating(percent: 40))
    // An update that is not downloading has no songs arriving.
    XCTAssertEqual(state(here: ["a", "b"], isPlaylist: true, isUpdating: true), .done)
  }

  /// What the iPhone still sends is on its way, not missing or failed.
  func testSongsFromTheIPhoneShowBeforeAFailure() {
    XCTAssertEqual(state(.failed, receiving: 50, here: ["a"]), .receiving(percent: 50))
    XCTAssertEqual(state(receiving: 0), .receiving(percent: 0))
    XCTAssertEqual(state(.failed, here: ["a"]), .failed)
    XCTAssertEqual(state(.failed), .failed)
  }

  /// An album with some of its listed songs here says how many are missing;
  /// a playlist is a snapshot, whose songs missing here are new ones.
  func testAnAlbumLackingSongsIsPartialAndAPlaylistIsNot() {
    XCTAssertEqual(state(here: ["a"]), .partial(missing: 1))
    XCTAssertEqual(state(here: ["a"], listed: ["a", "b", "c"]), .partial(missing: 2))
    XCTAssertEqual(state(here: ["a"], isPlaylist: true), .done)
    // A song here that the album no longer lists is none missing.
    XCTAssertEqual(state(here: ["a", "b", "old"]), .done)
  }

  /// Done goes by the files alone: before the songs are loaded, and without
  /// the record a failed save or an older build left out.
  func testFilesHereAreADownloadBeforeTheSongsLoadAndWithoutARecord() {
    XCTAssertEqual(state(here: ["a", "b"]), .done)
    XCTAssertEqual(state(here: ["a"], listed: []), .done)
    XCTAssertEqual(state(here: ["a", "b"], hasRecord: false), .done)
    XCTAssertEqual(state(here: ["a"], hasRecord: false, isPlaylist: true), .done)
  }

  /// Nothing here is no download, whatever is listed or recorded: a record
  /// whose files are gone downloads again.
  func testNoFilesHereIsNoDownload() {
    XCTAssertEqual(state(), .none)
    XCTAssertEqual(state(listed: []), .none)
    XCTAssertEqual(state(hasRecord: true, isPlaylist: true), .none)
    XCTAssertEqual(state(hasRecord: false), .none)
  }

  /// The outcome of a Download whose server answered `answer` for an album
  /// the screen shows with "a" and "b".
  private func outcome(
    _ answer: [String]?, here: Set<String> = [], isPlaylist: Bool = false,
    known: [String] = ["a", "b"], accountChanged: Bool = false
  ) -> (outcome: CollectionDownload.Outcome, songs: [String], complete: Bool) {
    var album = Album(id: "al", name: "Album", songs: known.map { song($0, mediaFileId: $0) })
    album.isPlaylist = isPlaylist
    let result = CollectionDownload.outcome(
      answer: answer?.map { song($0, mediaFileId: $0) }, album: album, here: here,
      accountChanged: accountChanged)
    return (result.outcome, result.album.songs.map(\.id), result.complete)
  }

  /// An album the server lists without songs may be gone there: what the
  /// screen knows of it downloads, as it does without the server, and is
  /// not the server's whole list.
  func testAnAlbumKeepsItsKnownSongsOnAnEmptyAnswer() {
    var result = outcome([])
    XCTAssertEqual(result.outcome, .ready)
    XCTAssertEqual(result.songs, ["a", "b"])
    XCTAssertFalse(result.complete)

    result = outcome(nil)
    XCTAssertEqual(result.outcome, .ready)
    XCTAssertFalse(result.complete)
    XCTAssertEqual(outcome(nil, known: []).outcome, .unavailable)

    // The server's list replaces the screen's and is whole.
    result = outcome(["a", "b", "c"])
    XCTAssertEqual(result.songs, ["a", "b", "c"])
    XCTAssertTrue(result.complete)
  }

  /// A playlist that answers without songs has none, whatever the screen
  /// still shows; without an answer it is only unknown.
  func testAPlaylistsEmptyAnswerIsNoSongs() {
    let result = outcome([], isPlaylist: true)
    XCTAssertEqual(result.outcome, .noSongs)
    XCTAssertEqual(result.songs, [])
    XCTAssertTrue(result.complete)
    XCTAssertEqual(outcome(nil, isPlaylist: true, known: []).outcome, .unavailable)
    XCTAssertEqual(outcome(nil, isPlaylist: true).outcome, .ready)
    // A logout meanwhile: the songs are the previous account's.
    XCTAssertEqual(outcome(["a"], accountChanged: true).outcome, .accountChanged)
  }

  /// With every listed song's file here nothing downloads, and when the
  /// list is the server's whole one a job left over is dropped: it is for a
  /// song the server no longer has.
  func testAllFilesHereIsDownloadedAndAWholeListDropsLeftoverJobs() {
    XCTAssertEqual(outcome(["a", "b"], here: ["a", "b", "old"]).outcome, .downloaded)
    XCTAssertEqual(outcome(["a", "b"], here: ["a"]).outcome, .ready)
    XCTAssertEqual(
      CollectionDownload.followUp(outcome: .downloaded, complete: true, hasFailed: true),
      .cancelJobs)
    XCTAssertEqual(
      CollectionDownload.followUp(outcome: .noSongs, complete: true, hasFailed: true),
      .cancelJobs)
    XCTAssertEqual(
      CollectionDownload.followUp(outcome: .ready, complete: true, hasFailed: true), .enqueue)
    XCTAssertEqual(
      CollectionDownload.followUp(outcome: .accountChanged, complete: true, hasFailed: true),
      .nothing)
    XCTAssertEqual(
      CollectionDownload.followUp(outcome: .underway, complete: false, hasFailed: true),
      .nothing)
  }

  /// Offline a screen lists only the songs here, so its Download finds them
  /// all downloaded, or none known: the songs that failed start again.
  func testOfflineWithFailedJobsRestartsThem() {
    for outcome: CollectionDownload.Outcome in [.downloaded, .unavailable] {
      XCTAssertEqual(
        CollectionDownload.followUp(outcome: outcome, complete: false, hasFailed: true),
        .retryFailed)
      XCTAssertEqual(
        CollectionDownload.followUp(outcome: outcome, complete: false, hasFailed: false),
        .nothing)
    }
  }

  /// A playlist's rows take the places its order names, a song it names
  /// twice the first; the songs it does not name follow as they were.
  func testAPlaylistsRowsTakeTheOrdersPlaces() {
    XCTAssertEqual(
      DownloadStore.positions(rows: ["a", "b", "c"], order: ["c", "a", "b"]), [1, 2, 0])
    XCTAssertEqual(
      DownloadStore.positions(rows: ["x", "a", "y", "b"], order: ["b", "a", "b"]), [3, 1, 4, 0])
    XCTAssertEqual(DownloadStore.positions(rows: ["a", "b"], order: []), [0, 1])
    XCTAssertEqual(DownloadStore.positions(rows: [], order: ["a"]), [])
  }

  /// Only an order that names a song again is kept beside the rows.
  func testOnlyAnOrderWithARepeatIsKeptWhole() {
    XCTAssertNil(DownloadStore.repeatSequence(["a", "b", "c"]))
    XCTAssertNil(DownloadStore.repeatSequence([]))
    XCTAssertEqual(DownloadStore.repeatSequence(["a", "b", "a"]), ["a", "b", "a"])
  }

  /// A cover goes with the last download that uses it: an album's cover
  /// stays while a playlist's song or the album's own download stands for
  /// it, and a collection's own cover goes with the collection.
  func testACoverStaysWhileADownloadUsesIt() {
    // A playlist "pl" with songs of the albums a1 and a3 is removed whole,
    // while another playlist holds a song of a1.
    XCTAssertEqual(
      DownloadStore.unusedCovers(
        among: ["pl", "a1", "a3"], songAlbums: ["a1"], records: ["other"]),
      ["pl", "a3"])
    // One of its albums is downloaded as an album too.
    XCTAssertEqual(
      DownloadStore.unusedCovers(among: ["pl", "a2"], songAlbums: [], records: ["a2"]), ["pl"])
    // Songs left a playlist that stays: its own cover is no candidate, and
    // the album of a song it keeps stays.
    XCTAssertEqual(
      DownloadStore.unusedCovers(among: ["a1", "a2"], songAlbums: ["a2"], records: ["pl"]), ["a1"])
    // A row older than the song's own album id names none.
    XCTAssertEqual(
      DownloadStore.unusedCovers(among: ["", "a1"], songAlbums: [], records: []), ["a1"])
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
