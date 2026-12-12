import Alamofire
import Combine
import CoreData
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

@MainActor
final class ScrobbleOutboxTests: XCTestCase {
  /// A store on a memory container whose saves and fetches can be made to fail.
  private final class Store: CoreDataManager {
    var failSaves = false
    var failFetches = false

    @discardableResult
    override func saveRecord() -> Bool {
      guard failSaves else { return super.saveRecord() }
      viewContext.rollback()
      return false
    }

    override func fetchRecords<T: NSManagedObject>(
      entity: T.Type, sortDescriptors: [NSSortDescriptor]? = nil
    ) throws -> [T] {
      if failFetches { throw CocoaError(.coreData) }
      return try super.fetchRecords(entity: entity, sortDescriptors: sortDescriptors)
    }
  }

  private var store: Store!
  private var outbox: ScrobbleQueueManager!
  private var triggers: PassthroughSubject<Void, Never>!
  private var reachable = true
  private var account: String? = "server|a"
  private var work: PendingWork!
  private var receiptsURL: URL!
  private var probes = 0
  // The server's play log, its failure when set, and the windows asked of it.
  private var serverLog: [ScrobbleRow] = []
  private var lookupFailure: Error?
  private var lookups: [ClosedRange<Int64>] = []
  private var sends:
    [(songId: String, time: Date, storedRows: Int, complete: (Result<Void, Error>) -> Void)] = []

  override func setUpWithError() throws {
    store = makeMemoryStore(Store())
    // In a folder not made yet, where a test can put a file instead.
    receiptsURL = try makeTemporaryFolder()
      .appendingPathComponent("receipts").appendingPathComponent("receipts.json")
    triggers = PassthroughSubject()
    work = PendingWork(defaults: makeDefaults())
    makeOutbox()
  }

  /// A new outbox over the same store and receipts file, as after a relaunch.
  private func makeOutbox() {
    outbox = ScrobbleQueueManager(
      store: store,
      receipts: ScrobbleReceipts(fileURL: receiptsURL),
      work: work,
      accountKey: { [unowned self] in account },
      send: { @MainActor [unowned self] songId, time in
        let storedRows = self.store.countRecords(entity: ScrobbleEntity.self)
        try await answeredByTest { self.sends.append((songId, time, storedRows, $0)) }
      },
      lookup: { [unowned self] from, to in
        lookups.append(from...to)
        if let lookupFailure { throw lookupFailure }
        return serverLog.filter { (from...to).contains($0.submissionTime) }
      },
      canReachServer: { [unowned self] in reachable },
      probeServer: { [unowned self] in probes += 1 },
      flushTriggers: triggers.eraseToAnyPublisher())
  }

  override func tearDown() {
    // A retry timer still pending must find no outbox.
    outbox = nil
    store = nil
  }

  private func payload(_ songId: String, at time: Date = Date()) -> ScrobblePayload {
    let entity = NSEntityDescription.entity(forEntityName: "QueueEntity", in: store.viewContext)!
    let row = QueueEntity(entity: entity, insertInto: nil)
    row.id = songId
    return ScrobblePayload(
      nowPlaying: row, accountGeneration: outbox.accountGeneration, listenTime: time)!
  }

  /// Lets the outbox handle a send result, which it takes on the main actor.
  private func answer(_ index: Int, _ result: Result<Void, Error>) async {
    await settle { sends.count > index }
    sends[index].complete(result)
    await settle()
  }

  private var storedRows: [ScrobbleEntity] {
    store.getRecordsByEntity(entity: ScrobbleEntity.self)
  }

  func testEnqueueStoresBeforeSending() async {
    outbox.enqueue(payload("a"))
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
    XCTAssertEqual(sends[0].storedRows, 1)
  }

  func testUnreachableServerKeepsTheEntryUnsent() async {
    reachable = false
    outbox.enqueue(payload("a"))
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(storedRows.map(\.songId), ["a"])

    // A trigger while still unreachable asks for a probe instead of sending.
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(probes, 1)

    reachable = true
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
  }

  func testTheSameSongWithinTenSecondsIsQueuedOnce() {
    reachable = false
    outbox.enqueue(payload("a"))
    outbox.enqueue(payload("a"))
    outbox.enqueue(payload("b"))
    XCTAssertEqual(outbox.pendingCount, 2)
    XCTAssertEqual(Set(storedRows.compactMap(\.songId)), ["a", "b"])
  }

  func testDeliveredEntryIsDeleted() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .success(()))
    XCTAssertEqual(outbox.pendingCount, 0)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testPermanentFailureDropsTheEntry() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(SubsonicError(code: 70, message: "not found")))
    XCTAssertEqual(outbox.pendingCount, 0)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testTransientFailureKeepsTheEntryAndBacksOff() async {
    let initialDelay = outbox.retryDelay
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(URLError(.timedOut)))
    XCTAssertEqual(outbox.pendingCount, 1)
    XCTAssertEqual(storedRows.count, 1)
    XCTAssertEqual(outbox.retryDelay, initialDelay * 2)

    // The next chance sends it again; once delivered the delay starts over.
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a", "a"])
    await answer(1, .success(()))
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertEqual(outbox.retryDelay, initialDelay)
  }

  func testAcceptedEntryWhoseDeleteFailedIsNotSentAgain() async {
    outbox.enqueue(payload("a"))
    await settle()
    store.failSaves = true
    await answer(0, .success(()))
    // The failed save rolled the delete back.
    XCTAssertEqual(outbox.pendingCount, 1)

    store.failSaves = false
    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
    XCTAssertEqual(outbox.pendingCount, 0)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testAcceptedEntryIsNotResentAfterARelaunch() async {
    outbox.enqueue(payload("a"))
    await settle()
    store.failSaves = true
    await answer(0, .success(()))

    // Relaunched while deletes still fail: the receipt keeps it from the server.
    makeOutbox()
    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
    XCTAssertEqual(outbox.pendingCount, 1)

    // Once the delete saves, the receipt goes too.
    store.failSaves = false
    makeOutbox()
    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertEqual(try Data(contentsOf: receiptsURL), Data("[]".utf8))
  }

  /// A delivered row is never sent again, also not under the next account.
  func testADeliveredRowIsNotResentUnderAnotherAccount() async {
    outbox.enqueue(payload("a"))
    await settle()
    store.failSaves = true
    await answer(0, .success(()))

    store.failSaves = false
    account = "server|b"
    makeOutbox()
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
  }

  func testReceiptsWhoseRowIsGoneAreDropped() {
    let stale = ScrobbleReceipts.Receipt(row: "x-coredata://gone/ScrobbleEntity/p1")
    ScrobbleReceipts(fileURL: receiptsURL).insert(stale)
    XCTAssertTrue(ScrobbleReceipts(fileURL: receiptsURL).contains(stale))

    makeOutbox()
    XCTAssertFalse(ScrobbleReceipts(fileURL: receiptsURL).contains(stale))
  }

  func testUnsavedReceiptStillProtectsThisProcess() async throws {
    // A regular file where the receipts directory should be.
    let blocker = receiptsURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: blocker.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: blocker)
    makeOutbox()

    outbox.enqueue(payload("a"))
    await settle()
    store.failSaves = true
    await answer(0, .success(()))
    XCTAssertEqual(outbox.pendingCount, 1)

    store.failSaves = false
    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testNothingIsSentWithoutALogin() async {
    account = nil
    outbox.enqueue(payload("a"))
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(outbox.pendingCount, 1)

    account = "server|a"
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
  }

  func testPendingListensAreTheCurrentAccountsQueuedPlays() {
    reachable = false
    let first = payload("a")
    outbox.enqueue(first)
    outbox.enqueue(payload("b"))
    XCTAssertEqual(outbox.pendingListens().map(\.songId), ["a", "b"])
    XCTAssertEqual(outbox.pendingListens().first?.at, first.listenTime)

    // Logged out, or the login unreadable: no account owns them.
    account = nil
    XCTAssertTrue(outbox.pendingListens().isEmpty)

    // A logout drops the rows, and a play of the previous account stays out.
    account = "server|b"
    outbox.clearAll()
    outbox.enqueue(first)
    XCTAssertTrue(outbox.pendingListens().isEmpty)
  }

  // MARK: - Whose the rows are

  /// What `AuthViewModel` does with the rows at a sign-in and at a logout.
  private func settleWork(_ event: PendingWork.Event) {
    work.settle(event, account: account) { outbox.clearAll() }
  }

  /// A launch that could not read the rows lists none, and a sign-in of
  /// another account then has nothing to delete: the rows are not gone, so
  /// they stay nobody's until a delete has read and removed them. A play
  /// meanwhile does not join them, and they keep their receipts.
  func testRowsALaunchCouldNotReadAreNotClearedUnseen() async {
    reachable = false
    outbox.enqueue(payload("a"))
    let receipts = ScrobbleReceipts(fileURL: receiptsURL)
    let mark = ScrobbleReceipts.Receipt(
      row: storedRows[0].objectID.uriRepresentation().absoluteString)
    receipts.markUnanswered(mark)
    store.failFetches = true
    makeOutbox()
    account = "server|b"
    settleWork(.signIn)
    XCTAssertEqual(work.owner, PendingWork.nobody)

    reachable = true
    outbox.enqueue(payload("b"))
    await settle { sends.count == 1 }
    XCTAssertEqual(sends.map(\.songId), ["b"])
    store.failFetches = false
    XCTAssertEqual(storedRows.map(\.songId), ["a"])
    XCTAssertTrue(ScrobbleReceipts(fileURL: receiptsURL).isUnanswered(mark))

    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertEqual(work.owner, "server|b")
  }

  func testAPlayIsItsAccountsFromTheMomentItIsQueued() {
    reachable = false
    XCTAssertNil(work.owner)
    outbox.enqueue(payload("a"))
    XCTAssertEqual(work.owner, "server|a")
  }

  /// Nothing is recorded for an outbox without rows, however often it is
  /// asked to deliver.
  func testAnEmptyOutboxHasNoOwner() async {
    triggers.send()
    await settle()
    XCTAssertNil(work.owner)
  }

  func testAKeptPlayWaitsForItsAccountAndGoesWhenAnotherSignsIn() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true

    // The session ended and the play was kept: nobody is signed in.
    settleWork(.logout(keepsWork: true))
    account = nil
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(storedRows.map(\.songId), ["a"])
    XCTAssertEqual(work.owner, "server|a")

    account = "server|b"
    settleWork(.signIn)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertNil(work.owner)
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
  }

  func testAKeptPlayGoesOutWhenItsAccountSignsInAgain() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    settleWork(.logout(keepsWork: true))
    account = nil
    // A relaunch on the login screen.
    makeOutbox()

    account = "server|a"
    settleWork(.signIn)
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
  }

  /// A login that cannot be read yet: the play is the account's that the
  /// Keychain then shows.
  func testAPlayQueuedWhileNoAccountIsKnownIsNeitherSentNorDropped() async {
    account = nil
    outbox.enqueue(payload("a"))
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(storedRows.map(\.songId), ["a"])
    XCTAssertNil(work.owner)

    settleWork(.signIn)
    XCTAssertEqual(storedRows.map(\.songId), ["a"])
  }

  /// Rows stored by a build that recorded no owner.
  func testARowWithoutAnOwnerIsTheSignedInAccounts() async {
    let row = ScrobbleEntity(context: store.viewContext)
    row.songId = "a"
    row.listenTime = Date()
    row.queuedAt = Date()
    XCTAssertTrue(store.saveRecord())
    makeOutbox()
    XCTAssertNil(work.owner)
    XCTAssertEqual(outbox.pendingListens().map(\.songId), ["a"])

    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
    XCTAssertEqual(work.owner, "server|a")
  }

  /// The rows come back with the failed save, and they stay their
  /// account's: the next one neither sends them nor counts them as heard.
  func testALogoutWhoseClearFailedLeavesTheRowsTheirOwner() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    store.failSaves = true
    settleWork(.logout(keepsWork: false))
    XCTAssertEqual(outbox.pendingCount, 1)
    XCTAssertEqual(work.owner, "server|a")

    store.failSaves = false
    account = "server|b"
    XCTAssertTrue(outbox.pendingListens().isEmpty)
    settleWork(.signIn)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertNil(work.owner)
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
  }

  /// The same account signing in again still has its plays to deliver.
  func testRowsALogoutCouldNotClearGoOutUnderTheirOwnAccount() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    store.failSaves = true
    settleWork(.logout(keepsWork: false))
    store.failSaves = false
    account = nil
    makeOutbox()

    account = "server|a"
    settleWork(.signIn)
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
  }

  /// Only a sign-in or a logout drops rows. An account key that differs
  /// without one, as after an edited server URL, sends nothing and loses
  /// nothing, and a play counted meanwhile waits with the others.
  func testRowsOfAnotherAccountWaitForItWithoutASignIn() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    account = "server|b"
    outbox.enqueue(payload("b"))
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(Set(storedRows.compactMap(\.songId)), ["a", "b"])
    XCTAssertEqual(work.owner, "server|a")
    XCTAssertTrue(outbox.pendingListens().isEmpty)

    account = "server|a"
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
    await answer(0, .success(()))
    XCTAssertEqual(sends.map(\.songId), ["a", "b"])
  }

  /// Rows the sign-in could not delete are nobody's: never sent, and
  /// deleted at the next chance to deliver.
  func testRowsASignInCouldNotDropAreNeverSentAndGoAtTheNextFlush() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    settleWork(.logout(keepsWork: true))
    account = "server|b"
    store.failSaves = true
    settleWork(.signIn)
    XCTAssertEqual(work.owner, PendingWork.nobody)

    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(outbox.pendingCount, 1)
    XCTAssertEqual(work.owner, PendingWork.nobody)
    XCTAssertTrue(outbox.pendingListens().isEmpty)

    store.failSaves = false
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertEqual(work.owner, "server|b")
  }

  /// Their owner signing in again does not get them back either.
  func testRowsASignInCouldNotDropStayDroppedForTheirOwner() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    settleWork(.logout(keepsWork: true))
    account = "server|b"
    store.failSaves = true
    settleWork(.signIn)
    settleWork(.logout(keepsWork: false))
    XCTAssertEqual(work.owner, PendingWork.nobody)

    store.failSaves = false
    account = "server|a"
    settleWork(.signIn)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertNil(work.owner)
    triggers.send()
    await settle()
    XCTAssertTrue(sends.isEmpty)
  }

  /// A play of the account signed in never joins rows that had to go.
  func testAPlayBesideRowsThatCannotBeDroppedIsSentDirectly() async {
    reachable = false
    outbox.enqueue(payload("a"))
    reachable = true
    settleWork(.logout(keepsWork: true))
    account = "server|b"
    store.failSaves = true
    settleWork(.signIn)

    outbox.enqueue(payload("b"))
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["b"])
    XCTAssertEqual(storedRows.map(\.songId), ["a"])
    XCTAssertEqual(work.owner, PendingWork.nobody)

    // Once the store saves again the rows go, and the next play is queued.
    store.failSaves = false
    reachable = false
    outbox.enqueue(payload("c"))
    XCTAssertEqual(storedRows.map(\.songId), ["c"])
    XCTAssertEqual(work.owner, "server|b")
    XCTAssertEqual(outbox.pendingListens().map(\.songId), ["c"])
  }

  /// A play, a rating of a song and of an artist and a like, all unsent,
  /// and what is left of them.
  private func makeWork() -> (drop: () -> Bool, left: () -> [String]) {
    let ratings = RatingStore(defaults: makeDefaults(), canSend: { false }, send: { _, _ in })
    let stars = StarStore(defaults: makeDefaults(), canSend: { false }, send: { _, _ in })
    reachable = false
    outbox.enqueue(payload("a"))
    ratings.set(5, playbackID: "s1")
    ratings.setArtist(4, artistId: "ar1")
    stars.setSong(true, id: "s2")
    return (
      { AuthViewModel.dropPendingWork(outbox: self.outbox, ratings: ratings, stars: stars) },
      {
        self.storedRows.compactMap(\.songId)
          + ["s1", "ar1"].filter(ratings.isPending) + ["s2"].filter(stars.isPending)
      }
    )
  }

  /// Whatever becomes of the plays, the user's logout takes the edits.
  func testAnExplicitLogoutDropsTheEditsAlsoWhenThePlaysCannotBeDeleted() {
    let (drop, left) = makeWork()
    store.failSaves = true
    work.settle(.logout(keepsWork: false), account: account, drop: drop)
    XCTAssertEqual(left(), ["a"])
    XCTAssertEqual(work.owner, "server|a")
  }

  func testAnExplicitLogoutLeavesNoWorkAndNoOwner() {
    let (drop, left) = makeWork()
    work.settle(.logout(keepsWork: false), account: account, drop: drop)
    XCTAssertEqual(left(), [])
    XCTAssertNil(work.owner)
  }

  func testALogoutThatKeepsTheWorkKeepsPlaysAndEditsForItsAccount() {
    let (drop, left) = makeWork()
    work.settle(.logout(keepsWork: true), account: account, drop: drop)
    XCTAssertEqual(left(), ["a", "s1", "ar1", "s2"])
    XCTAssertEqual(work.owner, "server|a")

    work.settle(.signIn, account: account, drop: drop)
    XCTAssertEqual(left(), ["a", "s1", "ar1", "s2"])
    XCTAssertEqual(work.owner, "server|a")
  }

  func testAnotherAccountsSignInDropsKeptPlaysAndEdits() {
    let (drop, left) = makeWork()
    work.settle(.logout(keepsWork: true), account: account, drop: drop)
    // Nobody is signed in, and nothing goes.
    work.settle(.signIn, account: nil, drop: drop)
    XCTAssertEqual(left(), ["a", "s1", "ar1", "s2"])

    work.settle(.signIn, account: "server|b", drop: drop)
    XCTAssertEqual(left(), [])
    XCTAssertNil(work.owner)
  }

  /// A row of the server's play log for the listen.
  private func logged(_ payload: ScrobblePayload, id: Int64 = 1, offset: Int64 = 0) -> ScrobbleRow {
    ScrobbleRow(
      id: id, mediaFileId: payload.songId,
      submissionTime: Int64(payload.listenTime.timeIntervalSince1970) + offset)
  }

  /// The window the outbox asks the server's log for: the listen's second
  /// and the ones beside it.
  private func window(_ payload: ScrobblePayload) -> ClosedRange<Int64> {
    let second = Int64(payload.listenTime.timeIntervalSince1970)
    return (second - 1)...(second + 1)
  }

  private func isMarked(_ row: ScrobbleEntity) -> Bool {
    ScrobbleReceipts(fileURL: receiptsURL)
      .isUnanswered(.init(row: row.objectID.uriRepresentation().absoluteString))
  }

  /// Only the server's refusal, or a request that was never built, is safe
  /// to send again without asking the server first.
  func testFailuresThatMayHaveReachedTheServer() {
    let neverLeft: [Error] = [
      SubsonicError(code: 0, message: "failed"), AFError.invalidURL(url: "x"),
      URLError(.appTransportSecurityRequiresSecureConnection),
      AFError.sessionTaskFailed(error: URLError(.appTransportSecurityRequiresSecureConnection)),
    ]
    let unanswered: [Error] = [
      URLError(.timedOut), URLError(.networkConnectionLost), URLError(.notConnectedToInternet),
      URLError(.secureConnectionFailed), URLError(.cannotConnectToHost), URLError(.cannotFindHost),
      URLError(.dnsLookupFailed), URLError(.dataNotAllowed), URLError(.cancelled),
      URLError(.badServerResponse), AFError.explicitlyCancelled,
      AFError.sessionTaskFailed(error: URLError(.notConnectedToInternet)),
      AFError.responseValidationFailed(reason: .unacceptableStatusCode(code: 502)),
      AFError.responseSerializationFailed(reason: .inputDataNilOrZeroLength),
      CocoaError(.fileReadUnknown),
    ]
    for error in neverLeft {
      XCTAssertFalse(ScrobbleQueueManager.mayHaveArrived(error), "\(error)")
    }
    for error in unanswered {
      XCTAssertTrue(ScrobbleQueueManager.mayHaveArrived(error), "\(error)")
    }
  }

  /// The log holds a listen of the same song within a second of its time.
  func testServerLogMatchesTheListenBySongAndSecond() {
    let listen = payload("a")
    let at = listen.listenTime
    for offset: Int64 in [-1, 0, 1] {
      XCTAssertTrue(ScrobbleQueueManager.log([logged(listen, offset: offset)], holds: "a", at: at))
    }
    XCTAssertFalse(ScrobbleQueueManager.log([logged(listen, offset: 2)], holds: "a", at: at))
    XCTAssertFalse(ScrobbleQueueManager.log([logged(listen)], holds: "b", at: at))
    XCTAssertFalse(ScrobbleQueueManager.log([], holds: "a", at: at))
  }

  /// A new listen goes out without a lookup, marked on disk before it goes;
  /// its answer clears the mark.
  func testANewListenIsMarkedBeforeItsFirstSend() async throws {
    outbox.enqueue(payload("a"))
    await settle()
    XCTAssertTrue(lookups.isEmpty)
    let row = try XCTUnwrap(storedRows.first)
    XCTAssertTrue(isMarked(row))

    await answer(0, .success(()))
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertFalse(isMarked(row))
  }

  /// A listen still out when the process ended is looked up after the relaunch.
  func testAListenOutWhenTheAppEndedIsLookedUpFirst() async {
    let listen = payload("a")
    outbox.enqueue(listen)
    await settle()
    XCTAssertEqual(sends.count, 1)

    makeOutbox()
    serverLog = [logged(listen)]
    triggers.send()
    await settle()
    XCTAssertEqual(lookups, [window(listen)])
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testUnansweredListenTheServerCountedIsNotSentAgain() async {
    let initialDelay = outbox.retryDelay
    let listen = payload("a")
    outbox.enqueue(listen)
    await settle()
    await answer(0, .failure(URLError(.timedOut)))
    XCTAssertEqual(outbox.pendingCount, 1)

    serverLog = [logged(listen)]
    triggers.send()
    await settle()
    XCTAssertEqual(lookups, [window(listen)])
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertEqual(outbox.retryDelay, initialDelay)
  }

  func testUnansweredListenMissingFromTheServerIsSentOnce() async {
    let listen = payload("a")
    outbox.enqueue(listen)
    await settle()
    await answer(0, .failure(URLError(.networkConnectionLost)))

    // Another song in the same second, and this song a minute later, are
    // other listens.
    serverLog = [
      ScrobbleRow(id: 2, mediaFileId: "b", submissionTime: logged(listen).submissionTime),
      logged(listen, id: 1, offset: 60),
    ]
    triggers.send()
    await settle { sends.count == 2 }
    XCTAssertEqual(lookups.count, 1)
    XCTAssertEqual(sends.map(\.songId), ["a", "a"])
    await answer(1, .success(()))
    await settle { storedRows.isEmpty }
    XCTAssertTrue(storedRows.isEmpty)
  }

  /// A lookup without a connection leaves the listen for a later flush.
  func testALookupWithoutAConnectionKeepsTheListen() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(URLError(.timedOut)))
    let delay = outbox.retryDelay

    lookupFailure = AFError.sessionTaskFailed(error: URLError(.timedOut))
    triggers.send()
    await settle()
    XCTAssertEqual(lookups.count, 1)
    XCTAssertEqual(sends.count, 1)
    XCTAssertEqual(outbox.pendingCount, 1)
    XCTAssertEqual(outbox.retryDelay, delay * 2)
  }

  /// A cancelled lookup, as a logout that keeps the pending work leaves it,
  /// sends nothing and notes nothing; signed out, the next chance sends
  /// nothing either.
  func testACancelledLookupKeepsTheListen() async {
    for cancel: Error in [
      AFError.explicitlyCancelled, AFError.sessionTaskFailed(error: URLError(.cancelled)),
    ] {
      let song = "cancelled-\(sends.count)"
      outbox.enqueue(payload(song))
      await settle()
      await answer(sends.count - 1, .failure(URLError(.timedOut)))
      let tried = sends.count

      lookupFailure = cancel
      triggers.send()
      await settle()
      XCTAssertEqual(sends.count, tried)
      XCTAssertTrue(storedRows.contains { $0.songId == song })
      XCTAssertTrue(storedRows.allSatisfy(isMarked))
      XCTAssertFalse(
        RequestLog.shared.entries.contains {
          $0.text.contains("scrobble \(song)") && $0.text.contains("sent again")
        })

      account = nil
      let lookedUp = lookups.count
      triggers.send()
      await settle()
      XCTAssertEqual(sends.count, tried)
      XCTAssertEqual(lookups.count, lookedUp)

      account = "server|a"
      lookupFailure = nil
      serverLog = storedRows.map {
        ScrobbleRow(
          id: 1, mediaFileId: $0.songId, submissionTime: Int64($0.listenTime!.timeIntervalSince1970)
        )
      }
      triggers.send()
      await settle()
      XCTAssertTrue(storedRows.isEmpty)
    }
  }

  /// Only an HTTP answer the lookup cannot use sends the listen anyway; a
  /// failure on the way there, a TLS one included, keeps it.
  func testALookupSendsOnlyAfterAnAnswerItCannotUse() async {
    let undecodable = AFError.responseSerializationFailed(
      reason: .decodingFailed(
        error: DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "x"))))
    let cases: [(Error, sends: Bool)] = [
      (AFError.sessionTaskFailed(error: URLError(.secureConnectionFailed)), false),
      (AFError.sessionTaskFailed(error: URLError(.serverCertificateUntrusted)), false),
      (URLError(.badServerResponse), false),
      (AFError.explicitlyCancelled, false),
      (AFError.responseValidationFailed(reason: .unacceptableStatusCode(code: 500)), true),
      (undecodable, true),
    ]
    for (n, (failure, sendsAnyway)) in cases.enumerated() {
      XCTAssertEqual(ScrobbleQueueManager.lookupGotAnswer(failure), sendsAnyway, "\(failure)")
      let song = "rule-\(n)"
      outbox.enqueue(payload(song))
      await settle()
      await answer(sends.count - 1, .failure(URLError(.timedOut)))
      let tried = sends.count

      lookupFailure = failure
      triggers.send()
      await settle()
      XCTAssertEqual(sends.count, sendsAnyway ? tried + 1 : tried, "\(failure)")
      if sendsAnyway {
        XCTAssertTrue(
          RequestLog.shared.entries.contains {
            $0.text.contains("scrobble \(song) sent again, the play log could not be read")
          }, "\(failure)")
        await answer(sends.count - 1, .success(()))
      } else {
        lookupFailure = nil
        triggers.send()
        await settle()
        await answer(sends.count - 1, .success(()))
      }
      XCTAssertTrue(storedRows.isEmpty, "\(failure)")
    }
  }

  /// A log that answers unreadably does not hold the outbox: the listen goes
  /// out after all, and stays in doubt while its fate is unknown.
  func testAnUnreadableLogSendsTheListenAnyway() async {
    let listen = payload("a")
    outbox.enqueue(listen)
    await settle()
    await answer(0, .failure(URLError(.timedOut)))

    lookupFailure = AFError.responseValidationFailed(reason: .unacceptableStatusCode(code: 500))
    triggers.send()
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a", "a"])
    XCTAssertTrue(
      RequestLog.shared.entries.contains { $0.text.contains("the play log could not be read") })

    // Refused this time; the first send may still have counted.
    await answer(1, .failure(SubsonicError(code: 0, message: "failed")))
    lookupFailure = nil
    serverLog = [logged(listen)]
    triggers.send()
    await settle()
    XCTAssertEqual(lookups.count, 2)
    XCTAssertEqual(sends.count, 2)
    XCTAssertTrue(storedRows.isEmpty)
  }

  func testListenThatNeverLeftIsSentAgainWithoutALookup() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(SubsonicError(code: 0, message: "failed")))

    triggers.send()
    await settle()
    XCTAssertTrue(lookups.isEmpty)
    XCTAssertEqual(sends.map(\.songId), ["a", "a"])
  }

  /// A delivered row loses its mark only once its receipt is on disk: with
  /// the receipts file unwritable the row stays marked and is looked up after
  /// a relaunch instead of being sent blind.
  func testAMarkOutlivesAReceiptThatWasNotWritten() async throws {
    try FileManager.default.createDirectory(at: receiptsURL, withIntermediateDirectories: true)
    makeOutbox()
    let listen = payload("a")
    outbox.enqueue(listen)
    await settle()
    store.failSaves = true
    await answer(0, .success(()))
    let row = try XCTUnwrap(storedRows.first)
    XCTAssertTrue(isMarked(row))

    store.failSaves = false
    makeOutbox()
    serverLog = [logged(listen)]
    triggers.send()
    await settle()
    XCTAssertEqual(lookups, [window(listen)])
    XCTAssertEqual(sends.count, 1)
    XCTAssertTrue(storedRows.isEmpty)
  }

  /// A launch that cannot read the outbox keeps the receipts and marks of
  /// its rows, which a later launch still needs.
  func testALaunchThatCannotReadTheRowsKeepsTheirReceiptsAndMarks() async {
    reachable = false
    outbox.enqueue(payload("a"))
    let unanswered = payload("b")
    outbox.enqueue(unanswered)
    reachable = true
    triggers.send()
    await settle { !sends.isEmpty }
    // The first is delivered but its delete fails, the second goes unanswered.
    store.failSaves = true
    await answer(0, .success(()))
    store.failSaves = false
    await answer(1, .failure(URLError(.timedOut)))

    store.failFetches = true
    makeOutbox()
    store.failFetches = false
    let rows = storedRows
    XCTAssertEqual(rows.count, 2)
    let receipts = ScrobbleReceipts(fileURL: receiptsURL)
    for row in rows {
      let receipt = ScrobbleReceipts.Receipt(row: row.objectID.uriRepresentation().absoluteString)
      XCTAssertEqual(receipts.contains(receipt), row.songId == "a")
      XCTAssertEqual(receipts.isUnanswered(receipt), row.songId == "b")
    }

    // Read again, the delivered row is not sent and the other is looked up.
    makeOutbox()
    triggers.send()
    await settle { sends.count == 3 }
    XCTAssertEqual(lookups, [window(unanswered)])
    XCTAssertEqual(sends.map(\.songId), ["a", "b", "b"])
  }

  /// The receipts and the marks as build 58 wrote them: a receipt that no
  /// longer reads sends its listen again, a mark that does not sends one the
  /// server may hold without looking for it.
  func testReceiptsAndMarksOfBuild58StillRead() throws {
    let folder = receiptsURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"[{"row":"x-coredata:\/\/S\/ScrobbleEntity\/p1"}]"#.utf8).write(to: receiptsURL)
    try Data(#"["x-coredata:\/\/S\/ScrobbleEntity\/p2"]"#.utf8)
      .write(to: folder.appendingPathComponent("scrobble-unanswered.json"))

    let receipts = ScrobbleReceipts(fileURL: receiptsURL)
    let delivered = ScrobbleReceipts.Receipt(row: "x-coredata://S/ScrobbleEntity/p1")
    let inDoubt = ScrobbleReceipts.Receipt(row: "x-coredata://S/ScrobbleEntity/p2")
    XCTAssertTrue(receipts.contains(delivered))
    XCTAssertFalse(receipts.isUnanswered(delivered))
    XCTAssertTrue(receipts.isUnanswered(inDoubt))
    XCTAssertFalse(receipts.contains(inDoubt))
  }

  func testPermanentFailureDropsAnUnansweredListen() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(URLError(.timedOut)))
    triggers.send()
    await settle()
    await answer(1, .failure(SubsonicError(code: 70, message: "not found")))
    XCTAssertTrue(storedRows.isEmpty)
    let unanswered = receiptsURL.deletingLastPathComponent()
      .appendingPathComponent("scrobble-unanswered.json")
    XCTAssertEqual(try Data(contentsOf: unanswered), Data("[]".utf8))
  }

  /// The enqueue's dedupe keeps two rows of one song more than ten seconds
  /// apart, so the lookup's three-second window never holds both: each row
  /// is matched by its own server row only.
  func testListensOfOneSongElevenSecondsApartAreLookedUpApart() async {
    let first = Date(timeIntervalSince1970: 1_790_000_000.4)
    for counted in [0.0, 11] {
      sends = []
      lookups = []
      reachable = false
      outbox.enqueue(payload("a", at: first))
      outbox.enqueue(payload("a", at: first.addingTimeInterval(2)))
      outbox.enqueue(payload("a", at: first.addingTimeInterval(11)))
      XCTAssertEqual(outbox.pendingCount, 2)

      // Both went out and the app ended before either answer.
      let receipts = ScrobbleReceipts(fileURL: receiptsURL)
      for row in storedRows {
        receipts.markUnanswered(.init(row: row.objectID.uriRepresentation().absoluteString))
      }
      serverLog = [
        ScrobbleRow(id: 1, mediaFileId: "a", submissionTime: 1_790_000_000 + Int64(counted))
      ]
      makeOutbox()
      reachable = true
      triggers.send()
      await settle()
      await settle()
      XCTAssertEqual(lookups.first, 1_789_999_999...1_790_000_001)
      XCTAssertEqual(sends.count, 1)
      if !sends.isEmpty { await answer(0, .success(())) }
      await settle()
      XCTAssertEqual(lookups, [1_789_999_999...1_790_000_001, 1_790_000_010...1_790_000_012])
      // The listen the server did not count, and only that one, went again.
      XCTAssertEqual(
        sends.map { Int64($0.time.timeIntervalSince1970) },
        [counted == 0 ? 1_790_000_011 : 1_790_000_000])
      XCTAssertTrue(storedRows.isEmpty)
    }
  }

  func testAListenQueuedDuringASendGoesOutAfterIt() async {
    outbox.enqueue(payload("a"))
    await settle()
    outbox.enqueue(payload("b"))
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])

    await answer(0, .success(()))
    XCTAssertEqual(sends.map(\.songId), ["a", "b"])
  }

  /// A logout while a listen is out leaves its answer nothing to touch.
  func testALogoutDuringASendLeavesNoReceipt() async {
    outbox.enqueue(payload("a"))
    await settle()
    outbox.clearAll()
    await answer(0, .success(()))
    XCTAssertTrue(storedRows.isEmpty)
    XCTAssertFalse(FileManager.default.fileExists(atPath: receiptsURL.path))

    // The flush ended with it, so the next play goes out.
    outbox.enqueue(payload("b"))
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a", "b"])
  }

  func testAPlayTheStoreCannotKeepIsSentOnceDirectly() async {
    store.failSaves = true
    outbox.enqueue(payload("a"))
    await settle()
    XCTAssertEqual(sends.map(\.songId), ["a"])
    XCTAssertEqual(outbox.pendingCount, 0)

    await answer(0, .failure(URLError(.timedOut)))
    triggers.send()
    await settle()
    XCTAssertEqual(sends.count, 1)
  }

  func testRetryDelayStopsAtThirtyMinutes() async {
    outbox.enqueue(payload("a"))
    await settle()
    await answer(0, .failure(URLError(.notConnectedToInternet)))
    for attempt in 1..<8 {
      triggers.send()
      await settle()
      await answer(attempt, .failure(URLError(.notConnectedToInternet)))
    }
    XCTAssertEqual(outbox.retryDelay, 30 * 60)
  }
}
