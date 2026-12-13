//
//  WatchLink.swift
//  Ownwave
//

import Combine
import WatchConnectivity

/// The iPhone's side of the link with the watch app: it signs the watch in,
/// shares the phone's settings, sends albums, hands playback over both ways
/// and shows what the watch holds.
@MainActor final class WatchLink: ObservableObject {
  static let shared = WatchLink()

  /// This device can pair a watch; an iPad cannot. Without it nothing here
  /// touches WatchConnectivity and the screens offer nothing of the watch.
  nonisolated static let isSupported = WCSession.isSupported()

  enum SignInPhase: Equatable {
    case idle, sending
    case failed(String)
  }

  /// An album on its way: downloaded here, then handed to the watch.
  struct Send: Identifiable {
    var id: String { album.id }
    let album: Album
    var songs: Int
    var progress = 0.0
    /// False while its songs are being fetched, before any job exists.
    var isPrepared = true
  }

  @Published private(set) var isPaired = false
  @Published private(set) var isAppInstalled = false
  @Published private(set) var isReachable = false
  /// What the watch said last; it outlives a relaunch in the session.
  @Published private(set) var watch: Link.WatchState?
  @Published private(set) var signIn = SignInPhase.idle
  /// Play on Watch.
  let handoff = HandoffSender(to: .watch)
  @Published private(set) var sends: [Send] = [] {
    // The watch counts what is still on its way from this; progress alone
    // is the phone's business.
    didSet { if Self.songs(of: sends) != Self.songs(of: oldValue) { updateWatch() } }
  }

  // Lazy: the default session must not be touched where it is unsupported.
  private lazy var session = WCSession.default
  private let receiver = Receiver()
  private var signInDeadline: Task<Void, Never>?
  /// Transfers `cancelTransfers` ended whose finish has not come yet.
  private var cancelledTransfers: [WCSessionFileTransfer] = []
  private var settingsChanges: AnyCancellable?

  /// A watch that fails to sign in after the wrist went down cannot say so.
  private static let signInTimeout: Duration = .seconds(60)

  private init() {}

  func activate() {
    guard Self.isSupported else { return }
    session.delegate = receiver
    session.activate()
    observeSettings()
    SessionEvents.onLogout {
      WatchLink.shared.cancelSends()
      WatchLink.shared.handoff.cancel()
    }
    #if DEBUG
      runDebugLaunchActions()
    #endif
  }

  /// The watch is signed in to this phone's account.
  var isSignedIn: Bool {
    watch?.account?.key != nil && watch?.account?.key == AuthService.shared.accountKey
  }

  /// Files can go to the watch: `transferFile` on an inactive session is a
  /// programmer error.
  var canTransfer: Bool {
    Self.isSupported && session.activationState == .activated && session.isPaired
      && session.isWatchAppInstalled
  }

  // MARK: - Sign-in

  /// Signs the watch in with this phone's server, user and saved password;
  /// the watch runs its own login with them.
  func signInWatch() {
    guard session.isReachable else {
      signIn = .failed("Open Ownwave on the watch, then try again.")
      return
    }
    guard case .found(let auth) = KeychainManager.loadAuth(),
      case .found(let password) = KeychainManager.loadPassword(),
      let accountKey = AuthService.shared.accountKey
    else {
      signIn = .failed("This iPhone has no saved password to send.")
      return
    }
    signIn = .sending
    signInDeadline?.cancel()
    signInDeadline = Task {
      try? await Task.sleep(for: Self.signInTimeout)
      guard !Task.isCancelled, signIn == .sending else { return }
      signIn = .failed("The watch did not finish signing in.")
    }
    let request = Link.SignIn(
      server: UserDefaultsManager.serverBaseURL, user: auth.username, password: password,
      accountKey: accountKey)
    Task {
      do {
        answered(try await session.request(.signIn(request)))
      } catch {
        signIn = .failed(error.localizedDescription)
      }
    }
  }

  private func answered(_ reply: Link.Reply?) {
    switch reply {
    case .accepted: break
    case .alreadySignedIn:
      signInDeadline?.cancel()
      signIn = .idle
    case .otherAccount(let user, let host):
      signIn = .failed(Link.otherAccountMessage(user: user, host: host))
    // The handoff's answers are not a sign-in's.
    case .unavailable, .notSignedIn, nil: signIn = .failed("The watch did not answer.")
    }
  }

  // MARK: - Settings

  /// Sends the state again whenever one of the settings in it is written,
  /// wherever that happens. Each key on its own: the player writes other
  /// defaults every second while playing.
  private func observeSettings() {
    let defaults = UserDefaults.standard
    let keys: [KeyPath<UserDefaults, Any?>] = [
      \.shareWatchSettings, \.cellularBitRate, \.downloadBitRate, \.keepPlaying,
      \.downloadOverCellular, \.mixVariety, \.showMixReasons, \.syncQueue, \.syncSmartPlaylists,
    ]
    let writes =
      keys.map { defaults.publisher(for: $0, options: .new).map { _ in }.eraseToAnyPublisher() }
      + [
        defaults.publisher(for: \.normalizeVolume, options: .new).map { _ in }
          .eraseToAnyPublisher(),
        defaults.publisher(for: \.volumeBoost, options: .new).map { _ in }.eraseToAnyPublisher(),
      ]
    settingsChanges = Publishers.MergeMany(writes)
      .receive(on: DispatchQueue.main)
      .sink { WatchLink.shared.updateWatch() }
  }

  /// Tells the watch the phone's settings, whether to follow them, and the
  /// albums on their way.
  func updateWatch() {
    guard Self.isSupported, session.activationState == .activated, session.isWatchAppInstalled
    else { return }
    let phone = Link.PhoneState(
      share: UserDefaultsManager.shareWatchSettings,
      streamingBitRate: UserDefaultsManager.cellularBitRate,
      downloadBitRate: UserDefaultsManager.downloadBitRate,
      keepPlaying: UserDefaultsManager.keepPlaying,
      downloadOverCellular: UserDefaultsManager.downloadOverCellular,
      mixVariety: UserDefaultsManager.mixVariety.rawValue,
      showMixReasons: UserDefaultsManager.showMixReasons,
      handoff: true,
      syncQueue: UserDefaultsManager.syncQueue,
      syncSmartPlaylists: UserDefaultsManager.syncPlaylists,
      normalizeVolume: UserDefaultsManager.normalizeVolume,
      volumeBoost: UserDefaultsManager.volumeBoost,
      sending: Self.songs(of: sends))
    do {
      try session.updateApplicationContext(Link.encode(phone))
    } catch {
      RequestLog.shared.note("watch link: settings not sent: \(error.localizedDescription)")
    }
  }

  // MARK: - Handoff

  /// Whether Play on Watch can be offered: the watch is signed in to this
  /// account and takes handoffs. It also needs the watch app in front.
  var canHandOff: Bool { isSignedIn && watch?.handoff == true }

  /// Moves playback to the watch; this phone pauses once the watch plays.
  func playOnWatch() async {
    guard isAppInstalled else { return handoff.refuse("Ownwave is not on this watch.") }
    guard isSignedIn else { return handoff.refuse("Sign the watch in first.") }
    guard watch?.handoff == true else {
      return handoff.refuse("Update Ownwave on the watch first.")
    }
    guard session.isReachable else {
      return handoff.refuse("Open Ownwave on the watch, then try again.")
    }
    await handoff.send(AppModel.shared.player) { try await session.request($0) }
  }

  /// Takes playback the watch handed over; a phone woken in the background
  /// that cannot start its audio keeps the queue paused. Internal for the
  /// debug hook.
  func takeHandoff(_ handoff: Link.Handoff, reply: @escaping ([String: Any]) -> Void) {
    HandoffReceiver(player: AppModel.shared.player, here: .iPhone).take(handoff) {
      reply(Link.encode($0))
    } send: {
      WCSession.default.deliver($0)
    }
  }

  // MARK: - Sending albums

  /// Sends the album at the watch's download bitrate. The songs download
  /// here first, into an outbox of their own, so the phone's downloads and
  /// their bitrate stay as they are.
  func send(_ album: Album) {
    // The watch keeps a sent collection as an album, so playlists stay here.
    guard !album.isPlaylist else { return }
    let app = AppModel.shared
    guard let watch else { return app.show("The watch has not answered yet") }
    guard isSignedIn else { return app.show("Sign the watch in first") }
    guard !sends.contains(where: { $0.id == album.id }) else { return app.show("Already sending") }
    let kbps = Int(watch.downloadBitRate) ?? 0
    sends.append(Send(album: album, songs: max(1, album.songs.count), isPrepared: false))
    let account = AuthService.shared.accountKey
    Task {
      let songs = await CollectionDownload.songs(of: album)
      // A logout meanwhile cleared the sends; these songs are the previous
      // account's.
      guard AuthService.shared.accountKey == account else { return }
      guard !songs.isEmpty else {
        sends.removeAll { $0.id == album.id }
        return app.show("Could not send \(album.name)")
      }
      if watch.holds(album.id, songs: songs.count) {
        sends.removeAll { $0.id == album.id }
        return app.show("Already on the watch")
      }
      // Stopped meanwhile.
      guard let index = sends.firstIndex(where: { $0.id == album.id }) else { return }
      app.show("Sending \(album.name) to the watch")
      sends[index].songs = songs.count
      sends[index].isPrepared = true
      WatchSend.shared.enqueue(album, songs: songs, kbps: kbps)
    }
  }

  /// Hands a song or cover in the outbox to the watch; `WatchSend` only
  /// calls this while `canTransfer`. False when it was not handed over.
  func transfer(_ file: URL, _ info: Link.FileInfo) -> Bool {
    guard canTransfer else { return false }
    session.transferFile(file, metadata: Link.encode(info))
    RequestLog.shared.note(
      "watch link: transfer \(info.kind) \(info.song?.title ?? info.album.name)")
    return true
  }

  /// Recomputes a send's progress: its songs count once downloaded and once
  /// transferred, by the bytes sent. A transfer that just finished may still
  /// be listed.
  func updateProgress(_ collectionId: String, excluding finished: WCSessionFileTransfer? = nil) {
    guard let index = sends.firstIndex(where: { $0.id == collectionId }),
      sends[index].isPrepared
    else { return }
    let songs = sends[index].songs
    let downloading = WatchSend.shared.pending(collectionId)
    let transferring = liveTransfers.filter { transfer in
      guard transfer !== finished, let info = Self.info(of: transfer) else { return false }
      return info.collectionId == collectionId && info.kind == .song
    }
    guard
      let progress = Link.sendProgress(
        songs: songs, downloading: downloading,
        unsent: transferring.map { 1 - $0.progress.fractionCompleted })
    else {
      sends.remove(at: index)
      return
    }
    sends[index].progress = progress
  }

  /// Ends a send that cannot finish, with what is on the way.
  func failSend(_ collectionId: String) {
    if let send = sends.first(where: { $0.id == collectionId }) {
      AppModel.shared.show("Could not send \(send.album.name)")
    }
    stopSend(collectionId)
  }

  /// Ends a send and cancels what is on the way; the album can go again.
  func stopSend(_ collectionId: String) {
    RequestLog.shared.note("watch link: send of \(collectionId) ended")
    WatchSend.shared.cancel(collectionId)
    cancelTransfers { Self.info(of: $0)?.collectionId == collectionId }
    sends.removeAll { $0.id == collectionId }
  }

  /// Cancels the outstanding transfers `matching` and remembers them: their
  /// finish, which may come after the album was sent again, is no failure of
  /// that send. Cancelled ones the system no longer lists are forgotten here,
  /// so the list stays as short as what is still outstanding.
  private func cancelTransfers(matching: (WCSessionFileTransfer) -> Bool) {
    let outstanding = session.outstandingFileTransfers
    cancelledTransfers.removeAll { cancelled in !outstanding.contains { $0 === cancelled } }
    for transfer in outstanding where matching(transfer) {
      if !cancelledTransfers.contains(where: { $0 === transfer }) {
        cancelledTransfers.append(transfer)
      }
      transfer.cancel()
    }
  }

  /// What the system is still transferring, also from an earlier launch,
  /// without the transfers this app cancelled, which may stay listed until
  /// their finish comes.
  private var liveTransfers: [WCSessionFileTransfer] {
    session.outstandingFileTransfers.filter { transfer in
      !cancelledTransfers.contains { $0 === transfer }
    }
  }

  private static func songs(of sends: [Send]) -> [String: Int] {
    sends.reduce(into: [:]) { $0[$1.id] = $1.songs }
  }

  /// The files on their way: `liveTransfers`.
  var outgoing: [Link.FileInfo] {
    liveTransfers.compactMap(Self.info)
  }

  private static func info(of transfer: WCSessionFileTransfer) -> Link.FileInfo? {
    Link.decode(Link.FileInfo.self, from: transfer.file.metadata ?? [:])
  }

  private func cancelSends() {
    WatchSend.shared.cancelAll()
    cancelTransfers { _ in true }
    sends = []
  }

  // MARK: - From the receiver

  fileprivate func refresh() {
    isPaired = session.isPaired
    isAppInstalled = session.isWatchAppInstalled
    isReachable = session.isReachable
  }

  /// The watch app was installed, removed or the watch switched: what waited
  /// for the app goes now.
  fileprivate func watchStateChanged() {
    refresh()
    RequestLog.shared.note(
      "watch link: watch paired=\(isPaired) installed=\(isAppInstalled)")
    guard canTransfer else { return }
    updateWatch()
    WatchSend.shared.handOver()
  }

  fileprivate func activated() {
    refresh()
    // Empty after a switch to another watch, which must not inherit the old one's.
    watch = Link.decode(Link.WatchState.self, from: session.receivedApplicationContext)
    updateWatch()
    resumeSends()
  }

  /// Sends of an earlier launch, or of a job file `WatchSend` could read only
  /// later, go on: downloads here, transfers with the system.
  func resumeSends() {
    WatchSend.shared.handOver()
    let albums = WatchSend.shared.albums + outgoing.filter { $0.kind == .song }.map(\.album)
    for album in albums where !sends.contains(where: { $0.id == album.id }) {
      let songs =
        WatchSend.shared.songCount(album.id)
        ?? outgoing.first { $0.collectionId == album.id }?.songCount ?? 1
      sends.append(Send(album: album, songs: songs))
      updateProgress(album.id)
    }
  }

  fileprivate func received(_ context: [String: Any]) {
    guard let state = Link.decode(Link.WatchState.self, from: context) else { return }
    RequestLog.shared.note(
      "watch link: watch reports \(state.collections.count) albums, "
        + "\(state.incoming.values.reduce(0, +)) songs expected")
    watch = state
    if signIn == .sending, isSignedIn {
      signIn = .idle
      signInDeadline?.cancel()
      AppModel.shared.show("Watch signed in")
    }
  }

  fileprivate func signInFailed(_ message: String) {
    signInDeadline?.cancel()
    signIn = .failed(message)
  }

  fileprivate func transferFinished(_ transfer: WCSessionFileTransfer, error: Error?) {
    // Its outbox copy went with the send it belonged to; the file there now
    // may be a new send's.
    if let index = cancelledTransfers.firstIndex(where: { $0 === transfer }) {
      cancelledTransfers.remove(at: index)
      return
    }
    let info = Self.info(of: transfer)
    WatchSend.shared.delivered(transfer.file.fileURL)
    // A cover is a nicety; the songs decide.
    guard let info, info.kind == .song else { return }
    if let error {
      RequestLog.shared.note("watch link: transfer failed: \(error.localizedDescription)")
      return failSend(info.collectionId)
    }
    RequestLog.shared.note("watch link: delivered \(info.song?.title ?? "")")
    updateProgress(info.collectionId, excluding: transfer)
  }
}

#if DEBUG
  extension WatchLink {
    /// Stands in for a paired watch in screenshots (FLO_DEBUG_WATCH=demo);
    /// the setters are this file's.
    func showDemo(_ state: Link.WatchState?, sends: [Send]) {
      isPaired = true
      isAppInstalled = true
      isReachable = true
      watch = state
      self.sends = sends
    }
  }
#endif

/// WatchConnectivity calls in on its own queue; this forwards to the main
/// actor.
private final class Receiver: NSObject, WCSessionDelegate {
  func session(
    _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
  ) {
    RequestLog.shared.note(
      "watch link: activated \(state.rawValue) paired=\(session.isPaired) "
        + "installed=\(session.isWatchAppInstalled) "
        + "outstanding=\(session.outstandingFileTransfers.count) \(Self.sent(session))"
        + (error.map { " error=\($0.localizedDescription)" } ?? ""))
    Task { @MainActor in WatchLink.shared.activated() }
  }

  /// How far the system got with what is still outstanding, e.g. "sent=12%".
  static func sent(_ session: WCSession) -> String {
    let transfers = session.outstandingFileTransfers
    guard !transfers.isEmpty else { return "" }
    let done = transfers.reduce(0) { $0 + $1.progress.fractionCompleted } / Double(transfers.count)
    return "sent=\(Int(done * 100))%"
  }

  func sessionDidBecomeInactive(_ session: WCSession) {}

  // A switch to another watch: the new one gets a session of its own.
  func sessionDidDeactivate(_ session: WCSession) {
    session.activate()
  }

  func sessionWatchStateDidChange(_ session: WCSession) {
    Task { @MainActor in WatchLink.shared.watchStateChanged() }
  }

  func sessionReachabilityDidChange(_ session: WCSession) {
    Task { @MainActor in WatchLink.shared.refresh() }
  }

  func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
    Task { @MainActor in WatchLink.shared.received(context) }
  }

  func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
    switch Link.decode(Link.Message.self, from: message) {
    case .signInFailed(let text):
      Task { @MainActor in WatchLink.shared.signInFailed(text) }
    case .handoffResult(let id, let result):
      Task { @MainActor in WatchLink.shared.handoff.received(id: id, result: result) }
    default: break
    }
  }

  /// A handoff result the watch could not send as a message.
  func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
    self.session(session, didReceiveMessage: userInfo)
  }

  func session(
    _ session: WCSession, didReceiveMessage message: [String: Any],
    replyHandler: @escaping ([String: Any]) -> Void
  ) {
    guard case .play(let handoff) = Link.decode(Link.Message.self, from: message) else {
      return replyHandler([:])
    }
    Task { @MainActor in WatchLink.shared.takeHandoff(handoff, reply: replyHandler) }
  }

  func session(
    _ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?
  ) {
    Task { @MainActor in WatchLink.shared.transferFinished(fileTransfer, error: error) }
  }
}
