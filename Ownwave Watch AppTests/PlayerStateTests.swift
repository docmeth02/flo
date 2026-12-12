import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

/// What the player says about itself and what each transition leaves of
/// its state.
final class PlayerStateTests: XCTestCase {
  private typealias Player = PlayerViewModel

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
}
