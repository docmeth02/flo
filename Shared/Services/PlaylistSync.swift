//
//  PlaylistSync.swift
//  Ownwave
//

import Combine
import Foundation

/// Brings the download of a playlist in step with the songs the server now
/// lists for it: on its Update, after a change to it made on this device,
/// and once a day by itself while `UserDefaultsManager.syncPlaylists` is on.
///
/// Nothing is removed before its replacement is here. An update keeps the
/// server's list as the playlist's target, queues the songs missing from the
/// device, and only when every song of the target has its file in the
/// playlist's own folder are the other songs removed. A song that fails for
/// good therefore leaves the download as it was. A list that could not be
/// asked for changes nothing, and neither does one that came back empty,
/// unless it is a playlist of picked songs whose update the user asked for:
/// then they took its songs out. Of a list that lost much of the download
/// the daily run takes only the new songs, and leaves the rest to the
/// playlist's Update, which its screen then offers.
@MainActor final class PlaylistSync: ObservableObject {
  static let shared: PlaylistSync = .init(
    store: JSONFile(
      fileURL: URL.applicationSupportDirectory.appendingPathComponent("playlist-sync.json"),
      label: "playlist sync", empty: State(),
      // Read on a background launch that hands over finished downloads.
      options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]),
    environment: .live)

  /// What is kept on disk, per account: downloads are shared by the accounts
  /// of a device, and one account's list must not prune what another put
  /// there.
  struct State: Codable, Equatable {
    struct Account: Codable, Equatable {
      /// The playlists this account downloaded, updated or changed here: the
      /// only ones the daily run touches.
      var enrolled: Set<String> = []
      /// When the daily run last had the server's answer for every playlist.
      var checkedAt: Date?
      /// When the daily run last started, whether or not it got that answer.
      var triedAt: Date?
      /// The media ids, in the server's order and as often as it lists
      /// them, each update works towards, by playlist id.
      var targets: [String: [String]] = [:]
    }

    var accounts: [String: Account] = [:]
  }

  /// What the sync asks of the rest of the engine, so tests can stand in.
  struct Environment {
    var account: () -> String?
    var canReachServer: () -> Bool
    var isEnabled: () -> Bool
    var isInFront: () -> Bool
    var playlists: () async throws -> [Playlist]
    var songs: (_ playlistId: String) async throws -> [Song]
    var hasDownload: (_ playlistId: String) -> Bool
    /// Whether songs of the playlist are still on their way: queued,
    /// downloading or waiting for a retry, not failed for good.
    var isArriving: (_ playlistId: String) -> Bool
    /// Media ids of the playlist's songs whose files are on the device.
    var stored: (_ playlistId: String) -> Set<String>
    /// Queues the songs missing here and drops the jobs of all others.
    var queue: (_ playlist: Playlist, _ songs: [Song]) -> Void
    /// Queues the songs missing here, leaving the other jobs and the
    /// download's order alone.
    var add: (_ playlist: Playlist, _ songs: [Song]) -> Void
    /// Removes the playlist's songs outside `keeping` and orders the rest;
    /// with nothing to keep, the whole download.
    var remove: (_ playlistId: String, _ keeping: Set<String>, _ order: [String]) throws -> Void
    /// The media id of the song in the player, playing or waiting there,
    /// whose file stays for now; nil for none. Throws while it cannot be told.
    var playing: () throws -> String?
    var now: () -> Date
    /// How long the daily run waits, so the plays, likes and ratings still
    /// to be sent reach the server before it builds its lists.
    var settleDelay: Duration
  }

  enum Outcome: Equatable {
    /// Songs are on their way; the rest follows when they are here.
    case started
    /// Songs that left the playlist were removed; none was missing.
    case updated
    case upToDate
    /// The server could not be asked.
    case unavailable
    /// No song matches now: the download is kept as it is.
    case empty
    /// The target could not be kept on disk, so nothing was started.
    case notSaved
    /// Nothing to do: no downloaded playlist, or a logout, a removal or a
    /// newer update meanwhile.
    case superseded
    /// The daily run's list lost much of the download: only the songs it
    /// adds are on their way, nothing is removed, and an update under way
    /// goes on.
    case kept

    /// What its screen tells the user, nil for nothing.
    var message: String? {
      switch self {
      case .started: "Updating the download"
      case .updated: "Download updated"
      case .upToDate: "Already up to date"
      case .unavailable: .notAvailableOffline
      case .empty: "No songs match now"
      case .notSaved: "Could not start the update"
      case .superseded, .kept: nil
      }
    }
  }

  /// What a downloaded playlist's screen says about its download.
  enum Notice: Equatable {
    /// The songs of an update are arriving.
    case updating
    /// It differs from the server's list: its Update is offered.
    case differs(Drift)
  }

  /// How a download differs from the server's list.
  struct Drift: Equatable {
    /// Songs the list has that the download lacks.
    let new: Int
    /// Songs the download has that left the list.
    let gone: Int

    /// The list has no songs at all.
    let isEmptied: Bool

    var isEmpty: Bool { new == 0 && gone == 0 }

    /// "3 new · 2 no longer match" for a smart playlist, "3 new · 2
    /// removed" for one of picked songs, without a side that is zero; "All
    /// songs removed" for a list without songs.
    func text(isSmart: Bool) -> String {
      if isEmptied { return "All songs removed" }
      let left = isSmart ? "no longer \(gone == 1 ? "matches" : "match")" : "removed"
      return [new > 0 ? "\(new) new" : nil, gone > 0 ? "\(gone) \(left)" : nil]
        .compactMap { $0 }.joined(separator: " · ")
    }

    /// `server` are the list's media ids, `here` the download's; a song the
    /// list holds twice counts once.
    init(server: [String], here: Set<String>) {
      let listed = Set(server)
      new = listed.subtracting(here).count
      gone = here.subtracting(listed).count
      isEmptied = server.isEmpty
    }
  }

  static let checkInterval: TimeInterval = 24 * 60 * 60
  /// How long a daily run that did not get every answer waits to try again.
  static let retryInterval: TimeInterval = 60 * 60
  /// The share of a download's songs the daily run's list must still hold to
  /// be taken whole: a server that lost sight of some of its files lists
  /// fewer.
  static let dailyListShare = 0.75

  /// What started an update, which decides the lists it takes.
  enum Trigger {
    /// The playlist's Update, or a change to its songs made on this device.
    case update
    /// A Download or Try again of a playlist with songs here.
    case download
    /// The daily run.
    case daily
  }

  /// The playlists of the account signed in whose update is still arriving.
  @Published private(set) var pending: Set<String> = []
  /// The playlists whose update has everything but waits for the song in
  /// the player to let go of a file that left, with that song's media id:
  /// done as far as a screen shows.
  private var heldByPlayback: [String: String] = [:]

  private let store: JSONFile<State>
  private let environment: Environment
  private var state = State()
  /// False while the file is there but cannot be read (a launch before the
  /// device was first unlocked): nothing is started or removed then.
  private var stateKnown = false
  /// Bumped per playlist by every update and by what ends one, so an answer
  /// that comes late does nothing.
  private var generations: [String: Int] = [:]
  /// A daily run is waiting or under way.
  private(set) var isChecking = false
  private var observers: Set<AnyCancellable> = []
  /// The app's player once it exists, whose song the live `playing` answers.
  fileprivate weak var player: PlayerViewModel?
  private var songChanges: AnyCancellable?

  init(store: JSONFile<State>, environment: Environment) {
    self.store = store
    self.environment = environment
    loadState()
  }

  /// Follows the downloads, the app's activations and the account. Called
  /// once at launch.
  func start() {
    let center = NotificationCenter.default
    let session = DownloadSession.shared
    session.downloadFinished.sink { [weak self] id in self?.settle(id) }.store(in: &observers)
    // A song that failed for good ends its update without a finished download.
    session.$jobs.map { jobs in Set(jobs.filter { !$0.failed }.map(\.collectionId)) }
      .removeDuplicates().receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.settleAll() }.store(in: &observers)
    // A download removed, or all of them: its update and enrolment go too.
    session.downloadsRemoved.sink { [weak self] in self?.forgetRemoved() }.store(in: &observers)
    let wake: @MainActor () -> Void = { [weak self] in
      self?.settleAll()
      self?.checkIfDue()
    }
    for name: Notification.Name in [AppPlatform.didBecomeActive, .networkBecameOnline] {
      center.publisher(for: name).receive(on: DispatchQueue.main)
        .sink { _ in wake() }.store(in: &observers)
    }
    SessionEvents.onLogin(wake)
    // The logout cancelled every download, so no target can still arrive.
    SessionEvents.onLogout { [weak self] in self?.dropTargets() }
    settleAll()
    #if DEBUG
      runDebugActions()
    #endif
  }

  /// Follows `player`, the app's one: a file an update left for its song
  /// goes when another song takes its place. Again for the same player
  /// changes nothing.
  func attach(_ player: PlayerViewModel) {
    guard player !== self.player else { return }
    self.player = player
    // Its song is the row of `queue` at `activeQueueIdx`, so these two tell
    // every change of it: another song, a new queue, the queue cleared at a
    // logout. Both publish before they change, and a new queue sets one
    // after the other, so the song is asked for a turn later.
    songChanges = player.$queue.map { _ in () }
      .merge(with: player.$activeQueueIdx.map { _ in () })
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.playbackMoved() }
  }

  // MARK: - Update

  /// Marks a playlist this account downloads as one the daily run follows.
  func enrol(_ playlistId: String) {
    guard loadState(), let account = environment.account() else { return }
    guard state.accounts[account, default: .init()].enrolled.insert(playlistId).inserted else {
      return
    }
    save()
  }

  /// Asks the server for the playlist's songs and starts bringing its
  /// download to them. A list without songs empties only a playlist of
  /// picked songs whose Update the user asked for: rules that match nothing
  /// for a while, or a server that lost sight of its files, would otherwise
  /// empty a download nobody meant to empty. For the same reason the daily
  /// run takes only the new songs of a list that lost much of the download;
  /// one of as many other songs, as a day's random pick, it takes whole.
  @discardableResult
  func update(_ playlist: Playlist, by trigger: Trigger = .update) async -> Outcome {
    let id = playlist.id
    guard environment.hasDownload(id) else { return .superseded }
    guard loadState(), let account = environment.account(), environment.canReachServer() else {
      return .unavailable
    }
    let generation = bump(id)
    let listed = await Result { try await self.environment.songs(id) }
    // A logout, a newer update, or its download removed meanwhile.
    guard environment.account() == account, generations[id] == generation,
      environment.hasDownload(id)
    else { return .superseded }
    guard case .success(let songs) = listed else { return .unavailable }
    guard !songs.isEmpty || (trigger == .update && !playlist.isSmart) else {
      // An earlier update's target must not remove songs after this answer.
      drop(id, of: account)
      return .empty
    }

    let target = songs.map(\.mediaFileId)
    if trigger == .daily {
      let listed = Set(target)
      let here = environment.stored(id)
      if Double(listed.count) < Double(here.count) * Self.dailyListShare {
        RequestLog.shared.note(
          "playlist sync: \(playlist.name) lists \(listed.count) songs, \(here.count) here, "
            + "only new ones taken")
        // No target: nothing is removed or reordered for this list.
        if !listed.isSubset(of: here) { environment.add(playlist, songs) }
        return .kept
      }
    }
    // A new target is no longer the one that only waited for playback.
    let wasHeld = heldByPlayback.removeValue(forKey: id) != nil
    state.accounts[account, default: .init()].targets[id] = target
    state.accounts[account, default: .init()].enrolled.insert(id)
    // Not kept, the target could not survive a relaunch, and the songs
    // queued for it would arrive with nothing to remove the others.
    guard save() else {
      state.accounts[account]?.targets[id] = nil
      publishPending()
      return .notSaved
    }
    publishPending()

    let drift = difference(server: target, here: environment.stored(id), wasHeld: wasHeld)
    RequestLog.shared.note(
      "playlist sync: \(playlist.name) new=\(drift.new) gone=\(drift.gone)")
    environment.queue(playlist, songs)
    settle(id)
    if isPending(id) { return .started }
    return drift.isEmpty ? .upToDate : .updated
  }

  /// Ends the playlist's update and stops following it, as its Cancel and
  /// the removal of its download do. Its songs on the device stay.
  func stop(_ playlistId: String) {
    bump(playlistId)
    heldByPlayback[playlistId] = nil
    guard loadState() else { return }
    var changed = false
    for account in state.accounts.keys {
      if state.accounts[account]?.targets.removeValue(forKey: playlistId) != nil { changed = true }
      if state.accounts[account]?.enrolled.remove(playlistId) != nil { changed = true }
    }
    if changed { save() }
    publishPending()
  }

  func isPending(_ playlistId: String) -> Bool { pending.contains(playlistId) }

  /// What the playlist's screen says of its download: `listed` are the songs
  /// the server gave it (nil while it has not), `here` the media ids of its
  /// download. Nothing without a download, during a first download, and
  /// for a smart playlist's list without songs, which an update would leave
  /// alone. A song that failed for good ends the wait, so the Update asks
  /// again.
  func notice(
    for playlistId: String, isSmart: Bool, listed: [Song]?, here: Set<String>,
    status: DownloadSession.Status
  ) -> Notice? {
    guard !here.isEmpty else { return nil }
    if isPending(playlistId), status != .failed { return .updating }
    guard status == .idle || status == .failed, let listed, !(isSmart && listed.isEmpty) else {
      return nil
    }
    let drift = difference(
      server: listed.map(\.mediaFileId), here: here, wasHeld: heldByPlayback[playlistId] != nil)
    return drift.isEmpty ? nil : .differs(drift)
  }

  /// How a download (`here`) differs from the list. The song an update left
  /// for playback (`wasHeld`) is no news: it goes by itself when another
  /// song takes its place.
  private func difference(server: [String], here: Set<String>, wasHeld: Bool) -> Drift {
    var here = here
    if wasHeld, let playing = try? environment.playing(), !server.contains(playing) {
      here.remove(playing)
    }
    return Drift(server: server, here: here)
  }

  // MARK: - Settling

  /// Removes the songs that left the playlist once every song of its target
  /// is on the device. Run whenever that may have become true.
  func settle(_ id: String) {
    guard loadState(), let account = environment.account(),
      let target = state.accounts[account]?.targets[id]
    else { return }
    // Nothing is left to do for it until another song takes that one's place.
    if let held = heldByPlayback[id], held == (try? environment.playing()) { return }
    var keeping = Set(target)
    let stored = environment.stored(id)
    guard keeping.isSubset(of: stored) else {
      // Nothing more is coming: the update ends with the download as it is.
      if !environment.isArriving(id) { drop(id, of: account) }
      return
    }
    let inPlayer: String?
    do {
      inPlayer = try environment.playing()
    } catch {
      // Any of the files may be the one in use: none goes in this pass.
      return RequestLog.shared.note("playlist sync: songs kept, the queue was not read: \(error)")
    }
    // Its file stays in use, and the update stays open until it can go too.
    let playing = inPlayer.flatMap { stored.contains($0) ? $0 : nil }
    let waitsForPlayback = playing.map { keeping.insert($0).inserted } ?? false
    do {
      try environment.remove(id, keeping, target)
    } catch {
      // The target stays and the removal is tried again at the next settle.
      return RequestLog.shared.note("playlist sync: songs not removed: \(error)")
    }
    guard waitsForPlayback else { return drop(id, of: account) }
    heldByPlayback[id] = playing
    publishPending()
  }

  /// Another song is in the player: a file an update left for the one before
  /// can go now.
  func playbackMoved() {
    if !heldByPlayback.isEmpty { settleAll() }
  }

  private func drop(_ id: String, of account: String) {
    heldByPlayback[id] = nil
    guard state.accounts[account]?.targets.removeValue(forKey: id) != nil else { return }
    save()
    publishPending()
  }

  func settleAll() {
    guard loadState(), let account = environment.account() else { return }
    for id in state.accounts[account]?.targets.keys.sorted() ?? [] { settle(id) }
    publishPending()
  }

  /// Stops following every playlist whose download is gone.
  func forgetRemoved() {
    guard loadState() else { return }
    let ids = state.accounts.values.reduce(into: Set<String>()) {
      $0.formUnion($1.enrolled)
      $0.formUnion($1.targets.keys)
    }
    for id in ids where !environment.hasDownload(id) { stop(id) }
  }

  /// Ends every update, whichever account started it; the playlists stay
  /// enrolled.
  func dropTargets() {
    for id in generations.keys { bump(id) }
    heldByPlayback = [:]
    guard loadState() else { return }
    for account in state.accounts.keys { state.accounts[account]?.targets = [:] }
    save()
    publishPending()
  }

  // MARK: - The daily run

  /// Starts the daily run when it is due: the setting on, the app in front,
  /// the server reachable, the last complete run a day ago and the last
  /// attempt an hour ago.
  func checkIfDue() {
    guard !isChecking, dueAccount != nil else { return }
    isChecking = true
    Task {
      try? await Task.sleep(for: environment.settleDelay)
      // Whoever is signed in now, and only if it still holds.
      if let account = dueAccount { await check(account) }
      isChecking = false
    }
  }

  /// The account whose daily run is due now.
  private var dueAccount: String? {
    guard environment.isEnabled(), environment.isInFront(), environment.canReachServer(),
      loadState(), let account = environment.account(),
      let known = state.accounts[account], !known.enrolled.isEmpty,
      environment.now().timeIntervalSince(known.checkedAt ?? .distantPast) >= Self.checkInterval,
      environment.now().timeIntervalSince(known.triedAt ?? .distantPast) >= Self.retryInterval
    else { return nil }
    return account
  }

  /// Updates every enrolled playlist that is still downloaded and still on
  /// the server, one after another. A playlist the server no longer lists
  /// keeps its download as it is. The day starts over only
  /// when the server answered for all of them; until then the run is tried
  /// again an hour later, so one playlist that cannot be read holds no other
  /// back and does not ask the server at every activation.
  func check(_ account: String) async {
    state.accounts[account]?.triedAt = environment.now()
    save()
    let playlists: [Playlist]
    do {
      playlists = try await environment.playlists()
    } catch {
      return RequestLog.shared.note(
        "playlist sync: playlists not read: \(error.localizedDescription)")
    }
    guard environment.account() == account else { return }
    var answered = true
    for id in state.accounts[account]?.enrolled.sorted() ?? [] {
      guard let playlist = playlists.first(where: { $0.id == id }), environment.hasDownload(id)
      else { continue }
      let outcome = await update(playlist, by: .daily)
      guard environment.account() == account else { return }
      if outcome == .unavailable || outcome == .notSaved { answered = false }
    }
    guard answered else { return }
    state.accounts[account]?.checkedAt = environment.now()
    save()
  }

  // MARK: - State

  @discardableResult private func bump(_ id: String) -> Int {
    generations[id, default: 0] += 1
    return generations[id, default: 0]
  }

  @discardableResult private func loadState() -> Bool {
    if stateKnown { return true }
    guard let stored = try? store.read() else { return false }
    state = stored
    stateKnown = true
    publishPending()
    return true
  }

  @discardableResult private func save() -> Bool {
    store.save(state)
  }

  private func publishPending() {
    let targets = environment.account().flatMap { state.accounts[$0]?.targets.keys }.map(Set.init)
    let ids = (targets ?? []).subtracting(heldByPlayback.keys)
    if ids != pending { pending = ids }
  }
}

extension PlaylistSync.Environment {
  @MainActor static let live = Self(
    account: { AuthService.shared.accountKey },
    canReachServer: { ConnectivityMonitor.shared.canReachServer },
    isEnabled: { UserDefaultsManager.syncPlaylists },
    isInFront: { !AppPlatform.isInBackground },
    playlists: { try await LibraryAPI.getPlaylists() },
    songs: { try await LibraryAPI.getSongsByPlaylist(id: $0) },
    hasDownload: { DownloadStore.hasRecord(collectionId: $0) },
    isArriving: { DownloadSession.shared.isDownloading(collectionId: $0) },
    stored: { DownloadStore.storedMediaFileIds(collectionId: $0) },
    queue: { playlist, songs in
      // Renamed on another device since it was downloaded.
      DownloadStore.saveAlbum(Album(from: playlist))
      // A row without its file would count as here and never download.
      DownloadStore.dropRowsWithoutFiles(collectionId: playlist.id)
      let wanted = Set(songs.map(\.mediaFileId))
      DownloadSession.shared.cancel(collectionId: playlist.id, keeping: wanted)
      // Nothing missing: no record, cover or job needs writing again.
      guard !wanted.isSubset(of: DownloadStore.downloadedMediaFileIds(collectionId: playlist.id))
      else { return }
      var listed = playlist
      listed.songs = songs
      DownloadSession.shared.enqueue(listed, complete: true)
    },
    add: { playlist, songs in
      var listed = playlist
      listed.songs = songs
      // Not the whole list as far as the download goes: no order is written.
      DownloadSession.shared.enqueue(listed)
    },
    remove: { id, keeping, order in
      // Nothing of it is wanted: the download goes whole, record and cover.
      guard !keeping.isEmpty else { return try DownloadStore.removeDownloadedCollection(id: id) }
      if try DownloadStore.removeSongs(collectionId: id, keeping: keeping) {
        // Its mosaic is of the albums it holds now.
        DownloadSession.downloadCover(
          artId: CollectionDownload.coverArtId(for: id, isPlaylist: true), as: id)
      }
      DownloadStore.setPlaylistPositions(playlistId: id, order: order)
    },
    playing: {
      // A restored queue's song too, which Play starts from its file. While
      // the player holds none, or does not exist yet (a launch in the
      // background, or its first moments), the stored queue's, which the next
      // player restores.
      guard let song = PlaylistSync.shared.player?.nowPlaying else {
        return try PlayerViewModel.storedSongId()
      }
      return song.isLiveRadio ? nil : song.id
    },
    now: Date.init,
    settleDelay: .seconds(5))
}
