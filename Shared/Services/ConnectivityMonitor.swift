//
//  ConnectivityMonitor.swift
//  Ownwave
//

import Combine
import Foundation

/// watchOS only allows low-level networking (NWPathMonitor, NWConnection)
/// while audio is streaming; outside of that a path monitor stays unsatisfied
/// even with a working connection. Connectivity is therefore judged by plain
/// HTTP requests to the server, which every app may make.
///
/// Its state lives on the main queue; the methods callable from any thread
/// hop there, and a read of a flag elsewhere is taken as a snapshot, hence
/// `@unchecked Sendable`.
final class ConnectivityMonitor: ObservableObject, @unchecked Sendable {
  static let shared = ConnectivityMonitor()

  @Published private(set) var isOnline: Bool = true
  @Published private(set) var isServerReachable: Bool = true

  /// Online and the server answers. Read on the main thread, like its parts.
  var canReachServer: Bool { isOnline && isServerReachable }

  private let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 10
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: configuration)
  }()

  private var hasVerdict = false
  private var verdictWaiters: [(Bool) -> Void] = []
  private var lastVerdictAt: Date?
  private var probeWaiters: [() -> Void] = []
  private var serverProbe: URLSessionDataTask?
  // Identifies the latest probe; the answer of a cancelled one must not
  // overwrite its result.
  private var probeGeneration = 0
  private var retryWork: DispatchWorkItem?
  private var retryDelay: TimeInterval = 15

  private init() {
    NotificationCenter.default.addObserver(
      forName: AppPlatform.didBecomeActive, object: nil, queue: .main
    ) { [weak self] _ in
      // Every wrist raise activates the app. A recent good verdict stands;
      // a bad one is rechecked right away instead of waiting for the backoff.
      // A probe still running is not restarted, or repeated raises on a slow
      // link would cancel every probe before it answers.
      guard let self, self.serverProbe == nil else { return }
      if self.isServerReachable, let lastVerdictAt = self.lastVerdictAt,
        Date().timeIntervalSince(lastVerdictAt) < 60
      {
        return
      }
      self.probeServerReachability()
    }
    DispatchQueue.main.async { self.probeServerReachability() }
  }

  /// Sends a HEAD request to the configured server. Any HTTP answer means the
  /// server is reachable; a missing network connection means offline. While
  /// the server stays unreachable the probe repeats with a growing delay.
  /// Main thread only.
  func probeServerReachability() {
    serverProbe?.cancel()
    serverProbe = nil
    retryWork?.cancel()
    probeGeneration += 1
    let generation = probeGeneration

    guard let url = probeURL else {
      deliverVerdict(isOnline)
      deliverProbeResult()
      return
    }

    var request = URLRequest(url: url)
    request.httpMethod = "HEAD"

    let task = session.dataTask(with: request) { [weak self] _, response, error in
      DispatchQueue.main.async {
        guard let self = self, self.probeGeneration == generation else { return }
        self.serverProbe = nil
        self.apply(response: response, error: error)
      }
    }
    serverProbe = task
    task.resume()
  }

  /// The server to probe, nil while none is set.
  private var probeURL: URL? {
    #if DEBUG
      // A test run leaves the simulator's own server alone.
      if AppLaunch.hostsTests { return nil }
    #endif
    guard let url = URL(string: UserDefaultsManager.serverBaseURL), let host = url.host,
      !host.isEmpty
    else { return nil }
    return url
  }

  /// Probes now unless a probe is already under way. Main thread only.
  func probeIfIdle() {
    guard serverProbe == nil else { return }
    probeServerReachability()
  }

  /// Lets regular API traffic correct the state between probes. `error` is
  /// the URL loading error; a request that failed without one (cancelled or
  /// never sent) says nothing about the connection. Callable from any thread.
  func record(response: HTTPURLResponse?, error: Error?) {
    guard response != nil || (error as? URLError).map({ $0.code != .cancelled }) == true
    else { return }
    DispatchQueue.main.async {
      let reachable = response != nil
      let online = reachable || !Self.isOfflineError(error)
      // A probe whose answer is not applied yet would overwrite this newer
      // evidence when it failed, so it is replaced even when nothing changes.
      let probePending = self.serverProbe != nil
      guard
        reachable != self.isServerReachable || online != self.isOnline || !self.hasVerdict
          || probePending
      else {
        self.lastVerdictAt = Date()
        return
      }
      self.serverProbe?.cancel()
      self.serverProbe = nil
      self.probeGeneration += 1
      self.apply(response: response, error: error)
    }
  }

  private func apply(response: URLResponse?, error: Error?) {
    if response == nil, (error as? URLError)?.code == .cancelled {
      // Callers waiting for this probe get the state as it stands.
      deliverProbeResult()
      return
    }

    let reachable = response is HTTPURLResponse
    let online = reachable || !Self.isOfflineError(error)
    // A server coming back counts too: a re-login that failed against an
    // unreachable server waits for this to try again.
    let cameOnline = (online && !isOnline) || (reachable && !isServerReachable)

    debugLog("connectivity online=\(online) reachable=\(reachable)")
    RequestLog.shared.note("connectivity online=\(online) reachable=\(reachable)")
    if isOnline != online { isOnline = online }
    // Assigned on every probe: the scrobble outbox delivers on each success.
    isServerReachable = reachable
    lastVerdictAt = Date()
    deliverVerdict(online)
    deliverProbeResult()

    if cameOnline {
      NotificationCenter.default.post(name: .networkBecameOnline, object: nil)
    }

    retryWork?.cancel()
    retryWork = nil
    if reachable {
      retryDelay = 15
    } else {
      let work = DispatchWorkItem { [weak self] in self?.probeServerReachability() }
      retryWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
      retryDelay = min(retryDelay * 2, 300)
    }
  }

  /// Whether a request failed because the connection did, not the server or
  /// the song; AVFoundation wraps the URL error, so wrapped errors count too.
  static func isConnectionError(_ error: Error?) -> Bool {
    var next = error as NSError?
    while let error = next {
      if error.domain == NSURLErrorDomain, connectionErrorCodes.contains(error.code) { return true }
      next = error.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return false
  }

  private static let connectionErrorCodes: Set<Int> = Set(
    [
      URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
      .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff,
    ].map(\.rawValue))

  private static func isOfflineError(_ error: Error?) -> Bool {
    switch (error as? URLError)?.code {
    case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive:
      return true
    default:
      return false
    }
  }

  /// Runs `handler` on the main thread once the first probe has answered
  /// (immediately if it already has). Launch-time decisions must use this
  /// instead of reading `isOnline`, which starts optimistic.
  func onFirstVerdict(_ handler: @escaping (Bool) -> Void) {
    DispatchQueue.main.async {
      if self.hasVerdict {
        handler(self.isOnline)
      } else {
        self.verdictWaiters.append(handler)
      }
    }
  }

  /// Whether songs can be streamed now. A verdict older than `maxAge` is
  /// renewed with a probe first: without a path monitor nothing else notices
  /// a connection that dropped after the last request. A probe under way is
  /// joined; restarting it would let every caller wait out a new timeout.
  func canStream(maxAge: TimeInterval = 60) async -> Bool {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        if let lastVerdictAt = self.lastVerdictAt,
          Date().timeIntervalSince(lastVerdictAt) < maxAge
        {
          continuation.resume(returning: self.canReachServer)
          return
        }
        self.probeWaiters.append {
          continuation.resume(returning: self.canReachServer)
        }
        self.probeIfIdle()
      }
    }
  }

  /// `canStream()`, or nil when no verdict came within `limit`; the probe
  /// goes on.
  func canStream(waitingAtMost limit: Duration) async -> Bool? {
    await withTimeout(limit) { await self.canStream() }
  }

  private func deliverProbeResult() {
    let waiters = probeWaiters
    probeWaiters = []
    for waiter in waiters { waiter() }
  }

  private func deliverVerdict(_ online: Bool) {
    hasVerdict = true
    guard !verdictWaiters.isEmpty else { return }
    let waiters = verdictWaiters
    verdictWaiters = []
    for waiter in waiters { waiter(online) }
  }
}

extension Notification.Name {
  static let networkBecameOnline = Notification.Name("flo.networkBecameOnline")
}
