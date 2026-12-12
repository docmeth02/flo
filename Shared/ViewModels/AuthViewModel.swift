//
//  AuthViewModel.swift
//  Ownwave
//

import Foundation

@MainActor class AuthViewModel: ObservableObject {
  @Published var serverUrl: String = ""
  @Published var username: String = ""
  @Published var password: String = ""

  /// Why the last sign-in failed; nil while one runs and after success.
  @Published var loginError: AuthError?

  @Published var isSubmitting: Bool = false
  @Published var isLoggedIn: Bool = false

  /// Every field is filled and no sign-in runs.
  var canSubmit: Bool {
    !serverUrl.isEmpty && !username.isEmpty && !password.isEmpty && !isSubmitting
  }

  // Bumped by every interactive login and logout; a background re-login only
  // persists its result while the generation is unchanged.
  private var sessionGeneration: Int = 0
  private var isReauthenticating = false
  // Set while the session could not be renewed for lack of a connection, so
  // the next time the network comes back triggers another attempt.
  private var needsReauthentication = false
  // Set while the stored login could not be read: the app stays logged in
  // without credentials and reads it again on every return to the app.
  private var storedLoginUnreadable = false

  init() {
    // All three are posted on the main thread, so each runs within its post.
    let center = NotificationCenter.default
    center.addObserver(forName: .sessionExpired, object: nil, queue: .main) { [weak self] in
      let session = $0.object as? AuthSessionSnapshot
      MainActor.assumeIsolated { self?.handleSessionExpired(session) }
    }
    center.addObserver(forName: .networkBecameOnline, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.handleNetworkBecameOnline() }
    }
    center.addObserver(forName: AppPlatform.didBecomeActive, object: nil, queue: .main) {
      [weak self] _ in
      MainActor.assumeIsolated { self?.handleDidBecomeActive() }
    }

    // AuthService read the stored login when it was created.
    adopt(AuthService.shared.launchLogin)

    #if DEBUG
      applyDebugLaunchOptions()
    #endif
  }

  /// Found, the stored login is in use: trust it immediately, since a cold
  /// launch must never block on a login that can only time out while
  /// offline. Navidrome tokens expire, so the session is renewed once the
  /// first connectivity verdict reaches the server, or later when it comes
  /// back. Only a confirmed absence shows the login screen; an unreadable
  /// Keychain keeps the app logged in and never wipes anything.
  private func adopt(_ login: KeychainRead<UserAuth>) {
    switch login {
    case .found:
      storedLoginUnreadable = false
      guard Self.restoreServerURL() else {
        AuthService.shared.clearCreds()
        isLoggedIn = false
        return
      }
      isLoggedIn = true
      needsReauthentication = true

      // A request rejected before the verdict has already triggered it.
      renewWhenReachable()

    case .missing:
      storedLoginUnreadable = false
      isLoggedIn = false

    case .unreadable(let error):
      RequestLog.shared.note("stored login unreadable: \(error)")
      storedLoginUnreadable = true
      isLoggedIn = true
    }
  }

  /// Keychain items outlive an uninstall while the stored server URL does
  /// not, so the Keychain keeps a copy of it. Credentials without any server
  /// are unusable and would leave the app "logged in" with every request
  /// going nowhere: they are removed and the result is false. An unreadable
  /// Keychain URL leaves everything as it is.
  private static func restoreServerURL() -> Bool {
    let step = serverURLStep(
      defaults: UserDefaultsManager.serverBaseURL,
      keychain: Result { try KeychainManager.getServerURL() })
    switch step {
    case .keep:
      break
    case .copyToKeychain:
      do {
        try KeychainManager.setServerURL(newValue: UserDefaultsManager.serverBaseURL)
      } catch {
        RequestLog.shared.note("login: server URL not saved: \(error)")
      }
    case .restore(let url):
      UserDefaultsManager.serverBaseURL = url
    case .removeLogin:
      do {
        try KeychainManager.removeAuthCreds()
      } catch {
        RequestLog.shared.note("login without a server: not removed, login: \(error)")
      }
      do {
        try KeychainManager.removeAuthPassword()
      } catch {
        RequestLog.shared.note("login without a server: not removed, password: \(error)")
      }
      return false
    }
    return true
  }

  enum ServerURLStep: Equatable {
    case keep
    /// The Keychain has no copy yet.
    case copyToKeychain
    /// The stored URL is gone and the Keychain's copy takes its place.
    case restore(String)
    /// No server anywhere: the stored login is unusable.
    case removeLogin
  }

  /// What `restoreServerURL` does with the stored URL (`defaults`) and the
  /// Keychain's copy, a failure when that could not be read.
  static func serverURLStep(
    defaults: String, keychain: Result<String?, Error>
  ) -> ServerURLStep {
    guard case .success(let copy) = keychain else { return .keep }
    let keychainURL = copy ?? ""
    if !defaults.isEmpty { return keychainURL.isEmpty ? .copyToKeychain : .keep }
    return keychainURL.isEmpty ? .removeLogin : .restore(keychainURL)
  }

  /// What a session that cannot go on as it is leads to.
  enum SessionStep: Equatable {
    /// A silent re-login with the saved password.
    case renew
    /// The session stays and is renewed when the network is back.
    case retryLater
    /// The same account usually signs in again and still has to deliver what
    /// it queued.
    case logOutKeepingPendingWork
  }

  private func carryOut(_ step: SessionStep) {
    switch step {
    case .renew:
      reauthenticate()
    case .retryLater:
      needsReauthentication = true
      AuthService.shared.abandonRenewal()
    case .logOutKeepingPendingWork:
      logout(keepingPendingWork: true)
    }
  }

  /// The server refused the session: without a saved password it cannot be
  /// renewed. An unreadable password may be readable at the re-login.
  static func afterExpiry(savedPassword: KeychainRead<String>) -> SessionStep {
    if case .missing = savedPassword { return .logOutKeepingPendingWork }
    return .renew
  }

  /// The silent re-login failed: only a rejected password ends the session,
  /// since it changed on the server.
  static func afterRelogin(_ error: AuthError) -> SessionStep {
    if case .invalidCredentials = error { return .logOutKeepingPendingWork }
    return .retryLater
  }

  /// Silent re-login with the stored server, username and saved password. Only
  /// a rejected password logs out; any other failure, an unreadable Keychain
  /// included, keeps the session and retries once the network comes back.
  private func reauthenticate() {
    let serverUrl = UserDefaultsManager.serverBaseURL
    guard isLoggedIn, !isReauthenticating, !serverUrl.isEmpty else { return }

    let stored: UserAuth
    let password: String
    switch (KeychainManager.loadAuth(), KeychainManager.loadPassword()) {
    case (.found(let auth), .found(let found)):
      stored = auth
      password = found
    case (.unreadable(let error), _), (_, .unreadable(let error)):
      RequestLog.shared.trace("re-login: stored login unreadable: \(error)")
      carryOut(.retryLater)
      return
    default:
      return
    }

    isReauthenticating = true
    let generation = sessionGeneration

    Task { [weak self] in
      let result: Result<UserAuth, AuthError>
      do throws(AuthError) {
        result = .success(
          try await AuthService.shared.login(
            serverUrl: serverUrl, username: stored.username, password: password))
      } catch {
        result = .failure(error)
      }
      guard let self = self else { return }
      self.isReauthenticating = false

      // A logout or an interactive login into another account while this was
      // in flight must never be overwritten by the stale answer.
      guard self.isLoggedIn, self.sessionGeneration == generation else { return }

      switch result {
      case .success(let data):
        self.needsReauthentication = false
        self.persistAuthData(data, serverUrl: serverUrl)
      case .failure(let error):
        self.carryOut(Self.afterRelogin(error))
      }
    }
  }

  private func handleSessionExpired(_ requestSession: AuthSessionSnapshot?) {
    // Without a readable login there is no session to renew or end.
    guard !storedLoginUnreadable, let requestSession,
      AuthService.shared.isCurrentSession(requestSession)
    else { return }

    carryOut(Self.afterExpiry(savedPassword: KeychainManager.loadPassword()))
  }

  /// An unreadable login is read again; a renewal that could not read the
  /// Keychain (locked watch) is tried again.
  private func handleDidBecomeActive() {
    if storedLoginUnreadable {
      adopt(AuthService.shared.loadStoredLogin())
    } else if needsReauthentication {
      renewWhenReachable()
    }
  }

  /// Renews once the server is known to answer: offline a login could only
  /// time out, and the probe that finds the server back posts
  /// `networkBecameOnline`.
  private func renewWhenReachable() {
    ConnectivityMonitor.shared.onFirstVerdict { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.needsReauthentication, ConnectivityMonitor.shared.canReachServer
        else { return }
        self.reauthenticate()
      }
    }
  }

  private func handleNetworkBecameOnline() {
    if needsReauthentication {
      reauthenticate()
    }
  }

  func login() {
    sessionGeneration += 1
    isSubmitting = true
    loginError = nil

    // Watch text input often adds a trailing space.
    serverUrl = UserDefaultsManager.baseURL(serverUrl)

    // The fields as shown at the tap.
    let (serverUrl, username, password) = (serverUrl, username, password)
    // The view model lives as long as the app, and the login must be saved.
    Task {
      do throws(AuthError) {
        let data = try await AuthService.shared.login(
          serverUrl: serverUrl, username: username, password: password)
        // Before this login is in use, so it never sends another account's.
        let account = AuthService.accountKey(serverURL: serverUrl, userId: data.id)
        if !Self.settlePendingWork(.signIn, account: account) {
          RequestLog.shared.note("login: not removed, another account's queued plays")
        }
        self.persistAuthData(data, serverUrl: serverUrl)
        self.needsReauthentication = false

        // Without it the session cannot be renewed and ends with the token.
        do {
          try KeychainManager.setAuthPassword(newValue: password)
        } catch {
          RequestLog.shared.note("login: password not saved: \(error)")
        }

        self.isSubmitting = false
        self.isLoggedIn = true
        self.username = ""
        self.password = ""
        self.serverUrl = ""
        // The probes stopped while no server was set and may have left it
        // marked unreachable.
        ConnectivityMonitor.shared.probeServerReachability()
        SessionEvents.loggedIn()
      } catch {
        self.isSubmitting = false
        self.loginError = error
      }
    }
  }

  /// What a sign-in or a logout of `account` means for the queued plays and
  /// the unsent edits is `PendingWork`'s to say. False when plays that had to
  /// go could not be deleted; its record keeps them from being sent.
  private static func settlePendingWork(_ event: PendingWork.Event, account: String?) -> Bool {
    var cleared = true
    PendingWork().settle(event, account: account) {
      cleared = dropPendingWork(outbox: .shared, ratings: .shared, stars: .shared)
      return cleared
    }
    return cleared
  }

  /// Drops the queued plays and the unsent edits, the edits first: nothing
  /// keeps them from going. False when the plays' delete could not be saved.
  static func dropPendingWork(
    outbox: ScrobbleQueueManager, ratings: RatingStore, stars: StarStore
  ) -> Bool {
    ratings.forgetPendingEdits()
    stars.forgetPendingEdits()
    return outbox.clearAll()
  }

  /// `keepingPendingWork` keeps the account's queued plays and unsent edits
  /// for its next sign-in; the account's other data goes either way.
  func logout(keepingPendingWork: Bool = false) {
    sessionGeneration += 1
    // Read while the session lasts; the pending work is settled for it below.
    let account = AuthService.shared.accountKey

    // A keychain error must not skip the rest: a half logout leaves this
    // account's data and requests behind for the next.
    var notRemoved: [String] = []
    do {
      try KeychainManager.removeAuthCreds()
    } catch {
      notRemoved.append("login: \(error)")
    }
    AuthService.shared.endSession()
    // Nothing of this account may be answered or retried under the next.
    APIManager.shared.session.cancelAllRequests()

    do {
      try KeychainManager.removeAuthPassword()
    } catch {
      notRemoved.append("password: \(error)")
    }
    do {
      try KeychainManager.removeServerURL()
    } catch {
      notRemoved.append("server URL: \(error)")
    }

    // Navidrome's nd-player cookie names this account's user.
    if let host = URL(string: UserDefaultsManager.serverBaseURL)?.host {
      let storage = HTTPCookieStorage.shared
      for cookie in storage.cookies ?? []
      where cookie.domain == host || cookie.domain == "." + host {
        storage.deleteCookie(cookie)
      }
    }
    UserDefaultsManager.removeObject(key: UserDefaultsKeys.serverURL)

    // The library caches feed smart shuffle; the next account must not
    // inherit this account's songs, albums or starred list. Queued plays and
    // unsent edits would go out under the next account, unless this one
    // still has to deliver them.
    LibraryCacheManager.shared.clearCache()
    Loudness.shared.clear()
    StreamCacheManager.shared.clearCache()
    if !Self.settlePendingWork(.logout(keepsWork: keepingPendingWork), account: account) {
      notRemoved.append("queued plays")
    }
    URLCache.shared.removeAllCachedResponses()
    CoverArtCacheManager.shared.clearCache()
    RequestLog.shared.clear()
    // After the clear, which drops this account's requests.
    for failure in notRemoved { RequestLog.shared.note("logout: not removed, \(failure)") }

    isLoggedIn = false
    needsReauthentication = false
    storedLoginUnreadable = false

    // Before the logout's actions: PlaylistSync drops its targets there, and
    // no download may still arrive for one.
    DownloadSession.shared.cancelAll()
    SessionEvents.loggedOut()
  }

  private func persistAuthData(_ data: UserAuth, serverUrl: String) {
    do {
      let jsonData = try JSONEncoder().encode(data)
      let jsonString = String(decoding: jsonData, as: UTF8.self)

      do {
        try KeychainManager.setAuthCreds(newValue: jsonString)
      } catch {
        RequestLog.shared.note("login: not saved: \(error)")
      }

      AuthService.shared.setCreds(data)
      UserDefaultsManager.serverBaseURL = serverUrl
      do {
        try KeychainManager.setServerURL(newValue: UserDefaultsManager.serverBaseURL)
      } catch {
        RequestLog.shared.note("login: server URL not saved: \(error)")
      }
    } catch {
      // The description only: the error may carry the value with its tokens.
      RequestLog.shared.note("login: not encoded: \(error.localizedDescription)")
    }
  }
}
