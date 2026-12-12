import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

@MainActor
final class SessionTests: XCTestCase {
  /// What a logout's caller relies on: nothing of the account is left when
  /// the logout returns, and an action can count on the ones before it.
  func testLogoutActionsRunWithinTheLogoutInTheOrderRegistered() {
    let center = NotificationCenter()
    var ran: [Int] = []
    for number in 1...4 {
      SessionEvents.onLogout(in: center) { ran.append(number) }
    }
    SessionEvents.loggedOut(in: center)
    XCTAssertEqual(ran, [1, 2, 3, 4])
    SessionEvents.loggedOut(in: center)
    XCTAssertEqual(ran, [1, 2, 3, 4, 1, 2, 3, 4])
  }

  func testLoginActionsRunWithinTheLoginInTheOrderRegistered() {
    let center = NotificationCenter()
    var ran: [Int] = []
    for number in 1...4 {
      SessionEvents.onLogin(in: center) { ran.append(number) }
    }
    SessionEvents.loggedIn(in: center)
    XCTAssertEqual(ran, [1, 2, 3, 4])
  }

  func testALogoutRunsNoLoginActionAndALoginNoLogoutAction() {
    let center = NotificationCenter()
    var ran: [String] = []
    SessionEvents.onLogout(in: center) { ran.append("logout") }
    SessionEvents.onLogin(in: center) { ran.append("login") }
    SessionEvents.loggedOut(in: center)
    XCTAssertEqual(ran, ["logout"])
    SessionEvents.loggedIn(in: center)
    XCTAssertEqual(ran, ["logout", "login"])
  }

  /// An owner that went away leaves its registration behind.
  func testAnActionOfAnOwnerThatIsGoneDoesNothing() {
    final class Owner {
      var logouts = 0
    }
    let center = NotificationCenter()
    var owner: Owner? = Owner()
    weak let gone = owner
    SessionEvents.onLogout(in: center) { [weak owner] in owner?.logouts += 1 }
    SessionEvents.loggedOut(in: center)
    XCTAssertEqual(owner?.logouts, 1)
    owner = nil
    XCTAssertNil(gone)
    SessionEvents.loggedOut(in: center)
  }
}
