import AVFoundation
import Combine
import CoreData
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

/// Everything a player under test reaches outside itself: a queue store in
/// memory, defaults of its own, an audio session, a server and a mix the
/// test answers for, and a record of what the player did to them. Used on
/// the main thread, like the player, which is all that makes it sendable.
private final class World: @unchecked Sendable {
  let container = CoreDataManager.inMemoryContainer()
  let service: PlaybackService
  let defaults: PlayerDefaults

  var keepPlaying = false
  var keepsStartThroughInterruptions = false
  var outputs = ["Speaker"]
  /// The files of the songs that are on the device, by id.
  var localFiles: [String: URL] = [:]
  var siriTarget: NowPlayingTarget.Target?

  /// Activations the player asked for that the test has not answered yet.
  var activations: [(Bool, Error?) -> Void] = []
  var sources: [CheckedContinuation<Result<StreamSource, StreamSourceFailure>, Never>] = []
  var mixes: [CheckedContinuation<(songs: [Song], record: MixRecord?), Never>] = []

  /// What the player did, in order.
  private(set) var effects: [String] = []
  private var waiters:
    [(id: Int, prefix: String, count: Int, done: CheckedContinuation<Bool, Never>)] =
      []
  private var waits = 0

  init(defaults: UserDefaults) {
    service = PlaybackService(context: container.viewContext)
    self.defaults = PlayerDefaults(store: defaults)
  }

  func did(_ effect: String) {
    effects.append(effect)
    waiters.removeAll { waiter in
      guard count(of: waiter.prefix) >= waiter.count else { return false }
      waiter.done.resume(returning: true)
      return true
    }
  }

  func count(of prefix: String) -> Int {
    effects.filter { $0.hasPrefix(prefix) }.count
  }

  /// Returns once the player has done `count` things that begin with
  /// `prefix`, at once when it already has; false, with a failure, when it
  /// has not within `seconds`.
  @discardableResult
  @MainActor func wait(
    for prefix: String, count: Int = 1, within seconds: TimeInterval = 10,
    file: StaticString = #filePath, line: UInt = #line
  ) async -> Bool {
    guard self.count(of: prefix) < count else { return true }
    waits += 1
    let id = waits
    let done = await withCheckedContinuation { answer in
      waiters.append((id, prefix, count, answer))
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
        guard let waiting = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: waiting).done.resume(returning: false)
      }
    }
    if !done {
      XCTFail("the player never did \"\(prefix)\"; it did \(effects)", file: file, line: line)
    }
    return done
  }

  /// Answers what the test left unanswered, so nothing waits past its end.
  func finish() {
    sources.forEach { $0.resume(returning: .failure(.blocked)) }
    sources = []
    mixes.forEach { $0.resume(returning: ([], nil)) }
    mixes = []
  }

  var environment: PlayerViewModel.Environment {
    var environment = PlayerViewModel.Environment(
      queueStore: { [service] in service },
      isVolatileStore: { false },
      defaults: defaults,
      keepPlaying: { [self] in keepPlaying },
      normalizeVolume: { false },
      volumeBoost: { 0 },
      activateAudio: { [self] answer in
        activations.append(answer)
        did("activate")
      },
      keepsStartThroughInterruptions: keepsStartThroughInterruptions,
      routeOutputs: { [self] in outputs },
      // Never runs out in a test, which calls resumeAfterSettle() itself.
      settleDelay: 3600,
      reachability: PlayerViewModel.Reachability(
        canReachServer: { true },
        isServerReachable: { true },
        canStream: { _ in true },
        probeIfIdle: { [self] in did("probe") },
        reachable: { Empty(completeImmediately: false).eraseToAnyPublisher() },
        // No verdict ever comes, so no star is looked up.
        onFirstVerdict: { _ in }),
      localFile: { [self] in localFiles[$0] },
      streamSource: { [self] id, _, offset in
        await withCheckedContinuation { answer in
          self.sources.append(answer)
          self.did("source \(id) at \(offset)")
        }
      },
      forgetDecision: { [self] in did("forget decision \($0)") },
      prefetch: { [self] in did("prefetch \($0)") },
      cache: PlayerViewModel.Cache(
        setPlaying: { [self] in did("now playing \($0)") },
        cancelInFlight: { [self] in did("cache only \($0.sorted().joined(separator: ","))") },
        cacheSong: { [self] id, _, _ in did("cache \(id)") },
        evict: { [self] file in
          did("evict \(file.lastPathComponent)")
          return false
        }),
      report: { [self] state, song, position in
        did("report \(state.rawValue) \(song.id ?? "") at \(position)")
      },
      submit: { [self] in did("submit \($0.id ?? "")") },
      recordHeard: { [self] song, _, listened in
        did("heard \(song.id ?? "") \(listened)")
      },
      recordSkip: { [self] song, _, listened in
        did("skipped \(song.id ?? "") \(listened)")
      },
      siriTarget: PlayerViewModel.SiriTarget(
        publish: { [self] song, isLiveRadio in
          siriTarget = song.map {
            NowPlayingTarget.Target(
              playbackID: $0.id ?? "", title: "", artistName: "", albumId: "", albumName: "",
              artistId: nil, isLiveRadio: isLiveRadio)
          }
          did("siri \(song?.id ?? "none")")
        },
        clear: { [self] in
          siriTarget = nil
          did("siri none")
        },
        current: { [self] in siriTarget }),
      gain: { _ in nil },
      coverPath: { _ in "" },
      fetchCover: { _ in nil },
      starred: { _ in nil },
      mix: { [self] count, _ in
        await withCheckedContinuation { answer in
          // Keep Playing asks from its own task.
          DispatchQueue.main.async {
            self.mixes.append(answer)
            self.did("mix \(count)")
          }
        }
      },
      // Empty, so a song heard out anchors no genres whenever its lookup
      // comes back.
      genres: { _ in [] },
      refreshLibrary: { [self] in did("refresh library, only if stale: \($0)") },
      markPlayed: { [self] _ in did("mark played") },
      registersRemoteCommands: false)
    environment.runsDebugActions = false
    return environment
  }

  /// The player's state with what it stored outside itself.
  func state(of player: PlayerViewModel) -> [String: String] {
    var state = player.debugState
    let store = defaults.store
    func stored(_ key: String) -> String {
      store.object(forKey: key).map { "\($0)" } ?? "none"
    }
    state["stored.index"] = stored(UserDefaultsKeys.queueActiveIdx)
    state["stored.progress"] = stored(UserDefaultsKeys.nowPlayingProgress)
    state["stored.qualified"] = stored(UserDefaultsKeys.nowPlayingQualified)
    state["stored.listened"] = stored(UserDefaultsKeys.nowPlayingListened)
    state["stored.mode"] = stored(UserDefaultsKeys.playbackMode)
    state["stored.shuffle"] = defaults.shuffleOrder.map { "\($0)" } ?? "none"
    state["stored.queue"] = service.getQueue().map { $0.id ?? "-" }.joined(separator: ",")
    return state
  }
}

/// What the player says about itself and what each transition leaves of
/// its state. A state test puts a player in a known state, runs one
/// transition and names every field that changed with its new value; every
/// other field must be as it was. The values were recorded from the code as
/// it was before the fields were grouped, quirks included.
@MainActor
final class PlayerStateTests: XCTestCase {
  private typealias Player = PlayerViewModel

  private var world: World!
  private let spare = CoreDataManager.inMemoryContainer()

  override func setUp() async throws {
    world = World(defaults: makeDefaults())
  }

  override func tearDown() async throws {
    world.finish()
    world = nil
  }

  /// Under "Normalize volume" the song in the player plays at its gain raised
  /// by the boost, from the moment the boost is set; without it the boost
  /// does nothing.
  func testTheBoostRaisesTheLevelOfTheSongInThePlayer() async {
    _ = world.service.addToQueue(
      item: SongCollection(id: "album", name: "Album", songs: [Song.fixture("a")]))
    var isNormalizing = true
    var boost = 6.0
    var environment = world.environment
    environment.normalizeVolume = { isNormalizing }
    environment.gain = { _ in -10 }
    environment.volumeBoost = { boost }
    let player = Player(environment: environment)
    await turn()
    XCTAssertEqual(player.debugState["player.volume"], "\(Loudness.volume(gain: -4))")

    // The player hears of a write to the setting itself.
    let key = UserDefaultsKeys.volumeBoost
    let stored = UserDefaults.standard.object(forKey: key)
    defer { UserDefaults.standard.set(stored, forKey: key) }
    boost = 3
    UserDefaults.standard.set(UserDefaults.standard.volumeBoost == 3 ? 6 : 3, forKey: key)
    await turn()
    XCTAssertEqual(player.debugState["player.volume"], "\(Loudness.volume(gain: -7))")

    isNormalizing = false
    player.applyLoudness()
    XCTAssertEqual(player.debugState["player.volume"], "1.0")
  }

  /// A station's endless length outlives a logout: a Next, a Previous or a
  /// seek from a remote then has no position to note.
  func testTransportWithoutAQueueAfterAStationNotesNoPosition() async {
    let player = await makePlayer()
    player.totalDuration = .infinity
    player.nextSong(userInitiated: true)
    player.prevSong()
    player.seek(to: 0)
    XCTAssertTrue(player.queue.isEmpty)
  }

  // MARK: Arranging

  /// A player whose stored queue holds `ids`, 200 s each, restored paused at
  /// `index`; without ids a player that found no queue.
  private func makePlayer(_ ids: [String] = [], at index: Int = 0) async -> Player {
    if !ids.isEmpty {
      _ = world.service.addToQueue(
        item: SongCollection(id: "album", name: "Album", songs: ids.map { Song.fixture($0) }))
      world.defaults.queueActiveIdx = index
    }
    let player = Player(environment: world.environment)
    // The observers' first values arrive on the main queue, the stars' one
    // turn after the stores' observers were set up there.
    await turn()
    await turn()
    return player
  }

  /// Lets everything already waiting on the main queue run.
  private func turn() async {
    await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
  }

  /// Answers the oldest activation the player waits for and lets the player
  /// take the answer.
  private func answerActivation(_ success: Bool = true, error: Error? = nil) async {
    world.activations.removeFirst()(success, error)
    await turn()
  }

  /// The next value `publisher` sends; nil, with a failure, when none came
  /// within `seconds`.
  @discardableResult
  private func next<P: Publisher>(
    _ publisher: P, within seconds: TimeInterval = 10, file: StaticString = #filePath,
    line: UInt = #line
  ) async -> P.Output? where P.Failure == Never {
    var subscription: AnyCancellable?
    let value = await withCheckedContinuation { (got: CheckedContinuation<P.Output?, Never>) in
      let wait = Wait()
      subscription = publisher.sink { value in
        guard wait.isOpen else { return }
        wait.isOpen = false
        got.resume(returning: value)
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
        guard wait.isOpen else { return }
        wait.isOpen = false
        got.resume(returning: nil)
      }
    }
    subscription?.cancel()
    if value == nil { XCTFail("nothing was published within \(seconds) s", file: file, line: line) }
    return value
  }

  /// Queue rows that are in no store the player reads.
  private func rows(_ ids: String...) -> [QueueEntity] {
    let service = PlaybackService(context: spare.viewContext)
    return ids.map {
      service.makeEntry(song: .fixture($0), context: "Album", isFromPlaylist: false)
    }
  }

  private let activationError = NSError(domain: NSOSStatusErrorDomain, code: 561_015_905)

  /// A second of silence as a WAV file in a folder of the test's own: an
  /// item the AVPlayer can make ready without a network or a sound.
  private func makeSilentFile(named name: String = "silence.wav") throws -> URL {
    let rate: UInt32 = 8000
    let samples = Data(count: Int(rate) * 2)
    var file = Data("RIFF".utf8)
    func append<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) }
    }
    append(UInt32(36 + samples.count))
    file.append(Data("WAVEfmt ".utf8))
    append(UInt32(16))
    // PCM, one channel, 16 bits a sample.
    append(UInt16(1))
    append(UInt16(1))
    append(rate)
    append(rate * 2)
    append(UInt16(2))
    append(UInt16(16))
    file.append(Data("data".utf8))
    append(UInt32(samples.count))
    file.append(samples)
    let url = try makeTemporaryFolder().appendingPathComponent(name)
    try file.write(to: url)
    return url
  }

  // MARK: Asserting

  /// Fails unless the fields that differ from `before` are exactly
  /// `expected`, each with its new value.
  private func assertChanges(
    of player: Player, since before: [String: String], _ expected: [String: String],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let after = world.state(of: player)
    let changed = after.filter { before[$0.key] != $0.value }
    assertEqual(changed, expected, file: file, line: line)
  }

  /// Fails unless the whole state is `expected`.
  private func assertState(
    of player: Player, _ expected: [String: String], file: StaticString = #filePath,
    line: UInt = #line
  ) {
    assertEqual(world.state(of: player), expected, file: file, line: line)
  }

  /// A failure names the fields that differ and ends with all of `actual`
  /// as the literal the assertion at that line would take.
  private func assertEqual(
    _ actual: [String: String], _ expected: [String: String], file: StaticString, line: UInt
  ) {
    guard actual != expected else { return }
    let keys = Set(actual.keys).union(expected.keys).sorted()
    let differing = keys.filter { actual[$0] != expected[$0] }.map {
      "\($0): \(actual[$0] ?? "unchanged"), not \(expected[$0] ?? "unchanged")"
    }
    let literal = actual.keys.sorted().map { "\"\($0)\": \"\(actual[$0] ?? "")\"" }
    XCTFail(
      differing.joined(separator: "\n") + "\nliteral for line \(line): ["
        + literal.joined(separator: ", ")
        + "]",
      file: file, line: line)
  }

  /// Fails unless what the player did since `mark` is `expected`, in order.
  private func assertEffects(
    since mark: Int = 0, _ expected: [String], file: StaticString = #filePath, line: UInt = #line
  ) {
    let actual = Array(world.effects.dropFirst(mark))
    guard actual != expected else { return }
    XCTFail(
      "did \(actual), not \(expected)\nliteral for line \(line): ["
        + actual.map { "\"\($0)\"" }.joined(separator: ", ") + "]",
      file: file, line: line)
  }

  // MARK: Pure rules

  func testTheSpinnerTurnsForASongThatLoadsBuffersOrWaitsAndHasNotFailed() {
    let rows: [(failed: Bool, loading: Bool, buffering: Bool, waiting: Bool, spins: Bool)] = [
      (false, false, false, false, false),
      (false, true, false, false, true),
      (false, false, true, false, true),
      (false, false, false, true, true),
      (false, true, true, false, true),
      (false, true, false, true, true),
      (false, false, true, true, true),
      (false, true, true, true, true),
      (true, false, false, false, false),
      (true, true, false, false, false),
      (true, false, true, false, false),
      (true, false, false, true, false),
      (true, true, true, false, false),
      (true, true, false, true, false),
      (true, false, true, true, false),
      (true, true, true, true, false),
    ]
    for row in rows {
      XCTAssertEqual(
        Player.isLoading(
          failed: row.failed, loading: row.loading, buffering: row.buffering,
          waiting: row.waiting),
        row.spins, "\(row)")
    }
  }

  func testOnlyAPlayerWithNothingInPlaceAndNothingUnderWayIsStranded() {
    typealias Start = Player.PendingStart
    func stranded(
      isPlaying: Bool = true, hasItem: Bool = false, isLoading: Bool = false,
      isFailed: Bool = false, isWaitingForServer: Bool = false, isContinuing: Bool = false,
      start: Start? = nil, isSettling: Bool = false, isHandedOff: Bool = false,
      platformKeeps: Bool = false
    ) -> Bool {
      Player.isStranded(
        isPlaying: isPlaying, hasItem: hasItem, isLoading: isLoading, isFailed: isFailed,
        isWaitingForServer: isWaitingForServer, isContinuing: isContinuing, start: start,
        isSettling: isSettling, isHandedOff: isHandedOff, platformKeeps: platformKeeps)
    }
    let answered = Start(isActivating: false)

    XCTAssertTrue(stranded())
    // The phone keeps no start whose activation has answered.
    XCTAssertTrue(stranded(start: answered))

    XCTAssertFalse(stranded(isPlaying: false))
    XCTAssertFalse(stranded(hasItem: true))
    XCTAssertFalse(stranded(isLoading: true))
    XCTAssertFalse(stranded(isFailed: true))
    XCTAssertFalse(stranded(isWaitingForServer: true))
    XCTAssertFalse(stranded(isContinuing: true))
    XCTAssertFalse(stranded(start: Start()))
    XCTAssertFalse(stranded(start: answered, isSettling: true))
    XCTAssertFalse(stranded(isSettling: true))
    XCTAssertFalse(stranded(isHandedOff: true))
    // The watch keeps a start until it was heard, for the interruption its
    // output may still bring.
    XCTAssertFalse(stranded(start: answered, platformKeeps: true))
    XCTAssertTrue(stranded(platformKeeps: true))
  }

  func testOnlyAnEarlyAbandonedSongIsASkip() {
    func isSkip(
      listened: Double = 10, duration: Double = 200, progress: Double = 0.05,
      mode: String = PlaybackMode.defaultPlayback, queueCount: Int = 3, qualified: Bool = false
    ) -> Bool {
      Player.isAbandoned(
        listened: listened, duration: duration, progress: progress, mode: mode,
        queueCount: queueCount, qualified: qualified)
    }
    XCTAssertTrue(isSkip())
    XCTAssertTrue(isSkip(listened: 5, progress: 0.29))
    // An accidental start, and a song well under way.
    XCTAssertFalse(isSkip(listened: 4.9))
    XCTAssertFalse(isSkip(progress: 0.3))
    XCTAssertFalse(isSkip(qualified: true))
    // Next starts the same song again.
    XCTAssertFalse(isSkip(mode: PlaybackMode.repeatOnce))
    XCTAssertFalse(isSkip(mode: PlaybackMode.repeatAlbum, queueCount: 1))
    XCTAssertTrue(isSkip(mode: PlaybackMode.repeatAlbum))
    XCTAssertTrue(isSkip(queueCount: 1))
    // A station.
    XCTAssertFalse(isSkip(duration: .infinity))
    XCTAssertFalse(isSkip(duration: 0))
  }

  func testAShuffleOrderIsKeptOnlyAsAPermutationOfTheRows() {
    func restored(_ shuffleOrder: [Int]?, rows: Int = 3, active: Int = 0) -> [Int] {
      let restored = Player.restoredOrder(
        rows: rows, activeIndex: active, shuffleOrder: shuffleOrder)
      return (restored.order ?? [-1]) + [restored.index]
    }
    // The order, then where the song at the stored index plays in it.
    XCTAssertEqual(restored([2, 0, 1]), [2, 0, 1, 1])
    XCTAssertEqual(restored([2, 0, 1], active: 2), [2, 0, 1, 0])
    XCTAssertEqual(restored([0, 1, 2], active: 1), [0, 1, 2, 1])
    // None stored, a row twice, too few, too many, a position out of range:
    // the rows play as stored, at the stored index.
    XCTAssertEqual(restored(nil, active: 2), [-1, 2])
    XCTAssertEqual(restored([0, 0, 1], active: 2), [-1, 2])
    XCTAssertEqual(restored([1, 0], active: 1), [-1, 1])
    XCTAssertEqual(restored([0, 1, 2, 3]), [-1, 0])
    XCTAssertEqual(restored([0, 1, 3]), [-1, 0])
    XCTAssertEqual(restored([], active: 1), [-1, 1])
  }

  func testAFailedStreamResumesWaitsStartsAgainOrIsSkipped() {
    typealias Failure = Player.StreamFailure
    let action = Player.failureAction
    // A remote song that plays, 40 s in: it loads again where it broke.
    XCTAssertEqual(action(Failure(position: 40)), .resume)
    XCTAssertEqual(action(Failure(position: 40, heardSinceResume: 30)), .resume)
    // It broke again within 30 listened seconds of the last resume.
    XCTAssertEqual(action(Failure(position: 40, heardSinceResume: 29)), .skip)

    // Before it got going it is asked for once more, then skipped.
    XCTAssertEqual(action(Failure(position: 5)), .startAgain)
    XCTAssertEqual(action(Failure(wasRestarted: true, position: 3)), .skip)
    XCTAssertEqual(action(Failure(wasRestarted: true, position: 40)), .resume)

    // A broken connection waits, whatever the position.
    XCTAssertEqual(action(Failure(isConnectionError: true, position: 40)), .wait)
    XCTAssertEqual(action(Failure(isServerReachable: false, position: 3)), .wait)

    // Paused, the item is dropped for Play, also with the server away.
    XCTAssertEqual(action(Failure(isPlaying: false, position: 40)), .keepForPlay)
    XCTAssertEqual(
      action(Failure(isPlaying: false, isServerReachable: false, position: 3)), .keepForPlay)

    // A cached copy that could not be read streams once, while it can.
    let cached = Failure(evictedCachedCopy: true, isRemote: false, position: 40)
    XCTAssertEqual(action(cached), .streamInstead)
    var other = cached
    other.wasRestarted = true
    XCTAssertEqual(action(other), .skip)
    other = cached
    other.canReachServer = false
    XCTAssertEqual(action(other), .skip)
    other = cached
    other.mayStream = false
    XCTAssertEqual(action(other), .skip)
    other = cached
    other.isPlaying = false
    XCTAssertEqual(action(other), .skip)
    other = cached
    other.isCurrent = false
    XCTAssertEqual(action(other), .skip)

    // A file that failed without being a cached copy, a station and a late
    // report for another song are skipped; the skip itself looks again at
    // what is in the player.
    XCTAssertEqual(action(Failure(isRemote: false, position: 40)), .skip)
    XCTAssertEqual(action(Failure(isLiveRadio: true, position: 40)), .skip)
    XCTAssertEqual(action(Failure(isCurrent: false, position: 40)), .skip)
    XCTAssertEqual(action(Failure(isCurrent: false, isConnectionError: true)), .skip)
  }

  func testFailedSongsSkipUntilTheGiveUpWhichRefreshesTheLibraryOnce() {
    let limit = Player.maxConsecutiveFailures
    XCTAssertEqual(Player.afterFailure(count: 1, reachable: true), .skip)
    XCTAssertEqual(Player.afterFailure(count: limit, reachable: false), .skip)
    XCTAssertEqual(
      Player.afterFailure(count: limit + 1, reachable: true), .giveUp(refreshesLibrary: true))
    XCTAssertEqual(
      Player.afterFailure(count: limit + 1, reachable: false), .giveUp(refreshesLibrary: false))
    XCTAssertEqual(
      Player.afterFailure(count: limit + 2, reachable: true), .giveUp(refreshesLibrary: false))
  }

  func testAKeepPlayingBuildEndsDroppedWithTheNextSongStoppedOrPlayed() {
    func end(
      sameSong: Bool = true, sameStart: Bool = true, sameQueue: Bool = true,
      keepPlaying: Bool = true, hasNext: Bool = false, isEmpty: Bool = false
    ) -> Player.ContinuationEnd {
      Player.continuation(
        sameSong: sameSong, sameStart: sameStart, sameQueue: sameQueue,
        keepPlaying: keepPlaying, hasNext: hasNext, isEmpty: isEmpty)
    }
    XCTAssertEqual(end(), .play)
    XCTAssertEqual(end(isEmpty: true), .stop)
    // The user started or paused something: nothing of it happens, whatever
    // else changed.
    XCTAssertEqual(end(sameSong: false), .drop)
    XCTAssertEqual(end(sameStart: false), .drop)
    XCTAssertEqual(end(sameStart: false, sameQueue: false, hasNext: true), .drop)
    // Songs queued meanwhile play instead, also once Keep Playing is off.
    XCTAssertEqual(end(sameQueue: false, hasNext: true), .next)
    XCTAssertEqual(end(keepPlaying: false, hasNext: true), .next)
    XCTAssertEqual(end(sameQueue: false), .stop)
    XCTAssertEqual(end(keepPlaying: false), .stop)
  }

  func testABuildIsTheSongsOnItsItemOrWithNoItemOnEitherSide() {
    let item = NSObject()
    let other = NSObject()
    XCTAssertTrue(Player.continues(building: true, item: item, after: item))
    XCTAssertTrue(Player.continues(building: true, item: nil as NSObject?, after: nil))
    // A song with an item of its own put in place since, or one whose item
    // went.
    XCTAssertFalse(Player.continues(building: true, item: other, after: item))
    XCTAssertFalse(Player.continues(building: true, item: item, after: nil))
    XCTAssertFalse(Player.continues(building: true, item: nil, after: item))
    XCTAssertFalse(Player.continues(building: false, item: item, after: item))
    XCTAssertFalse(Player.continues(building: false, item: nil as NSObject?, after: nil))
  }

  func testASeekWaitsForPlayReloadsOrSeeksInTheItem() {
    func step(
      hasItem: Bool = true, isPlaying: Bool = true, isTranscoded: Bool = false,
      target: Double, offset: Double = 0, position: Double = 50
    ) -> Player.SeekStep {
      Player.seekStep(
        hasItem: hasItem, isPlaying: isPlaying, isTranscoded: isTranscoded, target: target,
        offset: offset, position: position)
    }
    XCTAssertEqual(step(hasItem: false, isPlaying: false, target: 120), .waitsForPlay)
    // A load under way starts over at the target.
    XCTAssertEqual(step(hasItem: false, target: 120), .reloads)
    // A file or a direct play seeks anywhere, paused too.
    XCTAssertEqual(step(target: 120), .seeksInItem)
    XCTAssertEqual(step(isPlaying: false, target: 10), .seeksInItem)
    // A transcode only within three seconds of where it is, and never
    // before its own start.
    XCTAssertEqual(step(isTranscoded: true, target: 53), .seeksInItem)
    XCTAssertEqual(step(isTranscoded: true, target: 47), .seeksInItem)
    XCTAssertEqual(step(isTranscoded: true, target: 53.5), .reloads)
    XCTAssertEqual(step(isTranscoded: true, target: 46), .reloads)
    XCTAssertEqual(step(isTranscoded: true, target: 49, offset: 49.5), .reloads)
    XCTAssertEqual(step(isPlaying: false, isTranscoded: true, target: 120), .reloads)
  }

  func testUpcomingSongsFollowTheRepeatMode() {
    func upcoming(_ active: Int, of count: Int, _ mode: String) -> [Int] {
      Player.upcomingIndices(2, queueCount: count, active: active, mode: mode)
    }
    let none = PlaybackMode.defaultPlayback
    XCTAssertEqual(upcoming(0, of: 4, none), [1, 2])
    XCTAssertEqual(upcoming(2, of: 4, none), [3])
    XCTAssertEqual(upcoming(3, of: 4, none), [])
    // Repeat all goes around, never to the current song.
    XCTAssertEqual(upcoming(3, of: 4, PlaybackMode.repeatAlbum), [0, 1])
    XCTAssertEqual(upcoming(1, of: 2, PlaybackMode.repeatAlbum), [0])
    XCTAssertEqual(upcoming(0, of: 1, PlaybackMode.repeatAlbum), [])
    XCTAssertEqual(upcoming(0, of: 4, PlaybackMode.repeatOnce), [])
  }

  /// Fails unless the fields named in `expected` have its values; the
  /// others are not looked at.
  private func assertFields(
    of player: Player, _ expected: [String: String], file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let state = world.state(of: player)
    assertEqual(
      state.filter { expected.keys.contains($0.key) }, expected, file: file, line: line)
  }

  /// What the player publishes of its queue and its index from here on, in
  /// order: the car's lists and the widgets take both as they come.
  private func publishedQueue(of player: Player) -> Recorded<String> {
    Recorded(
      player.$queue.dropFirst().map { "queue of \($0.count)" }
        .merge(with: player.$activeQueueIdx.dropFirst().map { "index \($0)" }))
  }

  /// The queue events the player sends from here on.
  private func events(of player: Player) -> Recorded<Player.QueueEvent> {
    Recorded(player.queueEvents)
  }

  // MARK: A launch

  func testAPlayerWithoutAStoredQueueHoldsNothing() async {
    let player = await makePlayer()
    assertState(
      of: player,
      [
        "counter.load": "0", "counter.noProgress": "0", "counter.play": "0",
        "counter.replacements": "0", "counter.starLookup": "0", "counter.start": "0",
        "counter.userStarts": "0", "flags.blocked": "false", "flags.buffering": "false",
        "flags.failed": "false", "flags.generatingMix": "false", "flags.loading": "false",
        "flags.playing": "false", "flags.waiting": "false", "item": "none",
        "item.accessLog": "none", "item.bufferGrewAt": "none", "item.countedFailed": "none",
        "item.end": "none", "item.failure": "none", "item.hasPlayed": "false",
        "item.inPlayer": "none", "item.loadedRanges": "none", "item.offset": "0.0",
        "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "keep.building": "false", "keep.generation": "0",
        "player.volume": "1.0", "queue.failures": "0", "queue.finished": "false", "queue.ids": "",
        "queue.index": "0", "queue.mode": "default", "queue.radio": "none",
        "queue.shuffling": "false", "queue.stored": "", "session.accepted": "none",
        "session.genres": "", "session.lastPlayback": "none", "session.started": "none",
        "song.announcementOwed": "false", "song.cacheTriggered": "false", "song.cover": "",
        "song.duration": "0.0", "song.handedOff": "none", "song.listened": "0.0",
        "song.observed": "0.0", "song.progress": "0.0", "song.qualified": "false",
        "song.reloadedFailed": "none", "song.restarted": "none", "song.resumedAt": "none",
        "song.serverStarred": "false", "song.skippedSinceHandOff": "false",
        "song.starLookupFailed": "false", "song.starred": "false", "song.startPosition": "0.0",
        "start.pending": "none", "start.resumeAfterInterruption": "false", "start.settle": "none",
        "start.watch": "none", "stored.index": "none", "stored.listened": "0",
        "stored.mode": "none", "stored.progress": "none", "stored.qualified": "0",
        "stored.queue": "", "stored.shuffle": "none", "wait": "none", "wiring.avoids": "set",
        "wiring.buffering": "set", "wiring.interruptions": "2", "wiring.loudness": "3",
        "wiring.modes": "none", "wiring.ratings": "set", "wiring.reachability": "set",
        "wiring.stars": "set",
      ])
    assertEffects([])
  }

  func testRestoreAtStoredSongAndPosition() async {
    world.defaults.nowPlayingProgress = 0.25
    world.defaults.nowPlayingListened = 12
    world.defaults.playbackMode = PlaybackMode.repeatAlbum
    let player = await makePlayer(["a", "b", "c"], at: 1)
    assertState(
      of: player,
      [
        "counter.load": "1", "counter.noProgress": "1", "counter.play": "0",
        "counter.replacements": "1", "counter.starLookup": "1", "counter.start": "0",
        "counter.userStarts": "0", "flags.blocked": "false", "flags.buffering": "false",
        "flags.failed": "false", "flags.generatingMix": "false", "flags.loading": "false",
        "flags.playing": "false", "flags.waiting": "false", "item": "none",
        "item.accessLog": "none", "item.bufferGrewAt": "none", "item.countedFailed": "none",
        "item.end": "none", "item.failure": "none", "item.hasPlayed": "false",
        "item.inPlayer": "none", "item.loadedRanges": "none", "item.offset": "0.0",
        "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "keep.building": "false", "keep.generation": "0",
        "player.volume": "1.0", "queue.failures": "0", "queue.finished": "false",
        "queue.ids": "a,b,c", "queue.index": "1", "queue.mode": "repeatAlbum",
        "queue.radio": "none", "queue.shuffling": "false", "queue.stored": "",
        "session.accepted": "none", "session.genres": "", "session.lastPlayback": "none",
        "session.started": "none", "song.announcementOwed": "true", "song.cacheTriggered": "false",
        "song.cover": "", "song.duration": "200.0", "song.handedOff": "none",
        "song.listened": "12.0", "song.observed": "50.0", "song.progress": "0.25",
        "song.qualified": "false", "song.reloadedFailed": "none", "song.restarted": "none",
        "song.resumedAt": "none", "song.serverStarred": "false",
        "song.skippedSinceHandOff": "false", "song.starLookupFailed": "false",
        "song.starred": "false", "song.startPosition": "50.0", "start.pending": "none",
        "start.resumeAfterInterruption": "false", "start.settle": "none", "start.watch": "none",
        "stored.index": "1", "stored.listened": "12", "stored.mode": "repeatAlbum",
        "stored.progress": "0.25", "stored.qualified": "none", "stored.queue": "a,b,c",
        "stored.shuffle": "none", "wait": "none", "wiring.avoids": "set", "wiring.buffering": "set",
        "wiring.interruptions": "2", "wiring.loudness": "3", "wiring.modes": "none",
        "wiring.ratings": "set", "wiring.reachability": "set", "wiring.stars": "set",
      ])
  }

  func testRestoreAnnouncesNothing() async {
    _ = await makePlayer(["a", "b", "c"], at: 1)
    assertEffects(["cache only c", "now playing b"])
  }

  func testRestoreKeepsShuffledOrder() async {
    world.defaults.shuffleOrder = [2, 0, 1]
    let player = await makePlayer(["a", "b", "c"], at: 0)
    assertFields(
      of: player,
      [
        "queue.ids": "c,a,b", "queue.index": "1", "queue.shuffling": "true",
        "queue.stored": "a,b,c", "stored.index": "0", "stored.queue": "a,b,c",
        "stored.shuffle": "[2, 0, 1]",
      ])
  }

  func testRestoreIgnoresABrokenShuffleOrder() async {
    world.defaults.shuffleOrder = [0, 0, 1]
    let player = await makePlayer(["a", "b", "c"], at: 2)
    assertFields(
      of: player,
      [
        "queue.ids": "a,b,c", "queue.index": "2", "queue.shuffling": "false", "queue.stored": "",
        "stored.index": "2", "stored.queue": "a,b,c", "stored.shuffle": "none",
      ])
  }

  func testRestoreClampsAnIndexPastTheEnd() async {
    world.defaults.nowPlayingProgress = 0.5
    world.defaults.nowPlayingListened = 30
    world.defaults.nowPlayingQualified = true
    let player = await makePlayer(["a", "b", "c"], at: 7)
    assertFields(
      of: player,
      [
        "queue.index": "2", "song.listened": "0.0", "song.progress": "0.0",
        "song.qualified": "false", "song.startPosition": "0.0", "stored.index": "2",
        "stored.listened": "0", "stored.progress": "none", "stored.qualified": "0",
      ])
  }

  func testRestoreNeverCountsAQualifiedSongAgain() async {
    world.defaults.nowPlayingProgress = 0.5
    world.defaults.nowPlayingListened = 150
    world.defaults.nowPlayingQualified = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    assertFields(
      of: player, ["song.listened": "150.0", "song.observed": "100.0", "song.qualified": "true"])
    let mark = world.effects.count
    hear(player, 101...150)
    assertFields(
      of: player, ["song.listened": "200.0", "song.observed": "150.0", "song.qualified": "true"])
    assertEffects(since: mark, ["cache only c", "prefetch c", "cache c"])
  }

  func testStationIsNotRestored() async {
    let station = Radio(id: "station", name: "Station", streamUrl: "https://radio.example/live")
    _ = world.service.addToQueue(item: station.toPlayable())
    world.defaults.queueActiveIdx = 0
    world.defaults.nowPlayingProgress = 0.3
    world.defaults.nowPlayingListened = 5
    world.defaults.nowPlayingQualified = true
    world.defaults.shuffleOrder = [0]
    let player = await makePlayer()
    assertFields(
      of: player,
      [
        "queue.ids": "", "stored.index": "none", "stored.listened": "0", "stored.progress": "none",
        "stored.qualified": "0", "stored.queue": "", "stored.shuffle": "none",
      ])
    assertEffects([])
  }

  // MARK: What each transition resets

  /// A player on the second of three songs with every field dirtied, and
  /// that state.
  private func makeDirtyPlayer() async -> (Player, [String: String]) {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.debugDirty()
    return (player, world.state(of: player))
  }

  func testTheDirtyStateDiffersFromARestoredOneInEveryFieldATransitionMayReset() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    let before = world.state(of: player)
    player.debugDirty()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "30", "counter.noProgress": "40", "counter.play": "10",
        "counter.replacements": "60", "counter.starLookup": "70", "counter.start": "20",
        "counter.userStarts": "50", "flags.blocked": "true", "flags.buffering": "true",
        "flags.failed": "true", "flags.generatingMix": "true", "flags.loading": "true",
        "flags.playing": "true", "flags.waiting": "true", "item": "set", "item.accessLog": "set",
        "item.bufferGrewAt": "set", "item.countedFailed": "current", "item.end": "set",
        "item.failure": "set", "item.hasPlayed": "true", "item.loadedRanges": "set",
        "item.offset": "67.0", "item.remote": "true", "item.stall": "pending", "item.status": "set",
        "item.timeObserver": "set", "item.transcoded": "true", "item.watchdog": "pending",
        "keep.after": "current", "keep.building": "true", "keep.generation": "7",
        "queue.failures": "2", "queue.finished": "true",
        "queue.radio": "https://dirty.example/stream", "queue.shuffling": "true",
        "queue.stored": "c,b,a", "session.accepted": "accepted,artist,album",
        "session.genres": "dirty", "session.lastPlayback": "set", "session.started": "set",
        "song.announcementOwed": "false", "song.cacheTriggered": "true", "song.cover": "dirty",
        "song.duration": "65.0", "song.handedOff": "handed", "song.listened": "61.0",
        "song.observed": "62.0", "song.progress": "0.66", "song.qualified": "true",
        "song.reloadedFailed": "reloaded", "song.restarted": "restarted", "song.resumedAt": "64.0",
        "song.serverStarred": "true", "song.skippedSinceHandOff": "true",
        "song.starLookupFailed": "true", "song.starred": "true", "song.startPosition": "63.0",
        "start.pending": "resumes=1 played=1.5 activating=true interrupted=true",
        "start.resumeAfterInterruption": "true", "start.settle": "pending",
        "start.watch": "waiting", "wait": "reloading=true probed=68",
      ])
    let after = world.state(of: player)
    // What it leaves alone: the queue's rows and index, the repeat mode, what
    // is stored, the AVPlayer and the observers set up once.
    XCTAssertEqual(
      before.keys.filter { before[$0] == after[$0] }.sorted(),
      [
        "item.inPlayer", "player.volume", "queue.ids", "queue.index", "queue.mode",
        "stored.index", "stored.listened", "stored.mode", "stored.progress", "stored.qualified",
        "stored.queue", "stored.shuffle", "wiring.avoids", "wiring.buffering",
        "wiring.interruptions", "wiring.loudness", "wiring.modes", "wiring.ratings",
        "wiring.reachability", "wiring.stars",
      ])
  }

  func testSongChangeResetsTheSongAndKeepsTheRest() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let events = events(of: player)
    player.setNowPlaying(playAudio: false)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "counter.starLookup": "71",
        "flags.failed": "false", "flags.loading": "false", "flags.waiting": "false", "item": "none",
        "item.accessLog": "none", "item.bufferGrewAt": "none", "item.countedFailed": "none",
        "item.end": "none", "item.failure": "none", "item.hasPlayed": "false",
        "item.loadedRanges": "none", "item.offset": "0.0", "item.remote": "false",
        "item.stall": "none", "item.status": "none", "item.timeObserver": "none",
        "item.transcoded": "false", "item.watchdog": "none", "keep.after": "none",
        "queue.finished": "false", "song.announcementOwed": "true", "song.cacheTriggered": "false",
        "song.cover": "", "song.duration": "200.0", "song.handedOff": "none",
        "song.listened": "0.0", "song.observed": "132.0", "song.qualified": "false",
        "song.reloadedFailed": "none", "song.restarted": "none", "song.resumedAt": "none",
        "song.serverStarred": "false", "song.starLookupFailed": "false", "song.starred": "false",
        "song.startPosition": "132.0", "wait": "none",
      ])
    // Left from the song before: that streaming was blocked, and a build
    // under way.
    assertFields(
      of: player,
      [
        "flags.blocked": "true", "keep.building": "true", "song.skippedSinceHandOff": "true",
      ])
    assertEffects(since: mark, ["cache only c", "now playing b"])
    XCTAssertEqual(events.values, [.changed])
  }

  func testSongChangeThatPlaysForgetsTheStoredPositionAndAsksForTheOutput() async {
    world.defaults.nowPlayingProgress = 0.4
    world.defaults.nowPlayingListened = 9
    world.defaults.nowPlayingQualified = true
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    player.setNowPlaying()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "counter.play": "11",
        "counter.starLookup": "71", "flags.failed": "false", "flags.loading": "false",
        "flags.waiting": "false", "item": "none", "item.accessLog": "none",
        "item.bufferGrewAt": "none", "item.countedFailed": "none", "item.end": "none",
        "item.failure": "none", "item.hasPlayed": "false", "item.loadedRanges": "none",
        "item.offset": "0.0", "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "queue.finished": "false", "song.announcementOwed": "true",
        "song.cacheTriggered": "false", "song.cover": "", "song.duration": "200.0",
        "song.handedOff": "none", "song.listened": "0.0", "song.observed": "0.0",
        "song.progress": "0.0", "song.qualified": "false", "song.reloadedFailed": "none",
        "song.restarted": "none", "song.resumedAt": "none", "song.serverStarred": "false",
        "song.starLookupFailed": "false", "song.starred": "false", "song.startPosition": "0.0",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.settle": "none", "stored.listened": "0", "stored.progress": "none",
        "stored.qualified": "0", "wait": "none",
      ])
    assertEffects(since: mark, ["cache only c", "now playing b", "siri b", "activate", "siri b"])
  }

  func testStopStartsTheSongOverOnly() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let watch = player.adoptedStart
    player.stop()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "42", "counter.play": "11",
        "flags.loading": "false", "flags.playing": "false", "flags.waiting": "false",
        "item": "none", "item.accessLog": "none", "item.bufferGrewAt": "none",
        "item.countedFailed": "none", "item.end": "none", "item.failure": "none",
        "item.hasPlayed": "false", "item.loadedRanges": "none", "item.offset": "0.0",
        "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "song.announcementOwed": "true", "song.listened": "0.0",
        "song.observed": "0.0", "song.progress": "0.0", "song.qualified": "false",
        "song.startPosition": "0.0",
        "start.pending": "resumes=1 played=1.5 activating=false interrupted=true",
        "start.resumeAfterInterruption": "false", "start.settle": "none", "stored.listened": "0",
        "stored.qualified": "0", "wait": "none",
      ])
    // Left as they were: the song stays handed over and failed, its reloads
    // stay counted, and an adopted start still waits to be heard.
    assertFields(
      of: player,
      [
        "flags.failed": "true", "song.cacheTriggered": "true", "song.handedOff": "handed",
        "song.reloadedFailed": "reloaded", "song.restarted": "restarted", "song.resumedAt": "64.0",
        "start.watch": "waiting",
      ])
    assertEffects(since: mark, ["report stopped b at 62.0", "siri none"])
    XCTAssertNil(watch?.outcome)
  }

  func testStopKeepsAnItemThatBeganAtTheSongsStart() async {
    let (player, _) = await makeDirtyPlayer()
    player.arrangeItemFromTheSongsStart()
    let before = world.state(of: player)
    player.stop()
    assertFields(
      of: player,
      [
        "counter.load": "30", "item": "set", "item.hasPlayed": "true", "item.stall": "none",
        "item.status": "set", "item.timeObserver": "set", "item.watchdog": "pending",
      ])
    XCTAssertEqual(before["item"], "set")
  }

  func testPauseEndsTheStartAndKeepsTheSong() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let events = events(of: player)
    let watch = player.adoptedStart
    player.pause()
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "41", "counter.play": "11", "counter.start": "21",
        "flags.playing": "false", "flags.waiting": "false", "item.stall": "none",
        "song.resumedAt": "none", "start.pending": "none", "start.resumeAfterInterruption": "false",
        "start.settle": "none", "start.watch": "none", "wait": "none",
      ])
    assertEffects(since: mark, ["report paused b at 62.0"])
    XCTAssertEqual(events.values, [.paused])
    XCTAssertEqual(watch?.outcome, .silent("start ended"))
  }

  func testLogoutEmptiesThePlayer() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let published = publishedQueue(of: player)
    player.clearForLogout()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "counter.play": "11",
        "counter.start": "21", "counter.userStarts": "51", "flags.blocked": "false",
        "flags.failed": "false", "flags.loading": "false", "flags.playing": "false",
        "flags.waiting": "false", "item": "none", "item.accessLog": "none",
        "item.bufferGrewAt": "none", "item.countedFailed": "none", "item.end": "none",
        "item.failure": "none", "item.hasPlayed": "false", "item.loadedRanges": "none",
        "item.offset": "0.0", "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "queue.failures": "0", "queue.finished": "false", "queue.ids": "",
        "queue.index": "0", "queue.radio": "none", "queue.shuffling": "false", "queue.stored": "",
        "session.accepted": "none", "session.genres": "", "session.started": "none",
        "song.cacheTriggered": "false", "song.cover": "", "song.handedOff": "none",
        "song.listened": "0.0", "song.observed": "0.0", "song.progress": "0.0",
        "song.qualified": "false", "song.reloadedFailed": "none", "song.restarted": "none",
        "song.resumedAt": "none", "song.startPosition": "0.0", "start.pending": "none",
        "start.resumeAfterInterruption": "false", "start.settle": "none", "start.watch": "none",
        "stored.index": "none", "stored.listened": "0", "stored.qualified": "0", "stored.queue": "",
        "wait": "none",
      ])
    // Left of the account that went: its song's length and heart, and a
    // build under way; nothing reads them without a song in place.
    assertFields(
      of: player,
      [
        "flags.generatingMix": "true", "keep.building": "true", "session.lastPlayback": "set",
        "song.duration": "65.0", "song.serverStarred": "true",
        "song.starLookupFailed": "true", "song.starred": "true",
      ])
    assertEffects(since: mark, ["siri none"])
    // The queue goes before the index, the other way round from a new queue.
    XCTAssertEqual(published.values, ["queue of 0", "index 0"])
  }

  func testNewQueueStartsUnshuffled() async {
    let (player, before) = await makeDirtyPlayer()
    let published = publishedQueue(of: player)
    player.replaceQueue(rows("x", "y"), at: 1)
    assertChanges(
      of: player, since: before,
      [
        "counter.replacements": "61", "queue.failures": "0", "queue.ids": "x,y",
        "queue.radio": "none", "queue.shuffling": "false", "queue.stored": "",
      ])
    XCTAssertEqual(published.values, ["index 1", "queue of 2"])
  }

  func testStationStartLeavesNoSongWaiting() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let started = player.playRadioItem(
      radio: Radio(id: "station", name: "Station", streamUrl: "file://localhost/dev/null"))
    XCTAssertTrue(started)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "counter.play": "11",
        "counter.replacements": "61", "counter.start": "21", "counter.userStarts": "51",
        "flags.blocked": "false", "flags.failed": "false", "flags.waiting": "false",
        "item.accessLog": "none", "item.bufferGrewAt": "none", "item.countedFailed": "none",
        "item.end": "none", "item.failure": "none", "item.hasPlayed": "false",
        "item.inPlayer": "current", "item.loadedRanges": "none", "item.offset": "0.0",
        "item.remote": "false", "item.stall": "none", "item.transcoded": "false",
        "item.watchdog": "none", "keep.after": "none", "queue.failures": "0",
        "queue.ids": "station", "queue.index": "0", "queue.radio": "file://localhost/dev/null",
        "queue.shuffling": "false", "queue.stored": "", "session.accepted": "none",
        "session.genres": "", "session.started": "none", "song.announcementOwed": "true",
        "song.cacheTriggered": "false", "song.cover": "", "song.duration": "inf",
        "song.handedOff": "none", "song.listened": "0.0", "song.observed": "0.0",
        "song.progress": "0.0", "song.qualified": "false", "song.reloadedFailed": "none",
        "song.restarted": "none", "song.resumedAt": "none", "song.startPosition": "0.0",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.settle": "none", "stored.queue": "station", "wait": "none",
      ])
    // Left of the song before: what was stored of it, and its heart.
    assertFields(
      of: player,
      [
        "song.starred": "true",
        "start.resumeAfterInterruption": "true", "start.watch": "waiting", "stored.index": "1",
        "stored.listened": "none", "stored.qualified": "none",
      ])
    assertEffects(
      since: mark,
      ["report stopped b at 62.0", "cache only ", "siri station", "activate", "siri station"])
  }

  func testDetachDropsTheItemAndItsObservers() async {
    let (player, before) = await makeDirtyPlayer()
    player.detachItem()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "item": "none", "item.accessLog": "none",
        "item.bufferGrewAt": "none", "item.countedFailed": "none", "item.end": "none",
        "item.failure": "none", "item.hasPlayed": "false", "item.loadedRanges": "none",
        "item.offset": "0.0", "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none",
      ])
  }

  func testEndStartEndsEverythingWaitingToStart() async {
    let (player, before) = await makeDirtyPlayer()
    let watch = player.adoptedStart
    player.endStart()
    assertChanges(
      of: player, since: before,
      [
        "start.pending": "none", "start.resumeAfterInterruption": "false", "start.settle": "none",
        "start.watch": "none",
      ])
    XCTAssertEqual(watch?.outcome, .silent("start ended"))
  }

  func testACollectionTheUserStartsReplacesTheQueueAndTheSession() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let started = player.playItem(
      item: SongCollection(id: "new", name: "New", songs: [.fixture("x"), .fixture("y")]),
      startingAt: 1)
    XCTAssertTrue(started)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "counter.play": "11",
        "counter.replacements": "61", "counter.starLookup": "71", "counter.start": "21",
        "counter.userStarts": "51", "flags.failed": "false", "flags.loading": "false",
        "flags.waiting": "false", "item": "none", "item.accessLog": "none",
        "item.bufferGrewAt": "none", "item.countedFailed": "none", "item.end": "none",
        "item.failure": "none", "item.hasPlayed": "false", "item.loadedRanges": "none",
        "item.offset": "0.0", "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "queue.failures": "0", "queue.finished": "false", "queue.ids": "x,y",
        "queue.radio": "none", "queue.shuffling": "false", "queue.stored": "",
        "session.accepted": "none", "session.genres": "", "session.started": "none",
        "song.announcementOwed": "true", "song.cacheTriggered": "false", "song.cover": "",
        "song.duration": "200.0", "song.handedOff": "none", "song.listened": "0.0",
        "song.observed": "0.0", "song.progress": "0.0", "song.qualified": "false",
        "song.reloadedFailed": "none", "song.restarted": "none", "song.resumedAt": "none",
        "song.serverStarred": "false", "song.starLookupFailed": "false", "song.starred": "false",
        "song.startPosition": "0.0",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.settle": "none", "stored.listened": "0", "stored.qualified": "0",
        "stored.queue": "x,y", "wait": "none",
      ])
    assertEffects(
      since: mark,
      ["report stopped b at 62.0", "cache only ", "now playing y", "siri y", "activate", "siri y"])
  }

  func testAnAdoptedQueueStandsWhereTheOtherDeviceLeftIt() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    let events = events(of: player)
    let entries = ["x", "y"].map {
      QueueEntry(song: .fixture($0), contextName: "Album", isFromPlaylist: false)
    }
    let adopted = player.adoptQueue(
      QueueSnapshot(
        entries: entries, activeIndex: 1, position: 73, qualified: true, listened: 110,
        playbackMode: PlaybackMode.repeatAlbum),
      play: true)
    XCTAssertTrue(adopted)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "42", "counter.play": "12",
        "counter.replacements": "61", "counter.starLookup": "71", "counter.start": "22",
        "counter.userStarts": "51", "flags.blocked": "false", "flags.failed": "false",
        "flags.loading": "false", "flags.playing": "false", "flags.waiting": "false",
        "item": "none", "item.accessLog": "none", "item.bufferGrewAt": "none",
        "item.countedFailed": "none", "item.end": "none", "item.failure": "none",
        "item.hasPlayed": "false", "item.loadedRanges": "none", "item.offset": "0.0",
        "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "queue.failures": "0", "queue.finished": "false", "queue.ids": "x,y",
        "queue.mode": "repeatAlbum", "queue.radio": "none", "queue.shuffling": "false",
        "queue.stored": "", "session.accepted": "none", "session.genres": "",
        "session.started": "none", "song.announcementOwed": "true", "song.cacheTriggered": "false",
        "song.cover": "", "song.duration": "200.0", "song.handedOff": "none",
        "song.listened": "110.0", "song.observed": "73.0", "song.progress": "0.365",
        "song.reloadedFailed": "none", "song.restarted": "none", "song.resumedAt": "none",
        "song.serverStarred": "false", "song.starLookupFailed": "false", "song.starred": "false",
        "song.startPosition": "73.0",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.resumeAfterInterruption": "false", "start.settle": "none", "stored.listened": "110",
        "stored.mode": "repeatAlbum", "stored.progress": "0.365", "stored.qualified": "1",
        "stored.queue": "x,y", "wait": "none",
      ])
    assertEffects(
      since: mark,
      [
        "report paused b at 62.0", "report stopped b at 62.0", "cache only x", "prefetch x",
        "cache x", "cache only x", "now playing y", "siri y", "activate",
      ])
    XCTAssertEqual(events.values, [.paused, .changed, .changed, .synced])
  }

  func testAHandOffDropsWhatWasPendingAndStopsCountingTheSong() async {
    let (player, before) = await makeDirtyPlayer()
    let events = events(of: player)
    player.handOff()
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "11", "counter.start": "21", "song.handedOff": "b",
        "song.skippedSinceHandOff": "false", "start.pending": "none",
        "start.resumeAfterInterruption": "false", "start.settle": "none", "start.watch": "none",
      ])
    XCTAssertEqual(events.values, [.synced])
  }

  func testASeekOnATranscodeLoadsTheSongAgainAtTheTarget() async {
    let (player, before) = await makeDirtyPlayer()
    let mark = world.effects.count
    player.seek(to: 0.5)
    await world.wait(for: "source")
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "31", "counter.noProgress": "41", "flags.blocked": "false",
        "flags.failed": "false", "item": "none", "item.accessLog": "none",
        "item.bufferGrewAt": "none", "item.countedFailed": "none", "item.end": "none",
        "item.failure": "none", "item.hasPlayed": "false", "item.loadedRanges": "none",
        "item.offset": "0.0", "item.remote": "false", "item.stall": "none", "item.status": "none",
        "item.timeObserver": "none", "item.transcoded": "false", "item.watchdog": "none",
        "keep.after": "none", "song.observed": "32.5", "song.progress": "0.5",
        "song.startPosition": "32.5",
      ])
    assertEffects(since: mark, ["report playing b at 32.5", "source b at 32"])
  }

  func testASeekWhilePausedWithoutAnItemMovesWherePlayStarts() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    let before = world.state(of: player)
    let events = events(of: player)
    player.seek(to: 0.5)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "song.progress": "0.5",
        "song.startPosition": "100.0", "stored.listened": "0", "stored.progress": "0.5",
      ])
    XCTAssertEqual(events.values, [.changed])
  }

  // MARK: A real item

  // These attach files to the AVPlayer through the product's own load, so
  // the item's observers are built and stored as on a device. The player
  // stays paused and no activation is answered: nothing sounds.

  func testALocalFileAttachesWithItsObserversDetachesAndAttachesAgain() async throws {
    world.localFiles["b"] = try makeSilentFile()
    let player = await makePlayer(["a", "b", "c"], at: 1)
    var before = world.state(of: player)
    player.loadItem(at: 0)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "flags.loading": "true", "item": "set",
        "item.accessLog": "set", "item.end": "set", "item.failure": "set",
        "item.inPlayer": "current", "item.status": "set", "item.timeObserver": "set",
      ])
    await next(player.$isMediaLoading.dropFirst())
    assertFields(of: player, ["flags.failed": "false", "flags.loading": "false", "item": "set"])

    before = world.state(of: player)
    player.detachItem()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "3", "counter.noProgress": "3", "item": "none", "item.accessLog": "none",
        "item.end": "none", "item.failure": "none", "item.inPlayer": "none", "item.status": "none",
        "item.timeObserver": "none",
      ])

    // Again, half a second in: the item is seeked there.
    before = world.state(of: player)
    player.loadItem(at: 0.5)
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "4", "counter.noProgress": "4", "flags.loading": "true", "item": "set",
        "item.accessLog": "set", "item.end": "set", "item.failure": "set",
        "item.inPlayer": "current", "item.status": "set", "item.timeObserver": "set",
        "song.startPosition": "0.5",
      ])
    await next(player.$isMediaLoading.dropFirst())
    assertFields(of: player, ["flags.failed": "false", "flags.loading": "false", "item": "set"])
    assertEffects(["cache only c", "now playing b"])
  }

  func testALocalFileThatCannotBeReadCountsAsFailedAndStaysForPlay() async throws {
    let file = try makeTemporaryFolder().appendingPathComponent("broken.wav")
    try Data("not audio".utf8).write(to: file)
    world.localFiles["b"] = file
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.loadItem(at: 0)
    let before = world.state(of: player)
    let mark = world.effects.count
    // The failed item's report asks the cache whether the file was its own.
    await world.wait(for: "evict")
    // Paused, the failed file stays in place for Play to ask again.
    assertFields(
      of: player,
      [
        "flags.failed": "true", "flags.loading": "false", "flags.playing": "false", "item": "set",
        "queue.failures": "0",
      ])
    XCTAssertEqual(before["flags.loading"], "true")
    assertEffects(since: mark, ["evict broken.wav"])
  }

  func testAStationReloadPutsAFreshItemInPlace() async throws {
    let file = try makeSilentFile(named: "station.wav")
    let player = await makePlayer(["a", "b", "c"], at: 1)
    var before = world.state(of: player)
    let started = player.playRadioItem(
      radio: Radio(id: "station", name: "Station", streamUrl: "file://localhost\(file.path)"))
    XCTAssertTrue(started)
    let address = "file://localhost\(file.path)"
    XCTAssertEqual(world.state(of: player)["queue.radio"], address)
    before["queue.radio"] = address
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "counter.play": "1",
        "counter.replacements": "2", "counter.start": "1", "counter.userStarts": "1",
        "flags.loading": "true", "item": "set", "item.inPlayer": "current", "item.status": "set",
        "item.timeObserver": "set", "queue.ids": "station", "queue.index": "0",
        "song.duration": "inf",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "stored.queue": "station",
      ])
    await next(player.$isMediaLoading.dropFirst())
    assertFields(
      of: player, ["flags.failed": "false", "flags.loading": "false", "item.inPlayer": "current"])

    before = world.state(of: player)
    let item = player.playerItem
    player.reloadRadioItem()
    // Another item with observers of its own; the fields read the same.
    XCTAssertNotNil(player.playerItem)
    XCTAssertFalse(player.playerItem === item)
    assertChanges(of: player, since: before, ["counter.noProgress": "3"])
    await next(player.$isMediaLoading.dropFirst())
    assertFields(
      of: player, ["flags.failed": "false", "flags.loading": "false", "item.inPlayer": "current"])
  }

  // MARK: A start

  func testUserTookOverVoidsWhatWasPending() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.dropPendingStarts()
    var before = world.state(of: player)
    var mark = world.effects.count
    await answerActivation()
    assertChanges(of: player, since: before, [:])
    assertEffects(since: mark, [])

    let build = Task { await player.playSomething() }
    await world.wait(for: "mix")
    before = world.state(of: player)
    mark = world.effects.count
    player.dropPendingStarts()
    world.mixes.removeFirst().resume(returning: ([.fixture("x")], nil))
    let played = await build.value
    XCTAssertFalse(played)
    assertChanges(
      of: player, since: before,
      ["counter.play": "3", "counter.start": "2", "flags.generatingMix": "false"])
    assertEffects(since: mark, [])
  }

  func testPlayOnARestoredQueueLoadsItsSongOnceTheOutputIsThere() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    var before = world.state(of: player)
    player.play()
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "1",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
      ])
    before = world.state(of: player)
    await answerActivation()
    await world.wait(for: "source")
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "flags.loading": "true",
        "flags.playing": "true", "song.announcementOwed": "false",
        "start.pending": "resumes=0 played=0.0 activating=false interrupted=false",
      ])
    assertEffects([
      "cache only c", "now playing b", "siri b", "activate", "report starting b at 0.0",
      "report playing b at 0.0", "source b at 0",
    ])
  }

  func testInterruptionWhileActivatingKeepsTheStart() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    let before = world.state(of: player)
    player.interruptionBegan(reason: "0", options: "-")
    assertChanges(
      of: player, since: before,
      [
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=true",
        "start.resumeAfterInterruption": "true", "start.settle": "pending",
      ])
  }

  func testFailedActivationOfAKeptStartTriesAgain() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    var before = world.state(of: player)
    await answerActivation(false, error: activationError)
    assertChanges(
      of: player, since: before,
      ["start.pending": "resumes=0 played=0.0 activating=false interrupted=true"])

    before = world.state(of: player)
    let mark = world.effects.count
    player.resumeAfterSettle()
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "2",
        "start.pending": "resumes=1 played=0.0 activating=true interrupted=true",
        "start.settle": "none",
      ])
    assertEffects(since: mark, ["siri b", "activate"])
  }

  func testSettleWaitsForAnActivationUnderWay() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    let before = world.state(of: player)
    let mark = world.effects.count
    let settle = player.armedSettle
    player.resumeAfterSettle()
    // Armed anew, not left as it was.
    XCTAssertNotNil(player.armedSettle)
    XCTAssertFalse(player.armedSettle === settle)
    assertChanges(of: player, since: before, [:])
    assertEffects(since: mark, [])
  }

  func testSettleGivesUpAfterThreeResumes() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    for _ in 1...3 {
      await answerActivation(false, error: activationError)
      player.resumeAfterSettle()
    }
    await answerActivation(false, error: activationError)
    let before = world.state(of: player)
    let mark = world.effects.count
    let events = events(of: player)
    player.resumeAfterSettle()
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "5", "counter.start": "1",
        "start.pending": "none", "start.settle": "none",
      ])
    assertEffects(since: mark, [])
    XCTAssertEqual(
      before["start.pending"], "resumes=3 played=0.0 activating=false interrupted=true")
    XCTAssertEqual(events.values, [.paused])
  }

  func testSettleWithoutOutputWaitsAnotherRound() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    await answerActivation(false, error: activationError)
    world.outputs = []
    let before = world.state(of: player)
    let mark = world.effects.count
    let settle = player.armedSettle
    player.resumeAfterSettle()
    // Armed anew, not left as it was.
    XCTAssertNotNil(player.armedSettle)
    XCTAssertFalse(player.armedSettle === settle)
    assertChanges(
      of: player, since: before,
      ["start.pending": "resumes=1 played=0.0 activating=false interrupted=true"])
    assertEffects(since: mark, [])
  }

  func testTheEndOfAnInterruptionResumesOrPausesAStartKeptWhileActivating() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    var before = world.state(of: player)
    var mark = world.effects.count
    player.interruptionEnded(shouldResume: true)
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "2",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.resumeAfterInterruption": "false", "start.settle": "none",
      ])
    assertEffects(since: mark, ["siri b", "activate"])

    player.interruptionBegan(reason: "0", options: "-")
    before = world.state(of: player)
    mark = world.effects.count
    let events = events(of: player)
    player.interruptionEnded(shouldResume: false)
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "3", "counter.start": "1",
        "start.pending": "none", "start.resumeAfterInterruption": "false", "start.settle": "none",
      ])
    assertEffects(since: mark, [])
    XCTAssertEqual(events.values, [.paused])
  }

  func testTheWatchKeepsAStartThatAlreadyPlaysThroughAnInterruption() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    await answerActivation()
    var before = world.state(of: player)
    player.interruptionBegan(reason: "0", options: "-")
    assertChanges(
      of: player, since: before,
      ["start.resumeAfterInterruption": "true", "start.settle": "pending"])

    before = world.state(of: player)
    let mark = world.effects.count
    player.resumeAfterSettle()
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "2",
        "start.pending": "resumes=1 played=0.0 activating=true interrupted=false",
        "start.settle": "none",
      ])
    assertEffects(since: mark, ["siri b", "activate"])
  }

  func testAnInterruptionsEndWithoutResumePausesASongThatDoesNotSound() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    await answerActivation()
    player.interruptionBegan(reason: "0", options: "-")
    let before = world.state(of: player)
    let events = events(of: player)
    player.interruptionEnded(shouldResume: false)
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "3", "counter.play": "2", "counter.start": "1",
        "flags.playing": "false", "start.pending": "none", "start.resumeAfterInterruption": "false",
        "start.settle": "none",
      ])
    XCTAssertEqual(events.values, [.paused])
  }

  func testTheWatchPausesOnAnInterruptionOnceTheStartWasHeardOrItsResumesAreUsedUp() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    // No start is pending: it was heard.
    player.arrangeShownAsPlaying()
    var before = world.state(of: player)
    player.interruptionBegan(reason: "1", options: "-")
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "1", "counter.start": "1",
        "flags.playing": "false", "start.resumeAfterInterruption": "true",
      ])

    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    for _ in 1...3 {
      await answerActivation(false, error: activationError)
      player.resumeAfterSettle()
    }
    before = world.state(of: player)
    player.interruptionBegan(reason: "0", options: "-")
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "3", "counter.play": "6", "counter.start": "2",
        "start.pending": "none", "start.resumeAfterInterruption": "false",
      ])
  }

  func testASettleAfterTheActivationSucceededDoesNothing() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    player.interruptionBegan(reason: "0", options: "-")
    await answerActivation()
    let before = world.state(of: player)
    let mark = world.effects.count
    player.resumeAfterSettle()
    assertChanges(of: player, since: before, ["start.settle": "none"])
    assertEffects(since: mark, [])
  }

  func testADismissedDeviceListOnAPausedSongOnlyEndsTheStart() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    let before = world.state(of: player)
    let events = events(of: player)
    await answerActivation(false)
    assertChanges(of: player, since: before, ["start.pending": "none"])
    XCTAssertEqual(events.values, [])
  }

  func testAnAdoptedStartThatCannotActivateIsSilent() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    let entries = ["x", "y"].map {
      QueueEntry(song: .fixture($0), contextName: "Album", isFromPlaylist: false)
    }
    XCTAssertTrue(
      player.adoptQueue(
        QueueSnapshot(
          entries: entries, activeIndex: 0, position: 0, qualified: false, listened: 0,
          playbackMode: PlaybackMode.defaultPlayback),
        play: true))
    let watch = player.adoptedStart
    let before = world.state(of: player)
    await answerActivation(false, error: activationError)
    assertChanges(
      of: player, since: before,
      [
        "start.pending": "resumes=0 played=0.0 activating=false interrupted=false",
        "start.watch": "none",
      ])
    guard case .silent(let reason)? = watch?.outcome else { return XCTFail("no silent outcome") }
    XCTAssertTrue(reason.hasPrefix("activation failed"), reason)
  }

  func testPlayAsksOnceMoreForASongThatFailedWithoutAnItemThenMovesOn() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeFailedSong()
    player.play()
    var before = world.state(of: player)
    await answerActivation()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "flags.failed": "false",
        "flags.loading": "true", "flags.playing": "true", "song.announcementOwed": "false",
        "song.reloadedFailed": "b",
        "start.pending": "resumes=0 played=0.0 activating=false interrupted=false",
      ])

    player.arrangeFailedSong()
    player.play()
    before = world.state(of: player)
    let mark = world.effects.count
    await answerActivation()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "3", "counter.noProgress": "3", "counter.play": "3",
        "counter.starLookup": "2", "flags.failed": "false", "flags.loading": "false",
        "queue.index": "2", "song.announcementOwed": "true", "song.reloadedFailed": "none",
        "stored.index": "2", "stored.listened": "0", "stored.qualified": "0",
      ])
    assertEffects(
      since: mark,
      ["report stopped b at 0.0", "cache only ", "now playing c", "siri c", "activate", "siri c"])
  }

  func testPlayLoadsAnItemCountedAsFailedAgainOnceThenMovesOn() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeItemCountedAsFailed()
    player.play()
    var before = world.state(of: player)
    await answerActivation()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "2", "flags.loading": "true",
        "flags.playing": "true", "item": "none", "item.countedFailed": "none",
        "song.reloadedFailed": "b", "song.resumedAt": "0.0",
        "start.pending": "resumes=0 played=0.0 activating=false interrupted=false",
      ])

    player.arrangeItemCountedAsFailed()
    player.play()
    before = world.state(of: player)
    let mark = world.effects.count
    await answerActivation()
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "3", "counter.noProgress": "3", "counter.play": "3",
        "counter.starLookup": "2", "flags.loading": "false", "item": "none",
        "item.countedFailed": "none", "queue.index": "2", "song.reloadedFailed": "none",
        "song.resumedAt": "none", "stored.index": "2", "stored.listened": "0",
        "stored.qualified": "0",
      ])
    assertEffects(since: mark, ["cache only ", "now playing c", "siri c", "activate", "siri c"])
  }

  func testDismissedDeviceListEndsTheStart() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeShownAsPlaying()
    player.play()
    let before = world.state(of: player)
    let events = events(of: player)
    await answerActivation(false)
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "2", "counter.start": "1",
        "flags.playing": "false", "start.pending": "none",
      ])
    XCTAssertEqual(events.values, [.paused])
  }

  func testAFailedActivationPausesASongWithoutItemOnThePhone() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeShownAsPlaying()
    player.play()
    let before = world.state(of: player)
    await answerActivation(false, error: activationError)
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "2", "counter.start": "1",
        "flags.playing": "false", "start.pending": "none",
      ])
  }

  func testAFailedActivationOnTheWatchLeavesASongWithoutItemShownAsPlaying() async {
    world.keepsStartThroughInterruptions = true
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeShownAsPlaying()
    player.play()
    let before = world.state(of: player)
    await answerActivation(false, error: activationError)
    assertChanges(
      of: player, since: before,
      ["start.pending": "resumes=0 played=0.0 activating=false interrupted=false"])
  }

  func testStartIsHeardAfterThreeSeconds() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.play()
    await answerActivation()
    player.countStartPlayed(1)
    player.countStartPlayed(1)
    world.outputs = []
    player.countStartPlayed(1)
    var before = world.state(of: player)
    // Three seconds played, but into no output.
    XCTAssertEqual(
      before["start.pending"], "resumes=0 played=3.0 activating=false interrupted=false")
    world.outputs = ["Speaker"]
    player.countStartPlayed(1)
    assertChanges(of: player, since: before, ["start.pending": "none"])
    before = world.state(of: player)
    player.countStartPlayed(1)
    assertChanges(of: player, since: before, [:])
  }

  func testPhonePausesOnEveryInterruption() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.arrangeShownAsPlaying()
    var before = world.state(of: player)
    player.interruptionBegan(reason: "1", options: "-")
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "counter.play": "1", "counter.start": "1",
        "flags.playing": "false", "start.resumeAfterInterruption": "true",
      ])

    before = world.state(of: player)
    var mark = world.effects.count
    player.interruptionEnded(shouldResume: false)
    assertChanges(of: player, since: before, ["start.resumeAfterInterruption": "false"])
    assertEffects(since: mark, [])

    player.arrangeShownAsPlaying()
    player.interruptionBegan(reason: "1", options: "-")
    before = world.state(of: player)
    mark = world.effects.count
    player.interruptionEnded(shouldResume: true)
    assertChanges(
      of: player, since: before,
      [
        "counter.play": "3",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "start.resumeAfterInterruption": "false",
      ])
    assertEffects(since: mark, ["siri b", "activate"])

    // Paused before the call, it stays paused whatever the end says.
    player.pause()
    player.interruptionBegan(reason: "1", options: "-")
    before = world.state(of: player)
    mark = world.effects.count
    player.interruptionEnded(shouldResume: true)
    assertChanges(of: player, since: before, [:])
    assertEffects(since: mark, [])
  }

  // MARK: Keep Playing

  /// A player on the last of three songs with Keep Playing on, shown as
  /// playing, with or without an item in place.
  private func makePlayerOnItsLastSong(withItem: Bool) async -> Player {
    world.keepPlaying = true
    let player = await makePlayer(["a", "b", "c"], at: 2)
    player.arrangeShownAsPlaying()
    if withItem { player.arrangeIdleItem() }
    return player
  }

  private var mixed: (songs: [Song], record: MixRecord?) {
    (
      [.fixture("x"), .fixture("y")],
      MixRecord(at: Date(), mode: "keepPlaying", picks: [], eligible: 2, exploreShare: 0, notes: [])
    )
  }

  func testQueueEndBuildsOneContinuation() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    var before = world.state(of: player)
    player.autoPlayOrStop()
    assertChanges(of: player, since: before, ["keep.building": "true"])
    await world.wait(for: "mix")

    before = world.state(of: player)
    player.autoPlayOrStop()
    assertChanges(of: player, since: before, [:])

    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    XCTAssertEqual(world.count(of: "mix"), 1)
  }

  func testContinuationReplacesTheQueue() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    player.shuffleCurrentQueue()
    player.arrangeFailures(2)
    player.autoPlayOrStop()
    await world.wait(for: "mix")
    let mark = world.effects.count
    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    assertFields(
      of: player,
      [
        "flags.playing": "true", "keep.building": "false", "queue.failures": "0",
        "queue.ids": "x,y", "queue.index": "0", "queue.shuffling": "false", "queue.stored": "",
        "start.pending": "resumes=0 played=0.0 activating=true interrupted=false",
        "stored.index": "0", "stored.queue": "x,y", "stored.shuffle": "none",
      ])
    assertEffects(
      since: mark, ["cache only y", "now playing x", "siri x", "activate", "siri x", "mark played"])
  }

  func testSongsQueuedMeanwhilePlayInstead() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    player.autoPlayOrStop()
    await world.wait(for: "mix")
    XCTAssertTrue(player.appendToQueue([.fixture("d")], context: "Album"))
    let mark = world.effects.count
    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    assertFields(
      of: player,
      [
        "keep.building": "false", "queue.ids": "a,b,c,d", "queue.index": "3",
        "stored.queue": "a,b,c,d",
      ])
    assertEffects(since: mark, ["cache only ", "now playing d", "siri d", "activate", "siri d"])
  }

  func testEmptyMixStops() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    player.autoPlayOrStop()
    await world.wait(for: "mix")
    let before = world.state(of: player)
    world.mixes.removeFirst().resume(returning: ([], nil))
    await world.wait(for: "siri none")
    assertChanges(
      of: player, since: before,
      [
        "counter.load": "2", "counter.noProgress": "3", "counter.play": "1",
        "flags.playing": "false", "keep.building": "false", "queue.finished": "true",
        "stored.listened": "0", "stored.qualified": "0",
      ])
  }

  func testPlayDuringTheBuildKeepsIt() async {
    let player = await makePlayerOnItsLastSong(withItem: true)
    var before = world.state(of: player)
    player.nextSong(userInitiated: true)
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "2", "flags.loading": "true", "keep.after": "current",
        "keep.building": "true", "song.skippedSinceHandOff": "true",
      ])
    await world.wait(for: "mix")

    player.pause()
    before = world.state(of: player)
    player.play()
    assertChanges(of: player, since: before, ["flags.playing": "true", "keep.generation": "1"])

    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    assertFields(of: player, ["keep.building": "false", "queue.ids": "x,y", "queue.index": "0"])
  }

  func testPauseDuringTheBuildDropsIt() async {
    let player = await makePlayerOnItsLastSong(withItem: true)
    player.nextSong(userInitiated: true)
    await world.wait(for: "mix")
    player.pause()
    let before = world.state(of: player)
    let mark = world.effects.count
    world.mixes.removeFirst().resume(returning: mixed)
    await next(player.$isMediaLoading.dropFirst())
    assertChanges(of: player, since: before, ["flags.loading": "false", "keep.building": "false"])
    assertEffects(since: mark, [])
  }

  func testAHandoffDuringTheBuildDropsItAndPausesTheSilentSong() async {
    let player = await makePlayerOnItsLastSong(withItem: true)
    player.nextSong(userInitiated: true)
    await world.wait(for: "mix")
    player.handOff()
    let before = world.state(of: player)
    let events = events(of: player)
    world.mixes.removeFirst().resume(returning: mixed)
    await next(player.$isMediaLoading.dropFirst())
    assertChanges(
      of: player, since: before,
      [
        "counter.noProgress": "3", "counter.play": "2", "counter.start": "2",
        "flags.loading": "false", "flags.playing": "false", "keep.building": "false",
      ])
    XCTAssertEqual(events.values, [.paused])
  }

  func testFailedLastSongWithoutItemStillContinues() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    player.arrangeFailedSong()
    player.autoPlayOrStop()
    await world.wait(for: "mix")
    // Play voids the build, and the request that follows takes it up again.
    player.play()
    var before = world.state(of: player)
    player.autoPlayOrStop()
    assertChanges(of: player, since: before, ["keep.generation": "1"])

    before = world.state(of: player)
    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate", count: 2)
    assertFields(of: player, ["keep.building": "false", "queue.ids": "x,y", "queue.index": "0"])
    XCTAssertEqual(world.count(of: "mix"), 1)
  }

  // MARK: Queue edits

  func testClearTakesOutWhatFollowsTheCurrentSongAndUndoPutsItBack() async {
    let player = await makePlayer(["a", "b", "c", "d"], at: 1)
    let before = world.state(of: player)
    let events = events(of: player)
    let mark = world.effects.count

    let removed = player.clearUpNext()
    XCTAssertEqual(removed.map(\.song.id), ["c", "d"])
    XCTAssertEqual(removed.map(\.index), [2, 3])
    // The song in place and the one played before it stay.
    assertChanges(of: player, since: before, ["queue.ids": "a,b", "stored.queue": "a,b"])
    XCTAssertEqual(events.values, [.changed])
    assertEffects(since: mark, ["cache only "])

    XCTAssertTrue(player.undoRemove(removed))
    assertChanges(of: player, since: before, [:])
    XCTAssertEqual(events.values, [.changed, .changed])
  }

  func testClearWhileShufflingTakesTheRowsOutOfBothOrdersAndUndoRestoresBoth() async {
    let stored = ["a", "b", "c", "d", "e"]
    let player = await makePlayer(stored)
    player.shuffleCurrentQueue()
    player.arrangeCurrentRow(2)
    let before = world.state(of: player)
    let played = player.queue.map { $0.id ?? "" }

    let removed = player.clearUpNext()
    XCTAssertEqual(removed.map(\.song.id), Array(played[3...]))
    let kept = stored.filter(played[...2].contains).joined(separator: ",")
    assertFields(
      of: player,
      [
        "queue.ids": played[...2].joined(separator: ","), "queue.index": "2",
        "queue.shuffling": "true", "queue.stored": kept, "stored.queue": kept,
      ])

    XCTAssertTrue(player.undoRemove(removed.reversed()))
    assertChanges(of: player, since: before, [:])
  }

  func testClearTakesTheSameRowsUnderEveryRepeatMode() async {
    let player = await makePlayer(["a", "b", "c", "d"], at: 1)
    for mode in [PlaybackMode.repeatAlbum, PlaybackMode.repeatOnce] {
      player.setPlaybackMode(mode)
      let before = world.state(of: player)
      let removed = player.clearUpNext()
      assertChanges(of: player, since: before, ["queue.ids": "a,b", "stored.queue": "a,b"])
      XCTAssertTrue(player.undoRemove(removed))
      assertChanges(of: player, since: before, [:])
    }
  }

  func testUndoPutsNothingIntoAnotherQueue() async throws {
    let player = await makePlayer(["a", "b", "c", "d"], at: 1)
    let row = try XCTUnwrap(player.removeFromQueue(at: 3))
    let cleared = player.clearUpNext()
    XCTAssertEqual(cleared.map(\.song.id), ["c"])

    player.replaceQueue(rows("x", "y"), at: 0)
    let before = world.state(of: player)
    XCTAssertFalse(player.undoRemove(cleared))
    XCTAssertFalse(player.undoRemove([row]))
    assertChanges(of: player, since: before, [:])
  }

  func testClearDoesNothingWithoutSongsUpNext() async {
    let player = await makePlayer(["a", "b"], at: 1)
    let before = world.state(of: player)
    let events = events(of: player)
    let mark = world.effects.count
    XCTAssertTrue(player.clearUpNext().isEmpty)
    assertChanges(of: player, since: before, [:])
    XCTAssertEqual(events.values, [])
    assertEffects(since: mark, [])
  }

  /// Rows cleared from a shuffled queue come back in the album's order
  /// when shuffle was switched off before the Undo.
  func testUndoAfterShuffleWentOffFollowsTheStoredOrder() async {
    let player = await makePlayer(["a", "b", "c", "d", "e"], at: 0)
    player.shuffleCurrentQueue()
    let cleared = player.clearUpNext()
    XCTAssertEqual(cleared.count, 4)
    player.shuffleCurrentQueue()
    XCTAssertTrue(player.undoRemove(cleared))
    XCTAssertEqual(player.queue.map(\.id), ["a", "b", "c", "d", "e"])
  }

  /// After a Clear the queue runs out at the song's end like any other,
  /// and the rows cleared are not put into the continuation.
  func testTheSongsEndAfterAClearBuildsTheContinuation() async {
    world.keepPlaying = true
    let player = await makePlayer(["a", "b", "c"])
    player.arrangeShownAsPlaying()
    let removed = player.clearUpNext()
    XCTAssertEqual(removed.map(\.song.id), ["b", "c"])

    player.nextSong()
    assertFields(of: player, ["keep.building": "true", "queue.ids": "a"])
    await world.wait(for: "mix")
    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    assertFields(of: player, ["queue.ids": "x,y", "queue.index": "0"])

    XCTAssertFalse(player.undoRemove(removed))
    assertFields(of: player, ["queue.ids": "x,y", "stored.queue": "x,y"])
  }

  /// A build under way continues the last song, which nothing follows. Songs
  /// queued meanwhile would play instead of the mix; cleared again, the
  /// queue is the one the build began with and the mix plays.
  func testAClearDuringTheBuildLeavesItToContinueTheSong() async {
    let player = await makePlayerOnItsLastSong(withItem: false)
    player.autoPlayOrStop()
    await world.wait(for: "mix")
    let before = world.state(of: player)
    XCTAssertTrue(player.clearUpNext().isEmpty)
    assertChanges(of: player, since: before, [:])

    XCTAssertTrue(player.appendToQueue([.fixture("d")], context: "Album"))
    XCTAssertEqual(player.clearUpNext().map(\.song.id), ["d"])
    assertChanges(of: player, since: before, [:])
    world.mixes.removeFirst().resume(returning: mixed)
    await world.wait(for: "activate")
    assertFields(of: player, ["keep.building": "false", "queue.ids": "x,y", "queue.index": "0"])
  }

  /// The menu of a queue row acts on that row where it is when the action
  /// runs: Play Next moves it, Add to Queue does not queue its song again,
  /// Remove from Up Next takes it out for an Undo. A row that left the
  /// queue or plays by now is left alone.
  func testAQueueRowsMenuActsOnTheRowWhereverTheQueueMovedIt() async throws {
    let player = await makePlayer(["a", "b", "c", "d"])
    let actions = MenuActions(
      player: player, pins: PinStore(defaults: makeDefaults(), account: { nil }),
      stars: StarStore(defaults: makeDefaults(), canSend: { false }, send: { _, _ in }))
    let target = MenuTarget.queued(player.queue[2])
    XCTAssertTrue(player.moveToNext(at: 3))
    assertFields(of: player, ["queue.ids": "a,d,b,c"])

    let moved = await actions.perform(.playNext, on: target)
    XCTAssertEqual(moved, "Playing next")
    assertFields(of: player, ["queue.ids": "a,c,d,b", "stored.queue": "a,c,d,b"])
    let queuedAgain = await actions.perform(.addToQueue, on: target)
    XCTAssertNil(queuedAgain)
    assertFields(of: player, ["queue.ids": "a,c,d,b"])

    XCTAssertTrue(player.moveToNext(at: 3))
    let removed = try XCTUnwrap(actions.removeFromQueue(target))
    XCTAssertEqual([removed.song.id, "\(removed.index)"], ["c", "2"])
    assertFields(of: player, ["queue.ids": "a,b,d", "stored.queue": "a,b,d"])
    XCTAssertTrue(player.undoRemove([removed]))
    assertFields(of: player, ["queue.ids": "a,b,c,d"])

    // Undo made a row of its own; the one the menu was opened on is gone.
    let gone = await actions.perform(.playNext, on: target)
    XCTAssertNil(gone)
    XCTAssertNil(actions.removeFromQueue(target))
    let playing = MenuTarget.queued(player.queue[0])
    let current = await actions.perform(.playNext, on: playing)
    XCTAssertNil(current)
    XCTAssertNil(actions.removeFromQueue(playing))
    XCTAssertNil(actions.removeFromQueue(.song(.fixture("b"), context: "", isFromPlaylist: false)))
    assertFields(of: player, ["queue.ids": "a,b,c,d"])
  }

  // MARK: The play count

  /// Ticks of a song that plays on, one a second, through `seconds`. A tick
  /// only ever comes from an item in place.
  private func hear(_ player: Player, _ seconds: ClosedRange<Int>) {
    if player.playerItem == nil { player.arrangeIdleItem() }
    for second in seconds { player.observed(time: Double(second), isRunning: true) }
  }

  func testPlayCountsOnceAtHalf() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    let mark = world.effects.count
    hear(player, 1...99)
    assertFields(
      of: player, ["song.listened": "99.0", "song.qualified": "false", "stored.qualified": "none"])
    hear(player, 100...150)
    assertFields(
      of: player,
      [
        "item.hasPlayed": "true", "session.accepted": "b,Artist,al", "song.cacheTriggered": "true",
        "song.listened": "150.0", "song.qualified": "true", "stored.listened": "150",
        "stored.progress": "0.75", "stored.qualified": "1",
      ])
    assertEffects(
      since: mark, ["cache only c", "prefetch c", "cache c", "heard b 100.0", "submit b"])
  }

  func testSeekAheadDoesNotCount() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    hear(player, 1...10)
    hear(player, 190...199)
    assertFields(
      of: player, ["song.listened": "19.0", "song.observed": "199.0", "song.qualified": "false"])
    XCTAssertEqual(world.count(of: "submit"), 0)
  }

  func testHandedOffSongStopsCounting() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    hear(player, 1...10)
    let events = events(of: player)
    player.handOff()
    hear(player, 11...150)
    assertFields(
      of: player, ["song.handedOff": "b", "song.listened": "10.0", "song.qualified": "false"])
    XCTAssertEqual(events.values, [.synced])

    player.handOffEnded()
    hear(player, 151...160)
    assertFields(
      of: player, ["song.handedOff": "none", "song.listened": "20.0", "song.qualified": "false"])
    XCTAssertEqual(world.count(of: "submit"), 0)
  }

  func testStopLetsTheSongCountAgain() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    hear(player, 1...100)
    XCTAssertEqual(world.count(of: "submit"), 1)
    player.stop()
    hear(player, 1...100)
    XCTAssertEqual(
      world.effects.filter { $0.hasPrefix("submit") || $0.hasPrefix("heard") },
      ["heard b 100.0", "submit b", "heard b 100.0", "submit b"])
  }

  func testCarriedOverListeningDoesNotCountTwice() async {
    let player = await makePlayer(["a", "b", "c"], at: 1)
    player.carryOverListening(qualified: true, listened: 120)
    hear(player, 1...150)
    XCTAssertEqual(world.count(of: "submit"), 0)
    assertFields(of: player, ["song.listened": "270.0", "stored.qualified": "1"])

    player.carryOverListening(qualified: false, listened: 95)
    hear(player, 151...155)
    XCTAssertEqual(
      world.effects.filter { $0.hasPrefix("submit") || $0.hasPrefix("heard") },
      ["heard b 100.0", "submit b"])
  }
}

/// Whether a wait still stands, for the value and the deadline that race to
/// end it on the main queue.
private final class Wait: @unchecked Sendable {
  var isOpen = true
}

/// The values a publisher sent since this was made.
private final class Recorded<Value> {
  private(set) var values: [Value] = []
  private var subscription: AnyCancellable?

  init<P: Publisher>(_ publisher: P) where P.Output == Value, P.Failure == Never {
    subscription = publisher.sink { [weak self] in self?.values.append($0) }
  }
}

// What a test sets on the player by hand or reads of it beside its state, in
// one place so a field that moves is followed here alone.
extension PlayerViewModel {
  /// An item that was never given to the AVPlayer, so nothing loads or
  /// sounds, as the item in place.
  fileprivate func arrangeIdleItem() {
    attached = AttachedItem(item: AVPlayerItem(url: URL(fileURLWithPath: "/dev/null")))
  }

  /// The wait for the output to settle, while one is armed.
  fileprivate var armedSettle: DispatchWorkItem? { startAttempt.settleWork }

  /// The adopted start whose outcome a handoff waits for.
  fileprivate var adoptedStart: StartWatch? { startAttempt.watch }

  /// An idle item in place whose failure was already counted.
  fileprivate func arrangeItemCountedAsFailed() {
    attached = AttachedItem(
      item: AVPlayerItem(url: URL(fileURLWithPath: "/dev/null")), countedFailed: true)
  }

  fileprivate func arrangeShownAsPlaying() { isPlaying = true }

  /// The row at `index` as the song in place, without starting it.
  fileprivate func arrangeCurrentRow(_ index: Int) {
    activeQueueIdx = index
    persistActiveIndex()
  }
  fileprivate func arrangeFailedSong() { isMediaFailed = true }
  fileprivate func arrangeFailures(_ count: Int) { consecutiveFailures = count }
  fileprivate func arrangeItemFromTheSongsStart() { attached?.streamOffset = 0 }
}
