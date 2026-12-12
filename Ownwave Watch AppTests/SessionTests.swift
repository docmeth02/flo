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

  // MARK: - AuthService

  private struct Locked: Error {}

  private func login(_ user: String = "anna", token: String = "first") -> UserAuth {
    UserAuth(
      id: user, username: user, name: user, isAdmin: false, subsonicSalt: "salt",
      subsonicToken: "subsonic", token: token)
  }

  private func signedIn(_ user: String = "anna") -> AuthService {
    AuthService(loadAuth: { .found(login(user)) })
  }

  func testOnlyAStoredLoginThatWasFoundIsInUse() {
    XCTAssertEqual(signedIn().sessionSnapshot().ndToken, "first")
    XCTAssertEqual(signedIn().signedInUserId, "anna")
    XCTAssertEqual(AuthService(loadAuth: { .missing }).sessionSnapshot().ndToken, "")
    XCTAssertEqual(AuthService(loadAuth: { .unreadable(Locked()) }).sessionSnapshot().ndToken, "")
  }

  /// An answer to a request of the login before must not replace the token
  /// of the one after it.
  func testATokenForAnEarlierLoginIsNotAdopted() {
    let service = signedIn()
    let earlier = service.sessionSnapshot()
    service.setCreds(login("ben", token: "bens"))

    service.adoptRefreshedToken("late", from: earlier)
    XCTAssertEqual(service.sessionSnapshot().ndToken, "bens")

    service.adoptRefreshedToken("renewed", from: service.sessionSnapshot())
    XCTAssertEqual(service.sessionSnapshot().ndToken, "renewed")
    XCTAssertEqual(service.signedInUserId, "ben")
  }

  func testARenewedTokenLosesItsBearerPrefix() {
    let service = signedIn()
    service.adoptRefreshedToken(" Bearer  renewed ", from: service.sessionSnapshot())
    XCTAssertEqual(service.sessionSnapshot().ndToken, "renewed")

    service.adoptRefreshedToken(" ", from: service.sessionSnapshot())
    XCTAssertEqual(service.sessionSnapshot().ndToken, "renewed")
  }

  /// A renewal in place leaves the session what it was: requests sent with
  /// the token before still belong to it.
  func testARenewedTokenKeepsTheSession() {
    let service = signedIn()
    let before = service.sessionSnapshot()
    service.adoptRefreshedToken("renewed", from: before)
    XCTAssertTrue(service.isCurrentSession(before))

    service.setCreds(login())
    XCTAssertFalse(service.isCurrentSession(before))
  }

  func testAWaiterEndsWithTheNewTokenOrFalseOnLogoutAndAbandon() {
    let service = signedIn()
    var answers: [Bool] = []

    service.waitForRenewedSession(after: service.sessionSnapshot(), timeout: 60) {
      answers.append($0)
    }
    XCTAssertEqual(answers, [])
    service.adoptRefreshedToken("renewed", from: service.sessionSnapshot())
    XCTAssertEqual(answers, [true])

    service.waitForRenewedSession(after: service.sessionSnapshot(), timeout: 60) {
      answers.append($0)
    }
    service.abandonRenewal()
    XCTAssertEqual(answers, [true, false])
    XCTAssertEqual(service.sessionSnapshot().ndToken, "renewed")

    service.waitForRenewedSession(after: service.sessionSnapshot(), timeout: 60) {
      answers.append($0)
    }
    service.clearCreds()
    XCTAssertEqual(answers, [true, false, false])

    // Each waiter is answered once.
    service.setCreds(login())
    service.abandonRenewal()
    XCTAssertEqual(answers, [true, false, false])
  }

  func testAWaiterAfterTheSessionMovedIsAnsweredAtOnce() {
    let service = signedIn()
    var answers: [Bool] = []

    let first = service.sessionSnapshot()
    service.adoptRefreshedToken("renewed", from: first)
    service.waitForRenewedSession(after: first, timeout: 60) { answers.append($0) }
    XCTAssertEqual(answers, [true])

    let second = service.sessionSnapshot()
    service.setCreds(login(token: "renewed"))
    service.waitForRenewedSession(after: second, timeout: 60) { answers.append($0) }
    XCTAssertEqual(answers, [true, true])

    service.clearCreds()
    service.waitForRenewedSession(after: second, timeout: 60) { answers.append($0) }
    XCTAssertEqual(answers, [true, true, false])
  }

  /// What an awaiting caller compares: only a logout makes its answer
  /// nobody's. A stored login dropped for lack of a server was no session,
  /// and a renewed or replaced login is still the account that asked.
  func testTheSessionEpochMovesWithALogoutOnly() {
    let service = signedIn()
    let epoch = service.sessionEpoch

    service.adoptRefreshedToken("renewed", from: service.sessionSnapshot())
    service.setCreds(login())
    service.clearCreds()
    XCTAssertEqual(service.sessionSnapshot().ndToken, "")
    XCTAssertEqual(service.sessionEpoch, epoch)

    service.setCreds(login())
    var answers: [Bool] = []
    service.waitForRenewedSession(after: service.sessionSnapshot(), timeout: 60) {
      answers.append($0)
    }
    service.endSession()
    XCTAssertEqual(service.sessionEpoch, epoch + 1)
    XCTAssertEqual(service.sessionSnapshot().ndToken, "")
    XCTAssertNil(service.signedInUserId)
    XCTAssertEqual(answers, [false])
  }

  /// A server reads a bare "+" in a query as a space.
  func testAPlusInAUserNameReachesTheServer() {
    let credentials = signedIn("a+b c&d").sessionSnapshot().subsonicCredentials
    XCTAssertTrue(credentials.hasPrefix("?u=a%2Bb%20c%26d&t=subsonic&s=salt&"), credentials)
  }

  // MARK: - AuthViewModel

  func testAnEmptyStoredURLIsRestoredFromTheKeychain() {
    XCTAssertEqual(
      AuthViewModel.serverURLStep(defaults: "", keychain: .success("https://music.example.com")),
      .restore("https://music.example.com"))
  }

  func testAStoredURLIsCopiedToAKeychainWithoutOne() {
    let stored = "https://music.example.com"
    XCTAssertEqual(
      AuthViewModel.serverURLStep(defaults: stored, keychain: .success(nil)), .copyToKeychain)
    XCTAssertEqual(
      AuthViewModel.serverURLStep(defaults: stored, keychain: .success("")), .copyToKeychain)
    XCTAssertEqual(
      AuthViewModel.serverURLStep(
        defaults: stored, keychain: .success("https://other.example.com")),
      .keep)
  }

  /// The wipe is for credentials no server belongs to; a Keychain that
  /// cannot be read may well hold the server.
  func testTheLoginIsRemovedOnlyWithoutAnyStoredURL() {
    XCTAssertEqual(AuthViewModel.serverURLStep(defaults: "", keychain: .success(nil)), .removeLogin)
    XCTAssertEqual(AuthViewModel.serverURLStep(defaults: "", keychain: .success("")), .removeLogin)
    XCTAssertEqual(
      AuthViewModel.serverURLStep(defaults: "", keychain: .failure(Locked())), .keep)
    XCTAssertEqual(
      AuthViewModel.serverURLStep(
        defaults: "https://music.example.com", keychain: .failure(Locked())), .keep)
  }

  func testPendingWorkIsKeptForTheSameAccountAndDroppedForAnother() {
    let anna = "music.example.com|anna"
    XCTAssertFalse(AuthViewModel.dropsPendingWork(waiting: anna, signingInAs: anna))
    XCTAssertTrue(
      AuthViewModel.dropsPendingWork(waiting: anna, signingInAs: "music.example.com|ben"))
    XCTAssertTrue(AuthViewModel.dropsPendingWork(waiting: anna, signingInAs: nil))
    XCTAssertFalse(AuthViewModel.dropsPendingWork(waiting: nil, signingInAs: anna))
  }

  /// The password changed on the server: the account's plays and edits wait
  /// for its next sign-in. Any other failure keeps the session.
  func testOnlyARejectedPasswordAtTheSilentReloginLogsOutAndKeepsPendingWork() {
    XCTAssertEqual(
      AuthViewModel.afterRelogin(.invalidCredentials(message: "")), .logOutKeepingPendingWork)
    XCTAssertEqual(AuthViewModel.afterRelogin(.sessionExpired), .retryLater)
    XCTAssertEqual(AuthViewModel.afterRelogin(.server(message: "")), .retryLater)
    XCTAssertEqual(AuthViewModel.afterRelogin(.unknown), .retryLater)
  }

  func testAnExpiryWithoutASavedPasswordLogsOutAndKeepsPendingWork() {
    XCTAssertEqual(AuthViewModel.afterExpiry(savedPassword: .missing), .logOutKeepingPendingWork)
    XCTAssertEqual(AuthViewModel.afterExpiry(savedPassword: .found("secret")), .renew)
    XCTAssertEqual(AuthViewModel.afterExpiry(savedPassword: .unreadable(Locked())), .renew)
  }

  // MARK: - PendingWork

  private let anna = "music.example.com|anna"
  private let ben = "music.example.com|ben"

  private func step(
    owner: String?, account: String?, _ event: PendingWork.Event
  ) -> PendingWork.Step {
    PendingWork.step(owner: owner, account: account, event: event)
  }

  func testWorkBecomesTheSignedInAccountsWhenItIsUsedWithoutAnOwner() {
    XCTAssertEqual(step(owner: nil, account: anna, .use), .own(anna))
    XCTAssertEqual(step(owner: anna, account: anna, .use), .own(anna))
  }

  /// Signed out, or signed in with a login that cannot be read.
  func testWorkIsNeitherSentNorDroppedWhileNoAccountIsKnown() {
    for owner in [nil, anna] {
      XCTAssertEqual(step(owner: owner, account: nil, .use), .hold)
      XCTAssertEqual(step(owner: owner, account: nil, .signIn), .hold)
    }
  }

  /// Plays the sign-in cannot delete are nobody's from then on.
  func testASignInKeepsItsOwnWorkAndDropsAnotherAccounts() {
    let nobody = PendingWork.nobody
    XCTAssertEqual(step(owner: anna, account: anna, .signIn), .own(anna))
    XCTAssertEqual(
      step(owner: anna, account: ben, .signIn), .drop(then: nil, unlessCleared: nobody))
    XCTAssertEqual(
      step(owner: nobody, account: ben, .signIn), .drop(then: nil, unlessCleared: nobody))
    // Nothing is recorded for work that has no owner: the first use does.
    XCTAssertEqual(step(owner: nil, account: anna, .signIn), .hold)
  }

  /// Only a sign-in or a logout drops work: an account key that differs
  /// without one sends nothing and loses nothing.
  func testAnotherAccountsWorkWaitsForItsOwnerWhenItIsUsed() {
    XCTAssertEqual(step(owner: anna, account: ben, .use), .hold)
  }

  func testPlaysThatCouldNotBeDeletedGoAtTheNextUseAndNobodySendsThem() {
    let nobody = PendingWork.nobody
    XCTAssertEqual(step(owner: nobody, account: ben, .use), .drop(then: ben, unlessCleared: nobody))
    XCTAssertEqual(step(owner: nobody, account: nil, .use), .hold)
    XCTAssertNil(AuthService.accountKey(serverURL: "https://music.example.com", userId: ""))
  }

  func testAnExplicitLogoutDropsTheWorkAndLeavesAnOwnerOnlyWhileItsPlaysAreNotDeleted() {
    let logout = PendingWork.Event.logout(keepsWork: false)
    let nobody = PendingWork.nobody
    XCTAssertEqual(step(owner: anna, account: anna, logout), .drop(then: nil, unlessCleared: anna))
    XCTAssertEqual(step(owner: nil, account: anna, logout), .drop(then: nil, unlessCleared: anna))
    XCTAssertEqual(step(owner: anna, account: nil, logout), .drop(then: nil, unlessCleared: anna))
    XCTAssertEqual(step(owner: anna, account: ben, logout), .drop(then: nil, unlessCleared: anna))
    XCTAssertEqual(
      step(owner: nobody, account: ben, logout), .drop(then: nil, unlessCleared: nobody))
    XCTAssertEqual(step(owner: nil, account: nil, logout), .drop(then: nil, unlessCleared: nil))
  }

  func testALogoutThatKeepsTheWorkRecordsItsAccount() {
    let logout = PendingWork.Event.logout(keepsWork: true)
    let nobody = PendingWork.nobody
    XCTAssertEqual(step(owner: nil, account: anna, logout), .own(anna))
    XCTAssertEqual(step(owner: anna, account: anna, logout), .own(anna))
    XCTAssertEqual(step(owner: anna, account: ben, logout), .own(ben))
    // Nobody to keep it for.
    XCTAssertEqual(step(owner: anna, account: nil, logout), .drop(then: nil, unlessCleared: anna))
    XCTAssertEqual(step(owner: nil, account: nil, logout), .drop(then: nil, unlessCleared: nil))
    // Plays that still have to be deleted are never kept for anybody.
    XCTAssertEqual(
      step(owner: nobody, account: ben, logout), .drop(then: nil, unlessCleared: nobody))
  }

  func testSettlingRecordsTheOwnerTheStepLeaves() {
    let work = PendingWork(defaults: makeDefaults())
    var drops = 0
    func noDrop() -> Bool {
      XCTFail("dropped")
      return false
    }

    XCTAssertEqual(work.settle(.signIn, account: anna, drop: noDrop), .hold)
    XCTAssertNil(work.owner)
    XCTAssertEqual(work.settle(.use, account: nil, drop: noDrop), .hold)
    XCTAssertNil(work.owner)
    XCTAssertEqual(work.settle(.use, account: anna, drop: noDrop), .own(anna))
    XCTAssertEqual(work.owner, anna)

    // A logout's delete that could not be saved leaves the plays their
    // owner's, a sign-in's nobody's.
    work.settle(.logout(keepsWork: false), account: anna) {
      drops += 1
      return false
    }
    XCTAssertEqual(work.owner, anna)
    work.settle(.signIn, account: ben) {
      drops += 1
      return false
    }
    XCTAssertEqual(work.owner, PendingWork.nobody)
    work.settle(.use, account: ben) {
      drops += 1
      return false
    }
    XCTAssertEqual(work.owner, PendingWork.nobody)
    work.settle(.use, account: ben) {
      drops += 1
      return true
    }
    XCTAssertEqual(work.owner, ben)
    XCTAssertEqual(drops, 4)
  }

  func testAClaimTakesWorkWithoutAnOwnerAndNeverAnotherAccounts() {
    let work = PendingWork(defaults: makeDefaults())
    XCTAssertFalse(work.claim(for: nil))
    XCTAssertNil(work.owner)
    XCTAssertTrue(work.claim(for: anna))
    XCTAssertEqual(work.owner, anna)
    XCTAssertTrue(work.claim(for: anna))
    XCTAssertFalse(work.claim(for: ben))
    XCTAssertFalse(work.claim(for: nil))
    XCTAssertEqual(work.owner, anna)

    // Nor work whose plays still have to be deleted.
    work.settle(.signIn, account: ben) { false }
    XCTAssertFalse(work.claim(for: ben))
    XCTAssertEqual(work.owner, PendingWork.nobody)
  }
}
