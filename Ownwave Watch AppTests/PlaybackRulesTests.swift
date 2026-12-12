import Alamofire
import CoreData
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class PlaybackRulesTests: XCTestCase {
  private func status(_ code: Int) -> AFError {
    .responseValidationFailed(reason: .unacceptableStatusCode(code: code))
  }

  func testOnlyRejectionsDropAScrobble() {
    let service = ScrobbleAPI.shared
    XCTAssertTrue(service.isPermanentFailure(SubsonicError(code: 10, message: nil)))
    XCTAssertTrue(service.isPermanentFailure(SubsonicError(code: 70, message: nil)))
    XCTAssertFalse(service.isPermanentFailure(SubsonicError(code: 0, message: nil)))
    // An HTTP status comes from a proxy in front of Navidrome, never about the
    // item, so every one is worth another try.
    for code in [400, 401, 403, 404, 408, 410, 429, 500, 503] {
      XCTAssertFalse(service.isPermanentFailure(status(code)), "\(code)")
    }
    XCTAssertFalse(service.isPermanentFailure(URLError(.notConnectedToInternet)))
  }

  /// The streaming limit follows the network: the Wi-Fi limit off cellular,
  /// the cellular one on it, none when streaming on cellular is off.
  func testStreamingBitRateFollowsTheNetwork() {
    // UserDefaultsManager reads the standard defaults; the keys the test
    // touches are put back afterwards.
    let defaults = UserDefaults.standard
    let keys = [
      UserDefaultsKeys.enableMaxBitRate, UserDefaultsKeys.cellularBitRate,
      UserDefaultsKeys.streamOnCellular,
    ]
    let saved = keys.map { defaults.object(forKey: $0) }
    defer { for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) } }

    UserDefaultsManager.maxBitRate = "320"
    UserDefaultsManager.cellularBitRate = "160"
    defaults.removeObject(forKey: UserDefaultsKeys.streamOnCellular)
    XCTAssertEqual(TranscodingSettings.streamingBitRate(onCellular: false), "320")
    XCTAssertEqual(TranscodingSettings.streamingBitRate(onCellular: true), "160")
    XCTAssertTrue(TranscodingSettings.streamsOverCellular)
    UserDefaultsManager.streamOnCellular = false
    XCTAssertNil(TranscodingSettings.streamingBitRate(onCellular: true))
    XCTAssertEqual(TranscodingSettings.streamingBitRate(onCellular: false), "320")
    XCTAssertFalse(TranscodingSettings.streamsOverCellular)
  }

  /// Only Navidrome's own answer to a login logs out; a bare 401 from a proxy
  /// and a lost connection keep the session.
  func testOnlyNavidromesOwnAnswerRejectsALogin() {
    let body = Data(#"{"error":"Invalid username or password"}"#.utf8)
    XCTAssertEqual(
      AuthError(login: status(401), body: body),
      .invalidCredentials(message: "Invalid username or password"))
    XCTAssertEqual(
      AuthError(login: status(500), body: body), .server(message: "Invalid username or password"))
    XCTAssertEqual(AuthError(login: status(401), body: Data("<html>".utf8)), .sessionExpired)
    XCTAssertEqual(AuthError(login: status(403), body: nil), .sessionExpired)
    let offline = URLError(.notConnectedToInternet)
    XCTAssertEqual(
      AuthError(login: .sessionTaskFailed(error: offline), body: nil),
      .server(message: offline.localizedDescription))
    XCTAssertEqual(AuthError(login: status(502), body: nil), .unknown)
  }

  private func decision(_ json: String) throws -> TranscodeDecision {
    try JSONDecoder().decode(TranscodeDecision.self, from: Data(json.utf8))
  }

  private func source(_ json: String, suffix: String? = "m4a", offset: Int) throws -> StreamSource?
  {
    StreamSources.streamSource(
      try decision(json), songId: "s1", originalSuffix: suffix, offset: offset)
  }

  /// The original file is preferred and always starts at 0: the player
  /// seeks it, so a resume must not ask the server for an offset.
  func testADirectPlayTakesNoOffset() throws {
    let both = #"""
      {"canDirectPlay":true,"canTranscode":true,"transcodeParams":"token",
      "sourceStream":{"container":"flac"},"transcodeStream":{"container":"mp3"}}
      """#
    let direct = try XCTUnwrap(source(both, offset: 90))
    XCTAssertFalse(direct.isTranscoded)
    XCTAssertEqual(direct.suffix, "flac")
    XCTAssertEqual(direct.parameters["mediaId"] as? String, "s1")
    XCTAssertEqual(direct.parameters["transcodeParams"] as? String, "token")
    XCTAssertNil(direct.parameters["offset"])

    // Without a container named, the song's own suffix, else the source's.
    let unnamed = #"{"canDirectPlay":true,"transcodeParams":"token"}"#
    XCTAssertEqual(try source(unnamed, offset: 0)?.suffix, "m4a")
    XCTAssertEqual(try source(unnamed, suffix: nil, offset: 0)?.suffix, "raw")
    XCTAssertEqual(try source(unnamed, suffix: "", offset: 0)?.suffix, "raw")
  }

  /// A transcode cannot be seeked: it starts where the song broke off.
  func testATranscodeTakesTheOffset() throws {
    let transcode = #"""
      {"canDirectPlay":false,"canTranscode":true,"transcodeParams":"token",
      "transcodeStream":{"container":"opus"}}
      """#
    let resumed = try XCTUnwrap(source(transcode, offset: 90))
    XCTAssertTrue(resumed.isTranscoded)
    XCTAssertEqual(resumed.suffix, "opus")
    XCTAssertEqual(resumed.parameters["offset"] as? Int, 90)
    XCTAssertEqual(resumed.parameters["transcodeParams"] as? String, "token")
    XCTAssertNil(try XCTUnwrap(source(transcode, offset: 0)).parameters["offset"])

    let unnamed = #"{"canTranscode":true,"transcodeParams":"token","transcodeStream":{}}"#
    XCTAssertEqual(try source(unnamed, offset: 0)?.suffix, "mp3")
  }

  /// Without a token, or with neither the file nor a transcode allowed, the
  /// decision allows no stream.
  func testADecisionWithoutATokenOrAStreamAllowsNone() throws {
    XCTAssertNil(try source(#"{"canDirectPlay":true,"canTranscode":true}"#, offset: 0))
    XCTAssertNil(try source(#"{"canDirectPlay":true,"transcodeParams":""}"#, offset: 0))
    XCTAssertNil(
      try source(
        #"{"canDirectPlay":false,"canTranscode":false,"transcodeParams":"token"}"#, offset: 0))
    XCTAssertNil(try source(#"{"canTranscode":true,"transcodeParams":"token"}"#, offset: 0))
    XCTAssertNil(try source(#"{"transcodeParams":"token","errorReason":"no"}"#, offset: 0))
  }

  /// A dead zone is asked once more and then waited out; only the server's
  /// own verdict on the song skips it.
  func testDecisionFailuresSortIntoRetryWaitAndSkip() {
    func classify(status: Int? = nil, _ error: Error? = nil, subsonicError: Bool = false)
      -> DecisionFailure
    {
      DecisionFailure.classify(status: status, error: error, subsonicError: subsonicError)
    }
    let transientErrors: [URLError.Code] = [
      .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotFindHost,
      .cannotConnectToHost, .dnsLookupFailed,
    ]
    for code in transientErrors {
      XCTAssertEqual(classify(URLError(code)), .transient, "\(code)")
    }
    for code in [408, 429, 500, 502, 503, 504] {
      XCTAssertEqual(classify(status: code), .transient, "\(code)")
    }

    // Not worth a second request, but no reason to skip the song either.
    for code in [401, 403, 404, 200] {
      XCTAssertEqual(classify(status: code), .unavailable, "\(code)")
    }
    let lastingErrors: [URLError.Code] = [
      .cancelled, .serverCertificateUntrusted, .secureConnectionFailed, .badServerResponse,
    ]
    for code in lastingErrors {
      XCTAssertEqual(classify(URLError(code)), .unavailable, "\(code)")
    }
    XCTAssertEqual(classify(nil), .unavailable)

    XCTAssertEqual(classify(status: 200, subsonicError: true), .unplayable)

    XCTAssertEqual(DecisionFailure.transient.streamFailure, .unavailable)
    XCTAssertEqual(DecisionFailure.unavailable.streamFailure, .unavailable)
    XCTAssertEqual(DecisionFailure.unplayable.streamFailure, .unplayable)
  }

  /// The journal and the ranker tell a song's origin by the queue's name,
  /// which the app's own queues take from their constructors, and by the
  /// playlist flag of what was played.
  func testQueuesMapToOrigins() throws {
    let container = CoreDataManager.inMemoryContainer()
    let service = PlaybackService(context: container.viewContext)
    let song = Song.fixture("s", mediaFileId: "s")

    func origin<T: Playable>(_ item: T) -> PlaybackOrigin? {
      service.addToQueue(item: item).first?.playbackOrigin
    }
    XCTAssertEqual(origin(SongCollection.smartShuffle([song])), .smartShuffle)
    XCTAssertEqual(origin(SongCollection.keepPlaying([song])), .keepPlaying)
    XCTAssertEqual(origin(SongCollection.liked([song])), .starred)
    XCTAssertEqual(origin(SongCollection.cached([song])), .cached)
    XCTAssertEqual(origin(SongCollection.search(song)), .album)
    XCTAssertEqual(origin(SongCollection.artist(id: "ar", name: "Artist", songs: [song])), .album)
    let playlist = Playlist(id: "pl", name: "Road Trip", songs: [song])
    XCTAssertEqual(origin(playlist), .playlist)
    // As the watch's playlist screen and Downloads play one.
    XCTAssertEqual(origin(Album(from: playlist)), .playlist)
    XCTAssertEqual(origin(Album(id: "al", name: "Some Album", songs: [song])), .album)
  }

  /// A playlist played as an album keeps its flag through the library cache;
  /// an album from the server has none.
  func testAlbumPlaylistFlagSurvivesCoding() throws {
    let encoded = try JSONEncoder().encode(Album(from: Playlist(id: "pl", name: "Mix")))
    XCTAssertTrue(try JSONDecoder().decode(Album.self, from: encoded).isPlaylist)
    let server = #"{"id":"al","name":"A","albumArtist":"B","genre":"","minYear":0}"#
    XCTAssertFalse(try JSONDecoder().decode(Album.self, from: Data(server.utf8)).isPlaylist)
  }

  /// A tick ends a song only while it plays and once all of it was heard.
  func testTickEndsSongOnlyWhilePlayingPastItsEnd() {
    typealias Player = PlayerViewModel
    XCTAssertFalse(Player.tickEndsSong(at: 201, duration: 201.9, isRunning: true))
    XCTAssertTrue(Player.tickEndsSong(at: 201.9, duration: 201.9, isRunning: true))
    XCTAssertFalse(Player.tickEndsSong(at: 201.9, duration: 201.9, isRunning: false))
    XCTAssertFalse(Player.tickEndsSong(at: 30, duration: .infinity, isRunning: true))
    XCTAssertFalse(Player.tickEndsSong(at: 0, duration: 0, isRunning: true))
  }

  /// A play counts after half the song or four minutes, whichever comes
  /// first; a stream without a length never counts.
  func testPlayCountsAfterHalfTheSongOrFourMinutes() {
    typealias Player = PlayerViewModel
    let cases: [(listened: Double, duration: Double, counts: Bool)] = [
      (99.9, 200, false), (100, 200, true),
      (239.9, 600, false), (240, 600, true),
      (240, 480, true), (239.9, 480, false),
      (2.5, 5, true), (2.4, 5, false),
      (999, .infinity, false), (999, .nan, false), (10, 0, false),
    ]
    for (listened, duration, counts) in cases {
      XCTAssertEqual(
        Player.qualifies(listened: listened, duration: duration), counts,
        "\(listened) of \(duration)")
    }
  }

  /// Only small forward steps while playing are heard; a seek, a stall or a
  /// tick while paused is not.
  func testOnlySmallForwardStepsWhilePlayingAreHeard() {
    typealias Player = PlayerViewModel
    let cases: [(step: Double, isRunning: Bool, heard: Bool)] = [
      (1, true, true), (0.4, true, true), (3, true, true),
      (3.01, true, false), (30, true, false), (0, true, false), (-5, true, false),
      (1, false, false),
    ]
    for (step, isRunning, heard) in cases {
      XCTAssertEqual(
        Player.countsAsListening(step: step, isRunning: isRunning), heard,
        "\(step) running=\(isRunning)")
    }
  }

  /// A launch restores a stored queue, clears what is left of none or of a
  /// station, and leaves a queue it could not read for a later launch.
  func testLaunchKeepsAQueueItCouldNotRead() {
    typealias Player = PlayerViewModel
    XCTAssertEqual(Player.storedQueue(rows: 5, isRadio: false, volatileStore: false), .restore)
    XCTAssertEqual(Player.storedQueue(rows: 0, isRadio: false, volatileStore: false), .clear)
    XCTAssertEqual(Player.storedQueue(rows: 1, isRadio: true, volatileStore: false), .clear)
    XCTAssertEqual(Player.storedQueue(rows: nil, isRadio: false, volatileStore: false), .keep)
    XCTAssertEqual(Player.storedQueue(rows: 0, isRadio: false, volatileStore: true), .keep)
    XCTAssertEqual(Player.storedQueue(rows: 5, isRadio: false, volatileStore: true), .keep)
  }

  /// The song a launch puts in the player is the row at the stored index,
  /// the last row for an index past the end; no queue and a station name
  /// none, and a queue that waits unread cannot say.
  func testTheStoredQueueNamesTheSongALaunchRestores() throws {
    typealias Player = PlayerViewModel
    let service = PlaybackService(context: CoreDataManager.inMemoryContainer().viewContext)
    func store(_ ids: String...) throws -> [QueueEntity] {
      let rows = ids.map {
        service.makeEntry(song: Song.fixture($0), context: "Album", isFromPlaylist: false)
      }
      XCTAssertTrue(service.store(order: rows))
      return try service.fetchQueue()
    }
    func song(_ rows: [QueueEntity], at index: Int) throws -> String? {
      try Player.storedSongId(rows: rows, index: index, volatileStore: false)
    }

    let queue = try store("a", "b", "c")
    XCTAssertEqual(try song(queue, at: 1), "b")
    // Shuffled and played as "cab" with "a" playing, the rows stay stored as
    // "abc" and the index is "a"'s place among them.
    XCTAssertEqual(try song(queue, at: 0), "a")
    XCTAssertEqual(try song(queue, at: 7), "c")
    XCTAssertEqual(Player.storedIndex(7, rows: 3), 2)
    XCTAssertEqual(Player.storedIndex(1, rows: 3), 1)
    // Without rows the index is left for a launch that can read them.
    XCTAssertEqual(Player.storedIndex(4, rows: 0), 4)
    XCTAssertThrowsError(try Player.storedSongId(rows: queue, index: 1, volatileStore: true))

    XCTAssertNil(try song(try store(), at: 0))
    let station = try store("s")
    station[0].duration = .infinity
    XCTAssertNil(try song(station, at: 0))
  }

  /// The watch keeps a start through its output setup's interruptions, a
  /// bounded number of times; the phone pauses on every interruption.
  func testInterruptionKeepsOnlyAWatchStartUnderWay() {
    typealias Player = PlayerViewModel
    let activating = Player.PendingStart()
    var settled = Player.PendingStart()
    settled.isActivating = false
    var exhausted = Player.PendingStart()
    exhausted.resumes = Player.maxSettleResumes

    XCTAssertTrue(Player.keepsStart(activating, isPlaying: false, platformKeeps: true))
    XCTAssertTrue(Player.keepsStart(settled, isPlaying: true, platformKeeps: true))
    XCTAssertFalse(Player.keepsStart(settled, isPlaying: false, platformKeeps: true))
    XCTAssertFalse(Player.keepsStart(exhausted, isPlaying: true, platformKeeps: true))
    XCTAssertFalse(Player.keepsStart(nil, isPlaying: true, platformKeeps: true))
    XCTAssertFalse(Player.keepsStart(activating, isPlaying: true, platformKeeps: false))
  }

  /// Leaving an avoided song plays the next entry that is another song,
  /// around the queue only under repeat all.
  func testLeavingASongSkipsItsDuplicates() {
    typealias Player = PlayerViewModel
    let none = PlaybackMode.defaultPlayback
    let all = PlaybackMode.repeatAlbum
    let one = PlaybackMode.repeatOnce
    let ids: [String?] = ["a", "b", "b", "c"]

    XCTAssertEqual(Player.leavingIndex(ids: ids, from: 0, mode: none), 1)
    XCTAssertEqual(Player.leavingIndex(ids: ids, from: 1, mode: none), 3)
    XCTAssertEqual(Player.leavingIndex(ids: ids, from: 1, mode: one), 3)
    XCTAssertNil(Player.leavingIndex(ids: ids, from: 3, mode: none))
    XCTAssertNil(Player.leavingIndex(ids: ids, from: 3, mode: one))
    XCTAssertEqual(Player.leavingIndex(ids: ids, from: 3, mode: all), 0)
    XCTAssertEqual(Player.leavingIndex(ids: ["a", "b", "a"], from: 2, mode: all), 1)
    XCTAssertNil(Player.leavingIndex(ids: ["c", "a", "b", "b"], from: 2, mode: none))
    XCTAssertNil(Player.leavingIndex(ids: ["b", "b", "b"], from: 1, mode: all))
  }

  func testBitRatesNoLongerOfferedReadAsTheDefault() {
    XCTAssertEqual(TranscodingSettings.offeredBitRate(nil), "192")
    for rate in ["32", "64", "96", "", "abc"] {
      XCTAssertEqual(TranscodingSettings.offeredBitRate(rate), "192", rate)
    }
    for rate in TranscodingSettings.bitRates {
      XCTAssertEqual(TranscodingSettings.offeredBitRate(rate), rate)
    }
  }

  /// Back on the watch after more than a glance away, music playing shows
  /// the player: from anywhere but the player page itself, which stays as
  /// it is unless a queue was pushed over it and the app was left.
  func testComingBackWhileMusicPlaysShowsThePlayer() {
    func returns(
      isPlaying: Bool = true, away: TimeInterval = 9, onPlayerPage: Bool = false,
      leftTheApp: Bool = false, queueShown: Bool = false
    ) -> Bool {
      PlayerViewModel.returnsToPlayer(
        isPlaying: isPlaying, away: away, onPlayerPage: onPlayerPage, leftTheApp: leftTheApp,
        queueShown: queueShown)
    }
    XCTAssertTrue(returns())
    XCTAssertTrue(returns(leftTheApp: true))
    XCTAssertFalse(returns(isPlaying: false))
    XCTAssertFalse(returns(away: 8))
    XCTAssertFalse(returns(away: 2, leftTheApp: true))
    // The player page: only a queue over it, after another app, gives way.
    XCTAssertFalse(returns(onPlayerPage: true))
    XCTAssertFalse(returns(onPlayerPage: true, leftTheApp: true))
    XCTAssertFalse(returns(onPlayerPage: true, queueShown: true))
    XCTAssertTrue(returns(onPlayerPage: true, leftTheApp: true, queueShown: true))
    XCTAssertFalse(
      returns(isPlaying: false, onPlayerPage: true, leftTheApp: true, queueShown: true))
    // Browsing with the queue's flag left set is still not the player page.
    XCTAssertTrue(returns(queueShown: true))
  }
}
