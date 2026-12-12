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
}
