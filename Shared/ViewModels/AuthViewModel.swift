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
    let keychainURL: String
    do {
      keychainURL = try KeychainManager.getServerURL() ?? ""
    } catch {
      return true
    }
    if !UserDefaultsManager.serverBaseURL.isEmpty {
      if keychainURL.isEmpty {
        try? KeychainManager.setServerURL(newValue: UserDefaultsManager.serverBaseURL)
      }
    } else if !keychainURL.isEmpty {
      UserDefaultsManager.serverBaseURL = keychainURL
    } else {
      try? KeychainManager.removeAuthCreds()
      try? KeychainManager.removeAuthPassword()
      return false
    }
    return true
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
      debugLog("error reading the stored login from Keychain: \(error)")
      needsReauthentication = true
      AuthService.shared.abandonRenewal()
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
      case .failure(.invalidCredentials):
        // The password changed on the server; the same account usually signs
        // in again and still has to deliver what it queued.
        self.logout(keepingPendingWork: true)
      case .failure:
        self.needsReauthentication = true
        AuthService.shared.abandonRenewal()
      }
    }
  }

  private func handleSessionExpired(_ requestSession: AuthSessionSnapshot?) {
    // Without a readable login there is no session to renew or end.
    guard !storedLoginUnreadable, let requestSession,
      AuthService.shared.isCurrentSession(requestSession)
    else { return }

    // Without a saved password the session cannot be renewed. The same
    // account usually signs in again and still has to deliver what it queued.
    if case .missing = KeychainManager.loadPassword() {
      logout(keepingPendingWork: true)
    } else {
      reauthenticate()
    }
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
        Self.settlePendingWork(
          signingInAs: AuthService.accountKey(serverURL: serverUrl, userId: data.id))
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

  /// Plays and edits kept by `logout(keepingPendingWork:)` go to the server
  /// only when the same account signs in again.
  private static func settlePendingWork(signingInAs account: String?) {
    guard let waiting = UserDefaultsManager.pendingWorkAccount else { return }
    UserDefaultsManager.pendingWorkAccount = nil
    guard waiting != account else { return }
    ScrobbleQueueManager.shared.clearAll()
    RatingStore.shared.forgetPendingEdits()
    StarStore.shared.forgetPendingEdits()
  }

  /// `keepingPendingWork` keeps the account's queued plays and unsent edits
  /// for its next sign-in; the account's other data goes either way.
  func logout(keepingPendingWork: Bool = false) {
    sessionGeneration += 1
    UserDefaultsManager.pendingWorkAccount =
      keepingPendingWork ? AuthService.shared.accountKey : nil

    // A keychain error must not skip the rest: a half logout leaves this
    // account's data and requests behind for the next.
    var notRemoved: [String] = []
    do {
      try KeychainManager.removeAuthCreds()
    } catch {
      notRemoved.append("login: \(error)")
    }
    AuthService.shared.clearCreds()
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
    // inherit this account's songs, albums or starred list. Queued scrobbles
    // would be submitted with the next account's credentials.
    LibraryCacheManager.shared.clearCache()
    Loudness.shared.clear()
    StreamCacheManager.shared.clearCache()
    if UserDefaultsManager.pendingWorkAccount == nil {
      ScrobbleQueueManager.shared.clearAll()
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
