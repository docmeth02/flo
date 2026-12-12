import CoreData
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

/// The engine's small pure rules: history folding, skip weights, account
/// keys, error and status parsing, and the diagnostics lines.
@MainActor
final class EngineRulesTests: XCTestCase {
  /// Two plays a half-life apart weigh 1.5 at the later one, in either order.
  func testHistoryFoldDecaysOlderPlays() throws {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let later = start.addingTimeInterval(ListeningHistoryStore.halfLife)

    for times in [[start, later], [later, start]] {
      let context = CoreDataManager.inMemoryContainer().viewContext
      ListeningHistoryStore.apply(
        times.map { ListeningHistoryStore.Fold(kind: .song, key: "s1", time: $0, weight: 1) },
        key: "acc", generation: 1, in: context)
      let rows = try context.fetch(NSFetchRequest<AffinityEntity>(entityName: "AffinityEntity"))
      let row = try XCTUnwrap(rows.first)
      XCTAssertEqual(rows.count, 1)
      XCTAssertEqual(row.weight, 1.5, accuracy: 1e-9)
      XCTAssertEqual(row.referenceTime, later)
      XCTAssertEqual(row.lastPlayAt, later)
      XCTAssertEqual(row.plays, 2)
    }
  }

  /// Only a new play of an unknown song heard since the last library sync
  /// asks for another one.
  func testImportSyncsTheLibraryForSongsHeardSinceItsLastSync() {
    let index = SmartPlaybackService.LibraryIndex(songs: [:])
    let syncedAt = Date(timeIntervalSince1970: 1_790_000_000)
    func holds(id: Int64, heardAfter seconds: Int64, syncedAt: Date? = syncedAt) -> Bool {
      ListeningHistoryStore.holdsUnsyncedSong(
        [ScrobbleRow(id: id, mediaFileId: "new", submissionTime: 1_790_000_000 + seconds)],
        above: 10, index: index, syncedAt: syncedAt)
    }
    XCTAssertTrue(holds(id: 11, heardAfter: 60))
    XCTAssertTrue(holds(id: 11, heardAfter: -60, syncedAt: nil))
    // Heard before the sync, so the song is gone from the server.
    XCTAssertFalse(holds(id: 11, heardAfter: -60))
    // Mirrored by an earlier run.
    XCTAssertFalse(holds(id: 10, heardAfter: 60))
  }

  /// An early skip of a song the app picked weighs most, one the user picked least.
  func testSkipWeights() {
    let early = PlaybackJournal.earlySkipSeconds
    XCTAssertEqual(PlaybackJournal.skipWeight(origin: "smartShuffle", listened: early), 1.5)
    XCTAssertEqual(PlaybackJournal.skipWeight(origin: "keepPlaying", listened: early + 1), 1)
    XCTAssertEqual(PlaybackJournal.skipWeight(origin: "album", listened: 0), 0.75)
    XCTAssertEqual(PlaybackJournal.skipWeight(origin: nil, listened: 0), 0.75)
  }

  func testAccountKeyIgnoresCaseAndTrailingSlashes() {
    XCTAssertEqual(
      AuthService.accountKey(serverURL: "https://Music.Example.com:4533/navidrome/", userId: "u1"),
      "music.example.com:4533/navidrome|u1")
    XCTAssertEqual(
      AuthService.accountKey(serverURL: "https://music.lan", userId: "u1"), "music.lan|u1")
    XCTAssertNil(AuthService.accountKey(serverURL: "https://music.lan", userId: nil))
    XCTAssertNil(AuthService.accountKey(serverURL: "", userId: "u1"))
  }

  func testServerAccountSplitsAuthorityAndPath() {
    let url = "https://anna:secret@Music.lan:4533/navidrome?x=1"
    XCTAssertEqual(ServerAccount.authority(of: url), "Music.lan:4533")
    XCTAssertEqual(ServerAccount.path(of: url), "/navidrome")
    XCTAssertEqual(ServerAccount.authority(of: "https://music.lan"), "music.lan")
    XCTAssertEqual(ServerAccount.path(of: "https://music.lan/"), "")
    // An address that does not parse stays whole, without a path.
    XCTAssertEqual(ServerAccount.authority(of: "music lan"), "music lan")
    XCTAssertEqual(ServerAccount.path(of: "music lan"), "")
  }

  func testStorageBarWidths() {
    // Shares of the parts shown, here downloads and free without the cache.
    XCTAssertEqual(
      StorageUsage.barWidths([300, 700], in: 102, gap: 2, minimum: 5), [30, 70])
    // A small part keeps the minimum; the widest gives up that room.
    let widths = StorageUsage.barWidths([1, 999], in: 102, gap: 2, minimum: 5)
    XCTAssertEqual(widths[0], 5)
    XCTAssertEqual(widths.reduce(0, +), 100, accuracy: 1e-9)
    // Nothing known yet, or no room: no widths below zero.
    XCTAssertEqual(StorageUsage.barWidths([0, 0], in: 100, gap: 2, minimum: 5), [0, 0])
    XCTAssertEqual(StorageUsage.barWidths([1, 2], in: 0, gap: 2, minimum: 5), [0, 0])
    XCTAssertEqual(StorageUsage.barWidths([], in: 100, gap: 2, minimum: 5), [])
    XCTAssertTrue(
      StorageUsage.barWidths([1, 1, 1], in: 8, gap: 2, minimum: 5).allSatisfy { $0 >= 0 })
  }

  /// The platform's free space: the watch's file system figure, the phone's
  /// important-usage capacity; known and never negative on both.
  func testFreeBytes() {
    XCTAssertGreaterThan(AppPlatform.freeBytes(), 0)
  }

  /// Only a rejected login reads as a wrong password.
  func testLoginErrors() {
    let rejected = AuthError.invalidCredentials(message: "Invalid Username or Password")
    XCTAssertTrue(rejected.isCredentialError)
    XCTAssertEqual(rejected.loginMessage, "Wrong username or password.")
    let offline = AuthError.server(message: "The Internet connection appears to be offline.")
    XCTAssertFalse(offline.isCredentialError)
    XCTAssertEqual(offline.loginMessage, "The Internet connection appears to be offline.")
    XCTAssertFalse(AuthError.sessionExpired.isCredentialError)
    XCTAssertFalse(AuthError.unknown.isCredentialError)
  }

  func testServerURLLosesWhitespaceAndTrailingSlashes() {
    XCTAssertEqual(
      UserDefaultsManager.baseURL(" https://music.lan/nd// \n"), "https://music.lan/nd")
    XCTAssertEqual(UserDefaultsManager.baseURL(""), "")
  }

  /// A dropped connection counts, also wrapped by AVFoundation; a server
  /// answer does not.
  func testConnectionErrors() {
    XCTAssertTrue(ConnectivityMonitor.isConnectionError(URLError(.timedOut)))
    XCTAssertTrue(ConnectivityMonitor.isConnectionError(URLError(.networkConnectionLost)))
    let wrapped = NSError(
      domain: "AVFoundationErrorDomain", code: -11800,
      userInfo: [NSUnderlyingErrorKey: URLError(.notConnectedToInternet) as NSError])
    XCTAssertTrue(ConnectivityMonitor.isConnectionError(wrapped))
    XCTAssertFalse(ConnectivityMonitor.isConnectionError(URLError(.badServerResponse)))
    XCTAssertFalse(ConnectivityMonitor.isConnectionError(nil))
  }

  /// An async call's answer or error, kept for code that handles both.
  func testResultOfAnAsyncCall() async throws {
    func answer(failing: Bool) async throws -> Int {
      if failing { throw URLError(.timedOut) }
      return 1
    }
    let answered = await Result { try await answer(failing: false) }
    XCTAssertEqual(try answered.get(), 1)
    guard case .failure(let error) = await Result(catching: { try await answer(failing: true) })
    else { return XCTFail("no failure") }
    XCTAssertEqual((error as? URLError)?.code, .timedOut)
  }

  func testExplicitStatusReadsEveryServerSpelling() {
    for raw in ["e", "Explicit", " 1 ", "4"] {
      XCTAssertEqual(ExplicitStatus(from: raw), .explicit, raw)
    }
    for raw in ["c", "CLEAN", "2"] {
      XCTAssertEqual(ExplicitStatus(from: raw), .clean, raw)
    }
    XCTAssertEqual(ExplicitStatus(from: nil), .unknown)
    XCTAssertEqual(ExplicitStatus(from: "0"), .unknown)
  }

  func testStationShowsItsHost() {
    XCTAssertEqual(
      Radio.displayHost(from: "https://radio.example.com:8000/live"), "radio.example.com")
    XCTAssertEqual(Radio.displayHost(from: "stream"), "stream")
  }

  /// Subsonic calls are named by method, never with their query, which holds
  /// the credentials.
  func testRequestLogNamesRequestsWithoutQueries() {
    func describe(_ url: String, method: String = "GET") -> String {
      var request = URLRequest(url: URL(string: url)!)
      request.httpMethod = method
      return RequestLog.Monitor.describe(request)
    }
    XCTAssertEqual(describe("https://music.lan/rest/getStarred2.view?u=a&t=b"), "rest getStarred2")
    XCTAssertEqual(describe("https://music.lan/rest/ping?u=a"), "rest ping")
    XCTAssertEqual(
      describe("https://music.lan/api/album?_start=0", method: "POST"), "POST /api/album")
    XCTAssertEqual(RequestLog.Monitor.describe(nil), "?")
  }

  func testDiagnosticsRequestDetails() {
    let ok = RequestLog.Entry(
      startedAt: 12.34, text: "rest ping", status: 200, error: nil, duration: 0.42,
      bytes: 0, retries: 0)
    XCTAssertEqual(DiagnosticsReport.details(of: ok), "200 · 0.4 s · +12.3 s")
    let failed = RequestLog.Entry(
      startedAt: 1, text: "GET /api/song", status: 500, error: "Server error", duration: nil,
      bytes: 0, retries: 1)
    XCTAssertEqual(DiagnosticsReport.details(of: failed), "Server error · retry 1 · +1.0 s")
  }

  // MARK: - History import

  private let importNow = Date(timeIntervalSince1970: 1_790_000_000)

  private var historyIndex: SmartPlaybackService.LibraryIndex {
    var song = Song.fixture("s1")
    song.genres = ["Metal", "J-Pop"]
    return SmartPlaybackService.LibraryIndex(songs: [song.playbackID: .init(song)])
  }

  /// A store on a file of its own, removed when the test ends: the first
  /// page of a generation batch-deletes, which a memory store cannot.
  private func historyStore() throws -> NSPersistentContainer {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    let container = NSPersistentContainer(name: "flo", managedObjectModel: CoreDataManager.model)
    let description = NSPersistentStoreDescription(url: folder.appendingPathComponent("flo.sqlite"))
    description.shouldAddStoreAsynchronously = false
    container.persistentStoreDescriptions = [description]
    var loadError: Error?
    container.loadPersistentStores { _, error in loadError = error }
    if let loadError { throw loadError }
    return container
  }

  /// Runs `work` on a fresh background context, as the import does.
  private func onStore<T>(
    _ container: NSPersistentContainer, _ work: (NSManagedObjectContext) throws -> T
  ) rethrows -> T {
    let context = container.newBackgroundContext()
    return try context.performAndWait { try work(context) }
  }

  /// Plays of `song` with these server ids, newest first, a minute apart.
  private func plays(_ ids: ClosedRange<Int64>, song: String = "s1") -> [ScrobbleRow] {
    ids.reversed().map {
      ScrobbleRow(
        id: $0, mediaFileId: song,
        submissionTime: Int64(importNow.timeIntervalSince1970) - 86400 + $0 * 60)
    }
  }

  private func progress(
    _ container: NSPersistentContainer, reset: Bool = false
  ) -> ListeningHistoryStore.Progress {
    onStore(container) { ListeningHistoryStore.loadProgress(for: "k", reset: reset, in: $0) }
  }

  private func commit(
    _ rows: [ScrobbleRow], start: Int = 0, done: Bool, newestSeen: Int64? = nil,
    after progress: ListeningHistoryStore.Progress, now: Date? = nil,
    in container: NSPersistentContainer
  ) -> ListeningHistoryStore.PageResult? {
    let index = historyIndex
    return onStore(container) {
      ListeningHistoryStore.commit(
        rows, total: nil, start: start, done: done, newestSeen: newestSeen ?? rows.first?.id ?? 0,
        key: "k", progress: progress, index: index, now: now ?? importNow, in: $0)
    }
  }

  private func count(
    _ entity: String, where predicate: NSPredicate? = nil, in container: NSPersistentContainer
  ) throws -> Int {
    let request = NSFetchRequest<NSFetchRequestResult>(entityName: entity)
    request.predicate = predicate
    return try onStore(container) { try $0.count(for: request) }
  }

  private func weights(
    _ kind: AffinitySnapshot.Kind, in container: NSPersistentContainer
  ) -> [String: Double] {
    onStore(container) { context in
      let request = NSFetchRequest<AffinityEntity>(entityName: "AffinityEntity")
      request.predicate = NSPredicate(format: "kind == %d", kind.rawValue)
      let rows = (try? context.fetch(request)) ?? []
      return Dictionary(rows.map { ($0.key ?? "", $0.weight) }) { first, _ in first }
    }
  }

  private func songAffinity(in container: NSPersistentContainer) -> (plays: Int64, last: Date?)? {
    onStore(container) { context in
      let request = NSFetchRequest<AffinityEntity>(entityName: "AffinityEntity")
      request.predicate = NSPredicate(format: "kind == %d AND key == %@", 4, "s1")
      return (try? context.fetch(request))?.first.map { ($0.plays, $0.lastPlayAt) }
    }
  }

  /// Pages overlap when a bootstrap goes on: rows read twice fold once.
  func testHistoryPageReadTwiceIsMirroredOnce() throws {
    let store = try historyStore()
    let first = try XCTUnwrap(
      commit(plays(51...100), done: false, after: progress(store), in: store))
    XCTAssertEqual(first.inserted, 50)
    XCTAssertEqual(songAffinity(in: store)?.plays, 50)

    let again = try XCTUnwrap(
      commit(plays(41...100), start: 0, done: false, after: first.progress, in: store))
    XCTAssertEqual(again.inserted, 10)
    XCTAssertEqual(try count("PlayEntity", in: store), 60)
    XCTAssertEqual(songAffinity(in: store)?.plays, 60)
  }

  /// A bootstrap goes on where it stopped and ends at the newest mirrored id.
  func testHistoryBootstrapResumesAndEnds() throws {
    let store = try historyStore()
    let first = try XCTUnwrap(
      commit(plays(51...100), done: false, after: progress(store), in: store))
    XCTAssertFalse(first.progress.bootstrapComplete)
    XCTAssertEqual(first.progress.bootstrapNextStart, 50)
    XCTAssertEqual(progress(store).bootstrapNextStart, 50)

    let last = try XCTUnwrap(
      commit(plays(1...50), start: 50, done: true, after: first.progress, in: store))
    XCTAssertTrue(last.progress.bootstrapComplete)
    XCTAssertEqual(last.progress.bootstrapNextStart, 0)
    XCTAssertEqual(last.progress.watermarkId, 100)
    XCTAssertEqual(last.state.lastImportAt, importNow)
  }

  /// An incremental run moves the watermark only once it covered every new id.
  func testHistoryWatermarkMovesOnlyWhenARunIsDone() throws {
    let store = try historyStore()
    let bootstrap = try XCTUnwrap(
      commit(plays(1...10), done: true, after: progress(store), in: store))
    XCTAssertEqual(bootstrap.progress.watermarkId, 10)

    let later = importNow.addingTimeInterval(3600)
    let partial = try XCTUnwrap(
      commit(plays(21...30), done: false, after: bootstrap.progress, now: later, in: store))
    XCTAssertEqual(partial.progress.watermarkId, 10)
    XCTAssertEqual(partial.state.lastImportAt, importNow)

    let done = try XCTUnwrap(
      commit(
        plays(11...20), start: 10, done: true, newestSeen: 30, after: partial.progress, now: later,
        in: store))
    XCTAssertEqual(done.progress.watermarkId, 30)
    XCTAssertEqual(done.state.lastImportAt, later)
  }

  /// A rebuild or a logout starts another generation; a page of the old one
  /// writes nothing.
  func testHistoryPageOfAReplacedGenerationIsDropped() throws {
    let store = try historyStore()
    let started = progress(store)
    let first = try XCTUnwrap(commit(plays(51...100), done: false, after: started, in: store))
    let rebuilt = progress(store, reset: true)
    XCTAssertNotEqual(rebuilt.generation, started.generation)

    XCTAssertNil(commit(plays(1...50), start: 50, done: true, after: first.progress, in: store))
    XCTAssertEqual(try count("PlayEntity", in: store), 50)
  }

  /// A rebuild starts another generation, whose first page replaces what
  /// the one before mirrored and folded; its later pages add to it.
  func testANewGenerationsFirstPageReplacesTheMirror() throws {
    let store = try historyStore()
    let old = try XCTUnwrap(commit(plays(1...50), done: true, after: progress(store), in: store))
    XCTAssertEqual(songAffinity(in: store)?.plays, 50)

    let rebuilt = progress(store, reset: true)
    let first = try XCTUnwrap(commit(plays(41...50), done: false, after: rebuilt, in: store))
    XCTAssertEqual(first.inserted, 10)
    XCTAssertEqual(try count("PlayEntity", in: store), 10)
    XCTAssertEqual(songAffinity(in: store)?.plays, 10)
    let ofTheOld = NSPredicate(format: "generation == %d", old.progress.generation)
    XCTAssertEqual(try count("AffinityEntity", where: ofTheOld, in: store), 0)

    let next = try XCTUnwrap(
      commit(plays(31...40), start: 10, done: false, after: first.progress, in: store))
    XCTAssertEqual(next.inserted, 10)
    XCTAssertEqual(try count("PlayEntity", in: store), 20)
    XCTAssertEqual(songAffinity(in: store)?.plays, 20)
  }

  /// A play counts once for its song and is shared out among the song's
  /// genres.
  func testAPlayIsSplitOverTheSongsGenres() throws {
    let store = try historyStore()
    XCTAssertNotNil(commit(plays(1...1), done: true, after: progress(store), in: store))
    XCTAssertEqual(weights(.song, in: store), ["s1": 1])
    XCTAssertEqual(weights(.genre, in: store), ["Metal": 0.5, "J-Pop": 0.5])
  }

  /// A play of a song the library lacks is mirrored but folds nothing; one
  /// stamped in the future counts as played now.
  func testHistoryUnknownSongsAndFuturePlays() throws {
    let store = try historyStore()
    let rows = [
      ScrobbleRow(
        id: 2, mediaFileId: "s1", submissionTime: Int64(importNow.timeIntervalSince1970) + 3600),
      ScrobbleRow(id: 1, mediaFileId: "gone", submissionTime: 1_789_000_000),
    ]
    let result = try XCTUnwrap(commit(rows, done: true, after: progress(store), in: store))
    XCTAssertEqual(result.inserted, 2)
    XCTAssertEqual(result.matched, 1)
    XCTAssertEqual(result.state.unmatchedCount, 1)
    XCTAssertEqual(try count("PlayEntity", in: store), 2)
    XCTAssertEqual(
      try count("AffinityEntity", where: NSPredicate(format: "key == %@", "gone"), in: store), 0)
    XCTAssertEqual(songAffinity(in: store)?.plays, 1)
    XCTAssertEqual(songAffinity(in: store)?.last, importNow)
  }

  // MARK: - Journal

  /// A journal of one account on a memory store of its own.
  private func makeJournal() -> (journal: PlaybackJournal, store: CoreDataManager) {
    let store = CoreDataManager()
    store.persistentContainer = CoreDataManager.inMemoryContainer()
    return (PlaybackJournal(store: store, accountKey: { "k" }), store)
  }

  private func queued(_ id: String, in store: CoreDataManager) -> QueueEntity {
    let entity = NSEntityDescription.entity(forEntityName: "QueueEntity", in: store.viewContext)!
    let row = QueueEntity(entity: entity, insertInto: nil)
    row.id = id
    row.albumId = "al-\(id)"
    return row
  }

  /// A skip taken back still rests the song but weighs nothing, is listed
  /// nowhere and never reads as a play; Undo brings it back as it was.
  func testForgivenSkipOnlyRestsTheSong() async {
    let (journal, store) = makeJournal()
    journal.recordSkip(queued("s", in: store), origin: .smartShuffle, listenedSeconds: 2)

    let forgiven = journal.forgetSkips(songId: "s")
    XCTAssertEqual(forgiven.count, 1)
    var snapshot = await journal.snapshot()
    XCTAssertNotNil(snapshot.lastHeardAt["s"])
    XCTAssertNil(snapshot.playedAt["s"])
    XCTAssertNil(snapshot.skips["s"])
    var skipped = await journal.recentSkips()
    XCTAssertTrue(skipped.isEmpty)
    XCTAssertTrue(journal.forgetSkips(songId: "s").isEmpty)

    journal.restoreSkips(forgiven)
    snapshot = await journal.snapshot()
    XCTAssertEqual(snapshot.skips["s"]?.map(\.weight), [1.5])
    XCTAssertNil(snapshot.playedAt["s"])
    skipped = await journal.recentSkips()
    XCTAssertEqual(skipped.map(\.songId), ["s"])
  }

  /// A heard or skipped song rests as long as the longest cooldown a mix
  /// gives; Recently Played looks back 48 hours.
  func testJournalWindows() async throws {
    let (journal, store) = makeJournal()
    for id in ["recent", "days", "old"] {
      journal.recordHeard(queued(id, in: store), origin: .album, listenedSeconds: 200)
    }
    journal.recordSkip(queued("skipped", in: store), origin: .album, listenedSeconds: 2)
    let now = Date()
    let ages: [String: TimeInterval] = ["days": 5 * 86400, "skipped": 5 * 86400, "old": 8 * 86400]
    for row in try store.viewContext.fetch(
      NSFetchRequest<HistoryEntity>(entityName: "HistoryEntity"))
    {
      if let age = ages[row.songId ?? ""] { row.timestamp = now.addingTimeInterval(-age) }
    }
    XCTAssertTrue(store.saveRecord())

    let snapshot = await journal.snapshot()
    XCTAssertEqual(PlaybackJournal.heardWindow, 168 * 3600)
    XCTAssertEqual(Set(snapshot.lastHeardAt.keys), ["recent", "days", "skipped"])
    XCTAssertEqual(Set(snapshot.lastPlayedAt.keys), ["recent", "days"])
    XCTAssertEqual(Set(snapshot.playedAt.keys), ["recent"])
    XCTAssertEqual(Set(snapshot.skips.keys), ["skipped"])
  }

  /// Taste lists the songs skipped in the last 14 days, each once with the
  /// number of its skips, the latest skip first.
  func testRecentSkipsCountPerSongWithinTwoWeeks() async throws {
    let (journal, store) = makeJournal()
    for id in ["twice", "twice", "once", "old"] {
      journal.recordSkip(queued(id, in: store), origin: .album, listenedSeconds: 2)
    }
    let now = Date()
    var daysAgo: [String: [Double]] = ["twice": [13, 2], "once": [5], "old": [15]]
    for row in try store.viewContext.fetch(
      NSFetchRequest<HistoryEntity>(entityName: "HistoryEntity"))
    {
      if let days = daysAgo[row.songId ?? ""]?.popLast() {
        row.timestamp = now.addingTimeInterval(-days * 86400)
      }
    }
    XCTAssertTrue(store.saveRecord())

    let skipped = await journal.recentSkips()
    XCTAssertEqual(skipped.map(\.songId), ["twice", "once"])
    XCTAssertEqual(skipped.map(\.count), [2, 1])
    XCTAssertEqual(skipped.map(\.albumId), ["al-twice", "al-once"])
    let latest = try XCTUnwrap(skipped.first?.latest)
    XCTAssertEqual(now.timeIntervalSince(latest), 2 * 86400, accuracy: 1)
  }

  // MARK: - Timeout

  /// Offline Play Something waits this way for the server's first verdict:
  /// nothing at the limit, while the work goes on to its own end.
  func testALimitThatPassesGivesNilAndLeavesTheWorkRunning() async {
    let (gate, open) = AsyncStream<Void>.makeStream()
    let finished = expectation(description: "the work ends on its own")
    let result = await withTimeout(.milliseconds(20)) {
      for await _ in gate { break }
      if !Task.isCancelled { finished.fulfill() }
      return true
    }
    XCTAssertNil(result)
    open.yield()
    await fulfillment(of: [finished], timeout: 5)
  }

  func testAnAnswerBeforeTheLimitIsReturned() async {
    let result = await withTimeout(.seconds(5)) { 2 }
    XCTAssertEqual(result, 2)
  }
}
