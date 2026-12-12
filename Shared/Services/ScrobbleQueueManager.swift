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

  /// `accountGeneration` and `listenTime` are for tests; the app takes the
  /// outbox's generation and now.
  @MainActor init?(
    nowPlaying: QueueEntity, accountGeneration: Int? = nil, listenTime: Date = Date()
  ) {
    guard let songId = nowPlaying.id, !songId.isEmpty else { return nil }
    self.songId = songId
    self.listenTime = listenTime
    self.accountGeneration = accountGeneration ?? ScrobbleQueueManager.shared.accountGeneration
  }
}

/// Persistent outbox for scrobble submissions that could not be delivered
/// right away. Entries are deleted once the server acknowledges them, retried
/// with a growing delay while the server is unreachable or no login can be
/// read, and dropped only when the server says they can never succeed. Only
/// the account they were queued for sends them (`PendingWork`). A row that
/// went out without an answer, also from a process that ended meanwhile, is
/// looked for in the server's play log before it goes again, since the
/// server may have counted it.
@MainActor final class ScrobbleQueueManager {
  static let shared = ScrobbleQueueManager()

  /// Submits one listen to the server.
  typealias Send = @MainActor (_ songId: String, _ time: Date) async throws -> Void
  /// The rows of the server's play log from `from` to `to`, Unix seconds.
  typealias Lookup = @MainActor (_ from: Int64, _ to: Int64) async throws -> [ScrobbleRow]

  private static let initialRetryDelay: TimeInterval = 30
  private static let maxRetryDelay: TimeInterval = 30 * 60

  private var scrobbles: [ScrobbleEntity] = []
  private var isFlushing = false
  private var flushRequested = false
  private var retryTimer: Timer?
  private(set) var retryDelay = initialRetryDelay
  private var triggers: AnyCancellable?
  private(set) var accountGeneration = 0
  // What pendingListens returns, renewed with every reload.
  private var listens: [(songId: String, at: Date)] = []

  private let store: CoreDataManager
  private let receipts: ScrobbleReceipts
  private let work: PendingWork
  private let accountKey: () -> String?
  private let send: Send
  private let lookup: Lookup
  private let canReachServer: () -> Bool
  private let probeServer: () -> Void

  /// The parameters are for tests; the app uses the shared store, the
  /// receipts file, the stored owner, AuthService, the server and
  /// ConnectivityMonitor. Each value `flushTriggers` publishes on the main
  /// thread is a chance to deliver.
  init(
    store: CoreDataManager = .shared,
    receipts: ScrobbleReceipts = ScrobbleReceipts(),
    work: PendingWork = PendingWork(),
    accountKey: @escaping () -> String? = { AuthService.shared.accountKey },
    send: @escaping Send = { songId, time in
      try await ScrobbleAPI.shared.submit(songId: songId, time: time)
    },
    lookup: @escaping Lookup = { try await LibraryAPI.getScrobbles(from: $0, to: $1) },
    canReachServer: @escaping () -> Bool = { ConnectivityMonitor.shared.canReachServer },
    probeServer: @escaping () -> Void = { ConnectivityMonitor.shared.probeServerReachability() },
    flushTriggers: AnyPublisher<Void, Never> = ScrobbleQueueManager.appAndServerTriggers()
  ) {
    self.store = store
    self.receipts = receipts
    self.work = work
    self.accountKey = accountKey
    self.send = send
    self.lookup = lookup
    self.canReachServer = canReachServer
    self.probeServer = probeServer

    // A memory store, or a fetch that failed, shows none of the rows the
    // receipts and marks were written for.
    if reload(), !store.isUsingVolatileStore {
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
    guard case .own = PendingWork.step(owner: work.owner, account: accountKey(), event: .use)
    else { return [] }
    return listens
  }

  func enqueue(_ payload: ScrobblePayload) {
    guard payload.accountGeneration == accountGeneration else { return }

    func sendDirectly() {
      Task { [send] in try? await send(payload.songId, payload.listenTime) }
    }
    if case .drop = settle(), work.owner == PendingWork.nobody {
      // A play never joins rows that had to go and still cannot be deleted,
      // listed or not: one direct attempt beats losing it.
      return sendDirectly()
    }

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
      return sendDirectly()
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
  /// False when the delete could not be saved, which brings them back.
  @discardableResult
  func clearAll() -> Bool {
    accountGeneration += 1
    cancelRetry()
    retryDelay = Self.initialRetryDelay
    return deleteRows()
  }

  /// Whether the rows are gone: the delete saved and the store, read
  /// again, lists none. Read first as well, so rows that a failed fetch
  /// left out of the list go with it.
  private func deleteRows() -> Bool {
    let read = reload()
    scrobbles.forEach { store.viewContext.delete($0) }
    let saved = store.saveRecord()
    let gone = reload() && read && saved && scrobbles.isEmpty
    // Rows that are still there, unread or brought back by a failed
    // delete, keep their receipts and marks.
    if gone { receipts.removeAll() }
    return gone
  }

  /// What the account signed in may do with the rows; it is recorded as
  /// their owner when they had none. Rows a sign-in or a logout dropped
  /// without being able to delete them are deleted now, and `.drop` with
  /// rows still listed says that failed again.
  private func settle() -> PendingWork.Step {
    work.settle(.use, account: accountKey(), drop: deleteRows)
  }

  /// Whether the rows could be read; a failed fetch lists none.
  @discardableResult
  private func reload() -> Bool {
    let fetched = try? store.fetchRecords(
      entity: ScrobbleEntity.self,
      sortDescriptors: [NSSortDescriptor(key: "queuedAt", ascending: true)])
    scrobbles = fetched ?? []
    listens = scrobbles.compactMap { entry in
      entry.songId.flatMap { songId in entry.listenTime.map { (songId: songId, at: $0) } }
    }
    return fetched != nil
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

    // Rows that had to go may be in the store without being listed, after
    // a fetch that failed: nobody's work is settled even with none listed.
    guard !scrobbles.isEmpty || work.owner == PendingWork.nobody else {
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

    // Only their owner sends them: without a login the server would refuse
    // every listen for good, and another account's rows would count for
    // this one.
    guard case .own = settle() else {
      if !scrobbles.isEmpty {
        backOff()
        scheduleRetry()
      }
      return
    }

    isFlushing = true
    flushRequested = false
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
    // An earlier send of the row may have been counted without an answer.
    // Without a listen time the server's log cannot tell, and the row goes
    // as it is.
    let inDoubt = entry.listenTime != nil && receipts.isUnanswered(receipt)
    // Marked before it goes, so a send whose answer never comes, also in a
    // process that ends before it, is looked up first next time.
    receipts.markUnanswered(receipt)
    Task { @MainActor [weak self, send] in
      // An earlier send whose fate stays unknown keeps the row marked.
      var mayBeCounted = false
      if inDoubt {
        let answer = await self?.lookUp(songId, at: listenTime)
        guard let self, !self.endedByLogout(since: generation) else { return }
        switch answer {
        case .listed?:
          RequestLog.shared.note("scrobble \(songId) already counted, not sent again")
          return self.delivered(entry, receipt, then: remaining)
        case .missing?:
          break
        case .unreadable(let error)?:
          // One possible double beats every later listen waiting behind it.
          RequestLog.shared.note(
            "scrobble \(songId) sent again, the play log could not be read: \(error)")
          mayBeCounted = true
        case .unreachable?, nil:
          return self.stopFlushing()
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
        } else if !mayBeCounted {
          self.receipts.clearUnanswered(receipt)
        }
        self.stopFlushing()
      }
    }
  }

  /// What the server's play log says of a listen.
  private enum LogAnswer {
    case listed, missing
    /// The log could not be asked: the row waits like after a failed send.
    case unreachable
    /// The log answered with something unreadable.
    case unreadable(Error)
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

  /// Asks the server's play log for the second of the listen and the ones
  /// beside it.
  private func lookUp(_ songId: String, at time: Date) async -> LogAnswer {
    let second = Self.second(of: time)
    do {
      let rows = try await lookup(second - 1, second + 1)
      return Self.log(rows, holds: songId, at: time) ? .listed : .missing
    } catch {
      return Self.lookupGotAnswer(error) ? .unreadable(error) : .unreachable
    }
  }

  /// Whether a failed lookup got an HTTP answer it cannot use: an error
  /// status or a body that does not decode. Every other failure (any URL
  /// error, a cancel, as a logout gives every request, no answer at all)
  /// leaves the log's answer to a later flush.
  nonisolated static func lookupGotAnswer(_ error: Error) -> Bool {
    switch error as? AFError {
    case .responseValidationFailed?, .responseSerializationFailed?:
      return true
    case .requestRetryFailed(_, let original)?:
      return lookupGotAnswer(original)
    default:
      return false
    }
  }

  /// The server keeps a listen's time in whole seconds; a second either way
  /// still counts as the same listen. The time is checked again in case a
  /// server answers without its filter.
  nonisolated static func log(_ rows: [ScrobbleRow], holds songId: String, at time: Date) -> Bool {
    let second = second(of: time)
    return rows.contains { $0.mediaFileId == songId && abs($0.submissionTime - second) <= 1 }
  }

  nonisolated private static func second(of time: Date) -> Int64 {
    Int64(time.timeIntervalSince1970.rounded(.down))
  }

  /// Whether a failed send may have reached the server and been counted.
  /// Only a refusal from the server, and a request that was never built,
  /// show it was not: every URL error can follow a body written to a
  /// connection (an interface going down, a TLS session torn down, a
  /// connection the system opens again), save App Transport Security, which
  /// refuses before any connection.
  nonisolated static func mayHaveArrived(_ error: Error) -> Bool {
    switch error {
    case is SubsonicError:
      return false
    case let error as AFError:
      switch error {
      case .sessionTaskFailed(let underlying):
        return mayHaveArrived(underlying)
      case .invalidURL, .parameterEncoderFailed, .createURLRequestFailed:
        return false
      default:
        return true
      }
    case let error as URLError:
      return error.code != .appTransportSecurityRequiresSecureConnection
    default:
      return true
    }
  }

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
