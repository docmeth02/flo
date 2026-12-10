import Alamofire
import Combine
import CoreData
import Foundation

/// What a scrobble needs, copied from the queue entry when the listen
/// happens: the entry itself can be deleted by the time a failed submission
/// has to be queued.
struct ScrobblePayload {
  let songId: String
  let listenTime: Date
  // Logout bumps the outbox generation; a submission that fails afterwards
  // belongs to the previous account and must not be queued.
  let accountGeneration: Int

  /// `accountGeneration` is for tests; the app takes the outbox's.
  @MainActor init?(nowPlaying: QueueEntity, accountGeneration: Int? = nil) {
    guard let songId = nowPlaying.id, !songId.isEmpty else { return nil }
    self.songId = songId
    self.listenTime = Date()
    self.accountGeneration = accountGeneration ?? ScrobbleQueueManager.shared.accountGeneration
  }
}

/// Persistent outbox for scrobble submissions that could not be delivered
/// right away. Entries are deleted once the server acknowledges them, retried
/// with a growing delay while the server is unreachable or no login can be
/// read, and dropped only when the server says they can never succeed. One
/// whose answer was lost is looked for in the server's play log before it
/// goes again, since the server may have counted it.
@MainActor final class ScrobbleQueueManager {
  static let shared = ScrobbleQueueManager()

  /// Submits one listen to the server.
  typealias Send = @MainActor (_ songId: String, _ time: Date) async throws -> Void
  /// The newest rows of the server's play log.
  typealias Lookup = @MainActor () async throws -> [ScrobbleRow]

  private static let initialRetryDelay: TimeInterval = 30
  private static let maxRetryDelay: TimeInterval = 30 * 60

  private var scrobbles: [ScrobbleEntity] = []
  private var isFlushing = false
  private var flushRequested = false
  // The server's log as this flush read it, for the rows in doubt.
  private var serverRows: [ScrobbleRow]?
  private var retryTimer: Timer?
  private(set) var retryDelay = initialRetryDelay
  private var triggers: AnyCancellable?
  private(set) var accountGeneration = 0
  // What pendingListens returns, renewed with every reload.
  private var listens: [(songId: String, at: Date)] = []

  private let store: CoreDataManager
  private let receipts: ScrobbleReceipts
  private let accountKey: () -> String?
  private let send: Send
  private let lookup: Lookup
  private let canReachServer: () -> Bool
  private let probeServer: () -> Void

  /// The parameters are for tests; the app uses the shared store, the
  /// receipts file, AuthService, the server and ConnectivityMonitor. Each
  /// value `flushTriggers` publishes on the main thread is a chance to
  /// deliver.
  init(
    store: CoreDataManager = .shared,
    receipts: ScrobbleReceipts = ScrobbleReceipts(),
    accountKey: @escaping () -> String? = { AuthService.shared.accountKey },
    send: @escaping Send = { songId, time in
      try await ScrobbleAPI.shared.submit(songId: songId, time: time)
    },
    lookup: @escaping Lookup = { try await LibraryAPI.getScrobblePage(start: 0, end: 100).rows },
    canReachServer: @escaping () -> Bool = { ConnectivityMonitor.shared.canReachServer },
    probeServer: @escaping () -> Void = { ConnectivityMonitor.shared.probeServerReachability() },
    flushTriggers: AnyPublisher<Void, Never> = ScrobbleQueueManager.appAndServerTriggers()
  ) {
    self.store = store
    self.receipts = receipts
    self.accountKey = accountKey
    self.send = send
    self.lookup = lookup
    self.canReachServer = canReachServer
    self.probeServer = probeServer

    reload()
    // A memory store shows none of the rows the receipts were written for.
    if !store.isUsingVolatileStore {
      receipts.keep(rows: Set(scrobbles.map(Self.rowID)))
    }

    triggers = flushTriggers.sink { [weak self] in self?.flush() }
  }

  /// Every return to the app, and every successful probe: ConnectivityMonitor
  /// probes the server on launch, when the network comes back and on demand.
  nonisolated static func appAndServerTriggers() -> AnyPublisher<Void, Never> {
    NotificationCenter.default.publisher(for: AppPlatform.didBecomeActive)
      .map { _ in }
      .merge(
        with: ConnectivityMonitor.shared.$isServerReachable
          .filter { $0 }
          .map { _ in }
          .receive(on: DispatchQueue.main)
      )
      .eraseToAnyPublisher()
  }

  /// Submissions waiting for the server.
  var pendingCount: Int { scrobbles.count }

  /// Counted plays still waiting in the outbox for the current account, as
  /// (song playback id, listen time).
  func pendingListens() -> [(songId: String, at: Date)] {
    guard accountKey() != nil else { return [] }
    return listens
  }

  func enqueue(_ payload: ScrobblePayload) {
    guard payload.accountGeneration == accountGeneration else { return }

    let isDuplicate = scrobbles.contains { entry in
      entry.songId == payload.songId
        && (entry.listenTime.map { abs($0.timeIntervalSince(payload.listenTime)) < 10 } ?? false)
    }

    guard !isDuplicate else { return }

    let entry = ScrobbleEntity(context: store.viewContext)

    entry.songId = payload.songId
    entry.listenTime = payload.listenTime
    entry.queuedAt = Date()

    guard store.saveRecord() else {
      // The store failed and dropped the entry; one direct attempt beats
      // losing the play.
      Task { [send] in try? await send(payload.songId, payload.listenTime) }
      return
    }
    reload()

    if canReachServer() {
      flush()
    } else {
      scheduleRetry()
    }
  }

  /// Drops every queued entry, e.g. on logout: they belong to the previous
  /// account and must not be submitted with the next account's credentials.
  func clearAll() {
    accountGeneration += 1
    cancelRetry()
    retryDelay = Self.initialRetryDelay
    scrobbles.forEach { store.viewContext.delete($0) }
    // Rows a failed delete brings back keep their receipts.
    if store.saveRecord() { receipts.removeAll() }
    reload()
  }

  private func reload() {
    scrobbles = store.getRecordsByEntity(
      entity: ScrobbleEntity.self,
      sortDescriptors: [NSSortDescriptor(key: "queuedAt", ascending: true)])
    listens = scrobbles.compactMap { entry in
      entry.songId.flatMap { songId in entry.listenTime.map { (songId: songId, at: $0) } }
    }
  }

  private static func rowID(_ entry: ScrobbleEntity) -> String {
    entry.objectID.uriRepresentation().absoluteString
  }

  private func flush() {
    guard !isFlushing else {
      // A retry or a listen landing mid-flush must not be lost.
      flushRequested = true
      scheduleRetry()
      return
    }

    guard !scrobbles.isEmpty else {
      cancelRetry()
      return
    }

    guard canReachServer() else {
      // A successful probe comes back through the flush triggers.
      probeServer()
      backOff()
      scheduleRetry()
      return
    }

    // Without credentials the server would refuse every listen for good.
    guard accountKey() != nil else {
      backOff()
      scheduleRetry()
      return
    }

    isFlushing = true
    flushRequested = false
    serverRows = nil
    // A timer firing mid-flush would request a second pass over the same rows.
    cancelRetry()
    submitPending(scrobbles)
  }

  private func submitPending(_ entries: [ScrobbleEntity]) {
    guard let entry = entries.first else {
      isFlushing = false
      reload()
      NotificationCenter.default.post(name: .scrobbleOutboxFlushed, object: nil)
      if scrobbles.isEmpty { retryDelay = Self.initialRetryDelay }
      // Entries queued during this flush go out now. Rows left over (queued
      // while the server looked unreachable, or a delete that failed to save)
      // come back with a growing delay.
      if flushRequested {
        flushRequested = false
        flush()
      } else if scrobbles.isEmpty {
        cancelRetry()
      } else {
        backOff()
        scheduleRetry()
      }
      return
    }

    let remaining = Array(entries.dropFirst())
    // A row one server took is never sent again, to any account.
    let receipt = ScrobbleReceipts.Receipt(row: Self.rowID(entry))

    guard let songId = entry.songId, !songId.isEmpty, !receipts.contains(receipt) else {
      if delete(entry) { receipts.remove(receipt) }
      submitPending(remaining)
      return
    }

    let generation = accountGeneration
    let listenTime = entry.listenTime ?? Date()
    // An earlier send that went unanswered may have been counted. Without a
    // listen time the server's log cannot tell, and the row goes as it is.
    let inDoubt = entry.listenTime != nil && receipts.isUnanswered(receipt)
    Task { @MainActor [weak self, send] in
      if inDoubt {
        let listed = await self?.serverLogHolds(songId, at: listenTime)
        guard let self, !self.endedByLogout(since: generation) else { return }
        switch listed {
        case true?:
          RequestLog.shared.note("scrobble \(songId) already counted, not sent again")
          return self.delivered(entry, receipt, then: remaining)
        case false?: break
        case nil: return self.stopFlushing()
        }
      }

      let result = await Result { try await send(songId, listenTime) }
      guard let self, !self.endedByLogout(since: generation) else { return }

      switch result {
      case .success:
        debugLog("queued scrobble delivered: \(songId)")
        self.delivered(entry, receipt, then: remaining)

      case .failure(let error) where ScrobbleAPI.shared.isPermanentFailure(error):
        if self.delete(entry) { self.receipts.remove(receipt) }
        self.submitPending(remaining)

      case .failure(let error):
        if Self.mayHaveArrived(error) {
          RequestLog.shared.note("scrobble \(songId) unanswered, looked up before it goes again")
          self.receipts.markUnanswered(receipt)
        }
        self.stopFlushing()
      }
    }
  }

  /// Whether a logout came while the flush awaited the server; it deleted
  /// the rows, which must not be touched again, and the flush ends here.
  private func endedByLogout(since generation: Int) -> Bool {
    guard generation != accountGeneration else { return false }
    isFlushing = false
    return true
  }

  /// The server has the listen. The receipt keeps it from being sent again
  /// when the delete does not save.
  private func delivered(
    _ entry: ScrobbleEntity, _ receipt: ScrobbleReceipts.Receipt,
    then remaining: [ScrobbleEntity]
  ) {
    receipts.insert(receipt)
    if delete(entry) { receipts.remove(receipt) }
    submitPending(remaining)
  }

  /// Ends the flush after a failure; the rows left come back with a growing
  /// delay.
  private func stopFlushing() {
    isFlushing = false
    reload()
    backOff()
    scheduleRetry()
  }

  /// Whether the newest page of the server's play log holds the listen; nil
  /// when it could not be read. Read once per flush.
  private func serverLogHolds(_ songId: String, at time: Date) async -> Bool? {
    if serverRows == nil { serverRows = try? await lookup() }
    return serverRows.map { Self.log($0, holds: songId, at: time) }
  }

  /// The server keeps a listen's time in whole seconds; a second either way
  /// still counts as the same listen.
  nonisolated static func log(_ rows: [ScrobbleRow], holds songId: String, at time: Date) -> Bool {
    let second = Int64(time.timeIntervalSince1970.rounded(.down))
    return rows.contains { $0.mediaFileId == songId && abs($0.submissionTime - second) <= 1 }
  }

  /// Whether a failed send may have reached the server and been counted:
  /// every failure but a refusal from the server and the errors that show
  /// no request left this device.
  nonisolated static func mayHaveArrived(_ error: Error) -> Bool {
    switch error {
    case is SubsonicError:
      return false
    case let error as AFError:
      switch error {
      case .sessionTaskFailed(let underlying):
        return mayHaveArrived(underlying)
      // Refused before sending: no login (a logout's cancel also lands here,
      // and its answer is dropped), or no request could be built.
      case .explicitlyCancelled, .invalidURL, .parameterEncoderFailed, .createURLRequestFailed:
        return false
      default:
        return true
      }
    case let error as URLError:
      return !neverSent.contains(error.code)
    default:
      return true
    }
  }

  nonisolated private static let neverSent: Set<URLError.Code> = [
    .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
    .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
    .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
    .clientCertificateRequired, .internationalRoamingOff, .dataNotAllowed, .callIsActive,
    .appTransportSecurityRequiresSecureConnection,
  ]

  /// Whether the delete saved.
  @discardableResult
  private func delete(_ entry: ScrobbleEntity) -> Bool {
    store.viewContext.delete(entry)
    return store.saveRecord()
  }

  /// Schedules the next delivery attempt unless one is already pending, so
  /// new listens never push an existing retry further out.
  private func scheduleRetry() {
    guard retryTimer == nil else { return }

    retryTimer = Timer.scheduledTimer(withTimeInterval: retryDelay, repeats: false) {
      [weak self] _ in
      DispatchQueue.main.async {
        self?.retryTimer = nil
        self?.flush()
      }
    }
  }

  /// After a failed attempt the next one waits twice as long, from 30 seconds
  /// up to 30 minutes, so an unreachable server does not keep the radio busy.
  private func backOff() {
    cancelRetry()
    retryDelay = min(retryDelay * 2, Self.maxRetryDelay)
  }

  private func cancelRetry() {
    retryTimer?.invalidate()
    retryTimer = nil
  }
}
