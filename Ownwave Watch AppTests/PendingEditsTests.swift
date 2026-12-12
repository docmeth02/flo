import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

@MainActor
final class PendingEditsTests: XCTestCase {
  /// Edits handed to the server, answered by the test.
  private final class FakeServer {
    var reachable = true
    var sent: [(id: String, value: Int, answer: (Result<Void, Error>) -> Void)] = []
  }

  private let key = "pending"

  private func makeEdits(
    _ server: FakeServer, defaults: UserDefaults
  ) -> (PendingEdits<Int>, settled: () -> [(String, Int, Bool)]) {
    let edits = PendingEdits<Int>(
      name: "test", key: key, defaults: defaults, canSend: { server.reachable },
      send: { @MainActor id, value in
        try await answeredByTest { server.sent.append((id, value, $0)) }
      })
    var settled: [(String, Int, Bool)] = []
    edits.onSettle = { settled.append(($0, $1, $2)) }
    return (edits, { settled })
  }

  func testPendingEditSurvivesANewInstance() async {
    let defaults = makeDefaults()
    let server = FakeServer()
    server.reachable = false
    makeEdits(server, defaults: defaults).0.set(4, id: "s1")
    XCTAssertTrue(server.sent.isEmpty)

    let (edits, _) = makeEdits(server, defaults: defaults)
    XCTAssertEqual(edits["s1"], 4)
    server.reachable = true
    edits.flush()
    await settle()
    XCTAssertEqual(server.sent.map(\.id), ["s1"])
  }

  func testSuccessSettlesAsAccepted() async {
    let defaults = makeDefaults()
    let server = FakeServer()
    let (edits, settled) = makeEdits(server, defaults: defaults)
    edits.set(5, id: "s1")
    await settle()
    server.sent[0].answer(.success(()))
    await settle()

    XCTAssertNil(edits["s1"])
    XCTAssertTrue(edits.isIdle)
    XCTAssertEqual(settled().map { "\($0.0)=\($0.1) \($0.2)" }, ["s1=5 true"])
    XCTAssertNil(makeEdits(server, defaults: defaults).0["s1"])
  }

  func testPermanentFailureDropsTheEdit() async {
    let server = FakeServer()
    let (edits, settled) = makeEdits(server, defaults: makeDefaults())
    edits.set(3, id: "gone")
    await settle()
    server.sent[0].answer(.failure(SubsonicError(code: 70, message: "not found")))
    await settle()

    XCTAssertNil(edits["gone"])
    XCTAssertEqual(settled().map { "\($0.0)=\($0.1) \($0.2)" }, ["gone=3 false"])
  }

  func testTransientFailureKeepsTheEditForTheNextFlush() async {
    let server = FakeServer()
    let (edits, settled) = makeEdits(server, defaults: makeDefaults())
    edits.set(2, id: "s1")
    await settle()
    server.sent[0].answer(.failure(URLError(.notConnectedToInternet)))
    await settle()

    XCTAssertEqual(edits["s1"], 2)
    XCTAssertTrue(settled().isEmpty)
    edits.flush()
    await settle()
    XCTAssertEqual(server.sent.count, 2)
  }

  func testEditMadeWhileInFlightIsSentAfterwards() async {
    let server = FakeServer()
    let (edits, settled) = makeEdits(server, defaults: makeDefaults())
    edits.set(1, id: "s1")
    edits.set(4, id: "s1")
    await settle()
    // The first is still under way; the second waits for it.
    XCTAssertEqual(server.sent.count, 1)

    server.sent[0].answer(.success(()))
    await settle()
    XCTAssertEqual(edits["s1"], 4)
    XCTAssertEqual(server.sent.map(\.value), [1, 4])
    XCTAssertFalse(edits.isIdle)

    server.sent[1].answer(.success(()))
    await settle()
    XCTAssertTrue(edits.isIdle)
    XCTAssertEqual(settled().map(\.1), [1, 4])
  }

  func testAnswerAfterLogoutIsDropped() async {
    let server = FakeServer()
    let (edits, settled) = makeEdits(server, defaults: makeDefaults())
    edits.set(5, id: "s1")
    edits.forgetAccount()
    await settle()
    server.sent[0].answer(.success(()))
    await settle()

    XCTAssertTrue(edits.isIdle)
    XCTAssertTrue(settled().isEmpty)
  }

  // MARK: - Whose the edits are

  private var account: String? = "server|a"

  /// Edits that ask as the app's do: the signed-in account's, which they
  /// become without an owner, and the server reachable.
  private func makeOwnedEdits(_ server: FakeServer, defaults: UserDefaults) -> PendingEdits<Int> {
    let work = PendingWork(defaults: defaults)
    return PendingEdits<Int>(
      name: "test", key: key, defaults: defaults,
      canSend: { [unowned self] in work.claim(for: self.account) && server.reachable },
      send: { @MainActor id, value in
        try await answeredByTest { server.sent.append((id, value, $0)) }
      })
  }

  func testAnEditIsItsAccountsFromTheMomentItIsMade() {
    let defaults = makeDefaults()
    let server = FakeServer()
    server.reachable = false
    let edits = makeOwnedEdits(server, defaults: defaults)
    XCTAssertNil(PendingWork(defaults: defaults).owner)
    edits.set(4, id: "s1")
    XCTAssertEqual(PendingWork(defaults: defaults).owner, "server|a")
  }

  /// Nothing is recorded while nothing waits.
  func testNoEditNoOwner() {
    let defaults = makeDefaults()
    makeOwnedEdits(FakeServer(), defaults: defaults).flush()
    XCTAssertNil(PendingWork(defaults: defaults).owner)
  }

  func testOnlyItsAccountSendsAnEdit() async {
    let defaults = makeDefaults()
    let server = FakeServer()
    server.reachable = false
    let edits = makeOwnedEdits(server, defaults: defaults)
    edits.set(4, id: "s1")
    server.reachable = true

    // Another account's sign-in drops it; until then it only waits.
    account = "server|b"
    edits.flush()
    await settle()
    XCTAssertTrue(server.sent.isEmpty)
    XCTAssertEqual(edits["s1"], 4)
    XCTAssertEqual(PendingWork(defaults: defaults).owner, "server|a")

    account = "server|a"
    edits.flush()
    await settle()
    XCTAssertEqual(server.sent.map(\.id), ["s1"])
  }

  /// Signed out, or a login that cannot be read yet.
  func testAnEditIsNeitherSentNorDroppedWhileNoAccountIsKnown() async {
    let defaults = makeDefaults()
    let server = FakeServer()
    account = nil
    let edits = makeOwnedEdits(server, defaults: defaults)
    edits.set(4, id: "s1")
    await settle()
    XCTAssertTrue(server.sent.isEmpty)
    XCTAssertEqual(edits["s1"], 4)
    XCTAssertNil(PendingWork(defaults: defaults).owner)

    account = "server|a"
    edits.flush()
    await settle()
    XCTAssertEqual(server.sent.map(\.id), ["s1"])
    XCTAssertEqual(PendingWork(defaults: defaults).owner, "server|a")
  }

  /// Edits stored by a build that recorded no owner.
  func testAnEditWithoutAnOwnerIsTheSignedInAccounts() async {
    let defaults = makeDefaults()
    defaults.set(["s1": 4], forKey: key)
    let server = FakeServer()
    let edits = makeOwnedEdits(server, defaults: defaults)
    edits.flush()
    await settle()
    XCTAssertEqual(server.sent.map(\.id), ["s1"])
    XCTAssertEqual(PendingWork(defaults: defaults).owner, "server|a")
  }
}
