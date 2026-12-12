//
//  SessionEvents.swift
//  Ownwave
//

import Foundation

/// The logout and the login, for whatever keeps something of the account.
/// An action registered here runs on the main thread inside `loggedOut()`
/// or `loggedIn()`, in the order of registration: every action has run once
/// a logout returns, and each can count on the ones registered before it.
/// A registration lasts for the app's life, so an owner that can go away is
/// captured weakly.
enum SessionEvents {
  private static let logout = Notification.Name("flo.didLogout")
  private static let login = Notification.Name("flo.didLogin")

  /// Runs `action` at every logout, once the account's credentials,
  /// requests, caches and downloads are gone. `center` is for tests.
  static func onLogout(
    in center: NotificationCenter = .default, _ action: @escaping @MainActor () -> Void
  ) {
    observe(logout, in: center, action)
  }

  /// Runs `action` after every sign-in with the login screen's fields; a
  /// session renewed in place is none.
  static func onLogin(
    in center: NotificationCenter = .default, _ action: @escaping @MainActor () -> Void
  ) {
    observe(login, in: center, action)
  }

  @MainActor static func loggedOut(in center: NotificationCenter = .default) {
    center.post(name: logout, object: nil)
  }

  @MainActor static func loggedIn(in center: NotificationCenter = .default) {
    center.post(name: login, object: nil)
  }

  private static func observe(
    _ name: Notification.Name, in center: NotificationCenter,
    _ action: @escaping @MainActor () -> Void
  ) {
    // Posted on the main thread, a block for the main queue runs within the
    // post.
    center.addObserver(forName: name, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated(action)
    }
  }
}
