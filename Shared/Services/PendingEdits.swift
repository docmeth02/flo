//
//  PendingEdits.swift
//  Ownwave
//

import Foundation

/// Edits made on this device that the server has not confirmed yet, kept
/// across launches and sent while the server is reachable. Shared by the
/// ratings and the stars. `Value` must be a property list type, since the
/// edits are stored in UserDefaults.
@MainActor final class PendingEdits<Value: Equatable> {
  typealias Send = @MainActor (_ id: String, _ value: Value) async throws -> Void

  /// The latest unconfirmed edit per id.
  private(set) var values: [String: Value]

  /// Called once the server took an edit (`accepted`) or refused it for
  /// good; a newer edit for the same id may still be waiting. Not called
  /// for a failure that is retried later.
  var onSettle: (_ id: String, _ value: Value, _ accepted: Bool) -> Void = { _, _, _ in }

  private let name: String
  private let key: String
  private let defaults: UserDefaults
  private let canSend: () -> Bool
  private let send: Send
  private var inFlight = Set<String>()
  // Bumped on logout; answers for the previous account are dropped.
  private var account = 0

  /// `name` labels the debug log; `defaults` and `canSend` are for tests.
  /// `canSend` is asked whenever edits wait, also for one just made: the
  /// app's records their owner there.
  init(
    name: String, key: String, defaults: UserDefaults = .standard,
    canSend: @escaping () -> Bool = PendingEdits.serverReachable, send: @escaping Send
  ) {
    self.name = name
    self.key = key
    self.defaults = defaults
    self.canSend = canSend
    self.send = send
    values = defaults.dictionary(forKey: key) as? [String: Value] ?? [:]
  }

  /// Sends only while the edits are the signed-in account's, which they
  /// become when they have no owner yet, and the server answers.
  nonisolated static func serverReachable() -> Bool {
    PendingWork().claim(for: AuthService.shared.accountKey)
      && ConnectivityMonitor.shared.canReachServer
  }

  subscript(id: String) -> Value? { values[id] }

  /// Nothing waiting and nothing under way.
  var isIdle: Bool { values.isEmpty && inFlight.isEmpty }

  /// Keeps the edit until the server takes it and sends it if it can.
  func set(_ value: Value, id: String) {
    values[id] = value
    save()
    flush()
  }

  /// Sends every unconfirmed edit while the server is reachable.
  func flush() {
    guard !values.isEmpty else { return }
    guard canSend() else {
      debugLog("\(name): \(values.count) pending while the server is unreachable")
      return
    }
    for (id, value) in values where !inFlight.contains(id) {
      inFlight.insert(id)
      let generation = account
      Task { [weak self, send] in
        let result = await Result { try await send(id, value) }
        self?.finish(value, id: id, result: result, account: generation)
      }
    }
  }

  /// Drops every edit; they belong to the account that logged out.
  func forgetAccount() {
    account += 1
    values = [:]
    inFlight = []
    defaults.removeObject(forKey: key)
  }

  private func finish(
    _ value: Value, id: String, result: Result<Void, Error>, account generation: Int
  ) {
    guard account == generation else { return }
    inFlight.remove(id)

    let accepted: Bool
    switch result {
    case .success:
      debugLog("\(name) confirmed: \(id)=\(value)")
      accepted = true
    case .failure(let error):
      // An item the server no longer knows cannot take the edit; anything
      // else waits for the next flush.
      guard ScrobbleAPI.shared.isPermanentFailure(error) else {
        debugLog("\(name) pending: \(id)=\(value) (\(error.localizedDescription))")
        // A newer edit made meanwhile goes now; this one waits for the next flush.
        if let newer = values[id], newer != value { flush() }
        return
      }
      RequestLog.shared.trace("\(name) dropped: \(id)=\(value) (\(error.localizedDescription))")
      accepted = false
    }
    if values[id] == value { values[id] = nil }
    // The owner stores what the server took before the edit leaves the
    // disk, so a kill in between loses neither.
    onSettle(id, value, accepted)
    save()

    // Changed again while this one was under way.
    if values[id] != nil { flush() }
  }

  private func save() {
    defaults.set(values, forKey: key)
  }
}

/// Whose the queued plays and the unsent rating and star edits are. One
/// account owns them all, recorded when the first of them is stored: only
/// that account sends them, and only a sign-in or a logout drops them.
/// Work from before owners were recorded, or stored while no login could be
/// read, becomes the account's that next uses it.
struct PendingWork {
  /// On record while plays that had to go could not be deleted: they are
  /// nobody's to send, and they go at the next chance. No account's key is
  /// empty.
  static let nobody = ""

  enum Event: Equatable {
    /// A play is queued, an edit made, or either is about to go out.
    case use
    case signIn
    /// `keepsWork`: the session ended without the user asking, and the
    /// account still has to deliver what it queued.
    case logout(keepsWork: Bool)
  }

  enum Step: Equatable {
    /// Nothing changes, and nothing goes out.
    case hold
    /// The work is this account's to keep and to send, and it is recorded
    /// as the owner.
    case own(String)
    /// The work goes. The owner on record is `then` once the queued plays
    /// are deleted and `unlessCleared` while they are not, so that nobody
    /// sends them who must not.
    case drop(then: String?, unlessCleared: String?)
  }

  /// `account` is the one signed in, signing in or logging out, nil while
  /// none is known: signed out, or with a stored login that cannot be read.
  static func step(owner: String?, account: String?, event: Event) -> Step {
    switch event {
    case .use:
      guard let account else { return .hold }
      guard let owner, owner != account else { return .own(account) }
      // Another account's work is not this one's to send, and only a
      // sign-in or a logout drops work: it waits for its owner. What such a
      // drop could not delete goes now.
      return owner == nobody ? .drop(then: account, unlessCleared: nobody) : .hold
    case .signIn:
      guard let account, let owner else { return .hold }
      return owner == account ? .own(account) : .drop(then: nil, unlessCleared: nobody)
    case .logout(let keepsWork):
      if keepsWork, let account, owner != nobody { return .own(account) }
      return .drop(then: nil, unlessCleared: owner ?? account)
    }
  }

  private let defaults: UserDefaults

  /// `defaults` is for tests.
  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  var owner: String? { defaults.string(forKey: UserDefaultsKeys.pendingWorkAccount) }

  /// Takes the step for `event` and records the owner it leaves. `drop`
  /// removes the plays and the edits and says whether the plays are gone: a
  /// delete that could not be saved brings them back.
  @discardableResult
  func settle(_ event: Event, account: String?, drop: () -> Bool) -> Step {
    let step = Self.step(owner: owner, account: account, event: event)
    switch step {
    case .hold:
      break
    case .own(let account):
      record(account)
    case .drop(let then, let unlessCleared):
      record(drop() ? then : unlessCleared)
    }
    return step
  }

  /// Whether the work is `account`'s to send, which it becomes when it has
  /// no owner. Plays that still have to be deleted are the outbox's to
  /// delete; until then nothing is this account's.
  func claim(for account: String?) -> Bool {
    if case .own = settle(.use, account: account, drop: { false }) { return true }
    return false
  }

  private func record(_ account: String?) {
    if account != owner { defaults.set(account, forKey: UserDefaultsKeys.pendingWorkAccount) }
  }
}
