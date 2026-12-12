//
//  PlayerViewModel.swift
//  Ownwave
//

import AVFoundation
import Combine
import MediaPlayer

/// The values that change every second while playing, apart from the view
/// model so that only the views showing them redraw that often.
final class PlayerClock: ObservableObject {
  @Published var progress: Double = 0.0

  var clampedProgress: Double { progress.isFinite ? min(max(progress, 0), 1) : 0 }
}

class PlayerViewModel: ObservableObject {
  var player: AVPlayer? {
    didSet {
      observeBuffering()
      applyLoudness()
    }
  }
  var playerItem: AVPlayerItem?
  var timeObserverToken: Any?

  @Published var queue: [QueueEntity] = []
  @Published var playbackMode = PlaybackMode.defaultPlayback

  @Published var activeQueueIdx: Int = 0

  @Published var isMediaFailed: Bool = false
  @Published var isMediaLoading: Bool = false
  /// AVPlayer is waiting for data before it can play, as at the start of a
  /// song after a skip; isMediaLoading only covers the time until the item
  /// exists.
  @Published var isBuffering = false
  /// The server is out of reach: the song keeps its position and stays
  /// wanted (isPlaying) until it can load again.
  @Published private(set) var isWaitingForConnection = false
  /// The song is not on the device and streaming is switched off on this
  /// network (the phone on cellular); it waits paused.
  @Published var isStreamingBlocked = false
  @Published var isShuffling: Bool = false
  @Published var isPlaying: Bool = false

  let clock = PlayerClock()
  var progress: Double {
    get { clock.progress }
    set { clock.progress = newValue }
  }
  /// The now playing cover, resolved once per song rather than on every redraw.
  @Published var coverArt: String = ""

  /// The heart: StarStore's edits over the server's star for the song.
  @Published var isStarred: Bool = false
  // The server's star for the current song, looked up once per song.
  var serverStarred = false
  // That lookup failed; announcing the song asks again.
  var starLookupFailed = false
  // Bumped by every lookup; an older answer, even for the same song, is stale.
  var starLookup = 0
  private var starObservation: AnyCancellable?
  var resumeAfterInterruption = false
  // A start the system may still interrupt while it sets up the output. On
  // watchOS 26 the activation succeeds without an output; the speaker or the
  // headphones are only brought up once the player renders, and bringing them
  // up interrupts the session (reason default) without ever ending the
  // interruption. Those interruptions keep the start, which resumes once the
  // route has settled, at most `maxSettleResumes` times. Over once the player
  // has played `startHeardAfter` seconds into an output, or by a pause.
  // The setup can also interrupt before the activation has answered, while
  // isPlaying is not set yet; that start is kept too.
  struct PendingStart {
    var resumes = 0
    var played: Double = 0
    // From play() until its activation answers, or a stop drops it.
    var isActivating = true
    var interruptedWhileActivating = false
  }
  var pendingStart: PendingStart?
  var settleWork: DispatchWorkItem?
  static let settleDelay: TimeInterval = 1.5
  static let maxSettleResumes = 3
  static let startHeardAfter: Double = 3
  var accessLogObservation: AnyCancellable?
  var loadedRangesObservation: AnyCancellable?
  // When the current transcode last received data.
  var bufferGrewAt: Date?

  var hasQualified: Bool = false
  var isFinished: Bool = false
  var isAutoContinuing: Bool = false
  /// The item the queue ran out after, which Keep Playing's continuation
  /// follows. Play leaves it alone: it would start an ended song.
  weak var continuationAfter: AVPlayerItem?
  /// The `playGeneration` the continuation being built starts under; any
  /// play, pause or stop since means the user took over.
  var continuationGeneration = 0
  var totalDuration: Double = 0.0
  var playerItemObservation: AnyCancellable?
  var bufferingObservation: AnyCancellable?
  var playbackEndObservation: AnyCancellable?
  var interruptionObservation = Set<AnyCancellable>()
  private var reachabilityObservation: AnyCancellable?
  private var loudnessObservation = Set<AnyCancellable>()
  var modeObservation: AnyCancellable?
  // The stored order while shuffling (`queue` is the play order), else empty.
  var unshuffledQueue: [QueueEntity] = []

  private var hasTriggeredCache: Bool = false
  // Audible playback of the current item; unlike the playhead position,
  // seeking cannot inflate or erase it.
  private(set) var secondsListened: Double = 0
  /// The song handed over to the other device, which counts it from the
  /// handover on; this one stops counting it (PlayerViewModel+Adoption).
  var handedOffSongId: String?
  /// The user skipped since the last handoff, which moves no start
  /// generation; a late `.started` must not pause the song skipped to.
  var skippedSinceHandOff = false
  /// An adopted start whose outcome a handoff waits for.
  var startWatch: StartWatch?
  /// What the queue sync goes by: the player says when the queue changed,
  /// when it was heard further, when it paused, and when it matches what
  /// another device or the server holds.
  enum QueueEvent { case changed, advanced, paused, synced }
  let queueEvents = PassthroughSubject<QueueEvent, Never>()
  private(set) var lastObservedTime: Double = 0
  private(set) var playGeneration: Int = 0
  var consecutiveFailures: Int = 0
  static let maxConsecutiveFailures = 3
  // Long enough for a slow cellular start, short enough not to feel stuck.
  static let loadTimeout: TimeInterval = 20
  var loadWatchdog: DispatchWorkItem?
  // A remote song waiting for data mid-song gets this long before it is
  // reloaded where it stopped; a hanging connection never fails the item.
  static let stallTimeout: TimeInterval = 15
  var stallDeadline: DispatchWorkItem?
  // Bumped whenever a no-progress check in flight no longer applies.
  var noProgressCheck = 0
  // The current item has played; before that the load watchdog guards it.
  var itemHasPlayed = false
  // Behind isWaitingForConnection: when the wait began, its probe timer and
  // whether a load is under way.
  struct ConnectionWait {
    let since: Date
    let timer: Timer
    var isReloading = false
    /// The load a reachable probe started; it failing too means the server
    /// answers but not for this song.
    var probedLoad: Int?
  }
  var connectionWait: ConnectionWait? {
    didSet {
      let waiting = connectionWait != nil
      if waiting != isWaitingForConnection { isWaitingForConnection = waiting }
    }
  }
  static let connectionProbeInterval: TimeInterval = 30
  static let connectionWaitLimit: TimeInterval = 5 * 60
  var playbackFailureObservation: AnyCancellable?
  private var needsNowPlayingAnnouncement = false
  // The song whose failed item Play already reloaded once; a second failure
  // goes through the capped skip instead of reloading again. Cleared once the
  // song plays.
  var reloadedFailedTrackId: String?
  var radioURL: URL?
  // The item whose failure was already counted; KVO, the failure notification
  // and Play can all report the same one.
  weak var countedFailedItem: AVPlayerItem?
  // Track seconds at the current item's time 0; above 0 only for a transcode
  // the server started mid-track.
  var streamOffset: Double = 0
  // Where Play starts the song while no item is attached (restored queue,
  // stop, a load still waiting for its stream source).
  var pendingStartPosition: Double = 0
  /// Where a song loaded again picks up: where it broke once it was under way,
  /// else where it was meant to begin, so one that barely started starts over.
  var resumePosition: Double {
    lastObservedTime > 5 ? floor(lastObservedTime) : pendingStartPosition
  }
  var currentSourceIsRemote = false
  var currentSourceIsTranscoded = false
  // Listening time at the last mid-song resume; a stream that breaks again
  // before 30 s more were heard is skipped rather than resumed over and over.
  // Listening time, not position: a seek back must not block the next resume.
  var resumedAtListened: Double?
  // The song whose stream was asked for a second time after failing before it
  // got going, or that streams because its cached copy could not be read;
  // unlike reloadedFailedTrackId it survives the new item playing,
  // so a stream that keeps dying right after its start is not reloaded
  // forever.
  var restartedTrackId: String?
  // Bumped whenever the item is detached; a stream source resolved for an
  // older load is dropped. playGeneration moves with play/pause and cannot
  // tell.
  var loadGeneration = 0
  // The listening session Keep Playing continues: when it began, the last
  // song heard out (never a skip) and the genres the first such song set.
  var sessionStartedAt: Date?
  private var lastPlaybackAt: Date?
  var lastAcceptedSong: (id: String, artist: String, albumId: String)?
  var anchorGenres: Set<String> = []
  private static let sessionTimeout: TimeInterval = 30 * 60
  private var ratingObservation: AnyCancellable?
  private var avoidObservation: AnyCancellable?
  /// Bumped whenever the user starts something new, pauses or hands the
  /// queue over; a mix built in the meantime is stale.
  private(set) var startGeneration = 0
  /// Bumped once a queue the user started is in place (a collection, a
  /// station, a queue from the other device), by a song picked in the queue
  /// and by a logout; not by a pause, a start whose queue could not be
  /// saved, a song that ends on its own or Keep Playing.
  var userStarts = 0
  /// Bumped by every new queue; edits and picks within one leave it alone.
  private(set) var queueReplacements = 0
  @Published private(set) var isGeneratingMix = false

  /// The queue entry in the player, nil while the queue is empty.
  var nowPlaying: QueueEntity? {
    queue.indices.contains(activeQueueIdx) ? queue[activeQueueIdx] : nil
  }

  var isLiveRadio: Bool { nowPlaying?.isLiveRadio ?? false }

  /// The rows after the current one, in play order, as the screens list
  /// them; what plays next under repeat is `upcomingQueueIndices`.
  var upNext: ArraySlice<QueueEntity> { queue.dropFirst(activeQueueIdx + 1) }

  let environment: Environment

  init(environment: Environment = .live) {
    self.environment = environment
    self.player = AVPlayer()
    // Property observers do not run for assignments in init.
    observeBuffering()
    observeSystem()
    restoreQueue()
    if environment.registersRemoteCommands { self.setupRemoteCommandCenter() }
    observeStores()

    #if DEBUG
      if environment.runsDebugActions { runDebugLaunchActions() }
    #endif
  }

  /// Follows interruptions and route changes, the logout, the server coming
  /// back and what changes the level a song plays at.
  private func observeSystem() {
    self.observeInterruptionNotifications()

    SessionEvents.onLogout { [weak self] in self?.clearForLogout() }

    // Every successful probe republishes true; a heart lookup skipped offline
    // is made, a song waiting for the server reloads, and a pre-cache that
    // failed while it was gone gets another go.
    reachabilityObservation = environment.reachability.reachable()
      .filter { $0 }
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        MainActor.assumeIsolated { self.loadStarred(refresh: true) }
        guard self.isPlaying else { return }
        self.reloadAfterConnectionWait()
        self.precacheUpcoming()
      }

    // "Normalize volume" changes the song in the player at once, as do gains
    // that arrive for it. Turned on, it gets the gains as the server has
    // them now.
    Loudness.shared.changes
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.applyLoudness() }
      .store(in: &loudnessObservation)
    UserDefaults.standard.publisher(for: \.normalizeVolume)
      .removeDuplicates()
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] isOn in
        self?.applyLoudness()
        guard isOn else { return }
        Task(priority: .utility) { _ = await SmartPlaybackService.shared.syncSongLibrary() }
      }
      .store(in: &loudnessObservation)
  }

  /// Puts the stored queue back in the player, paused at its song and
  /// position; a station's is forgotten and one that cannot be read waits.
  private func restoreQueue() {
    let storedRows: [QueueEntity]?
    do {
      storedRows = try environment.queueStore().fetchQueue()
    } catch {
      RequestLog.shared.note("queue not read: \(error.localizedDescription)")
      storedRows = nil
    }
    let lastPlayData = storedRows ?? []
    // The index is stored just after the queue: a kill in between can leave
    // the index of a longer queue, with the position and listening time of
    // its song. The queue is kept and restored at its last song, from the
    // start.
    let queueActiveIdx = Self.storedIndex(
      environment.defaults.queueActiveIdx, rows: lastPlayData.count)
    if queueActiveIdx != environment.defaults.queueActiveIdx {
      environment.defaults.queueActiveIdx = queueActiveIdx
      resetNowPlayingDefaults()
    }

    // A radio station stays in the stored queue while it plays (its object
    // must stay alive for isLiveRadio and the metadata), but a live stream is
    // not something to resume at launch.
    let isRadioQueue = lastPlayData.first?.isLiveRadio ?? false

    switch Self.storedQueue(
      rows: storedRows?.count, isRadio: isRadioQueue,
      volatileStore: environment.isVolatileStore())
    {
    case .restore:
      self.progress = environment.defaults.nowPlayingProgress
      self.playbackMode = environment.defaults.playbackMode
      // A queue shuffled in the player goes on in the order it was heard in;
      // the stored queue keeps the original order.
      let restored = Self.restoredOrder(
        rows: lastPlayData.count, activeIndex: queueActiveIdx,
        shuffleOrder: environment.defaults.shuffleOrder)
      self.replaceQueue(
        restored.order?.map { lastPlayData[$0] } ?? lastPlayData, at: restored.index,
        unshuffled: restored.order == nil ? [] : lastPlayData)
      self.setNowPlaying(playAudio: false)
      // A song that already counted must not count again after a relaunch,
      // and one that did not yet keeps the listening time it had.
      self.hasQualified = environment.defaults.nowPlayingQualified
      self.secondsListened = environment.defaults.nowPlayingListened
      debugLog(
        "restored \(self.nowPlaying?.id ?? "") qualified=\(self.hasQualified) "
          + "listened=\(Int(self.secondsListened))s")
    case .clear:
      environment.defaults.removeObject(key: UserDefaultsKeys.queueActiveIdx)
      resetNowPlayingDefaults()
      environment.defaults.shuffleOrder = nil
      environment.queueStore().clearQueue()
    case .keep:
      break
    }
  }

  private func observeStores() {
    // Like and dislike follow the rating and the heart the star, wherever
    // they were changed.
    Task { @MainActor [weak self] in
      self?.ratingObservation = RatingStore.shared.$ratings
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.updateRatingCommands() }
      // Avoiding the song playing, or its artist, skips it, wherever it was
      // avoided on this device; a paused song stays paused.
      self?.avoidObservation = RatingStore.shared.avoided
        .sink { [weak self] id in
          guard let self, self.isPlaying, !self.isLiveRadio,
            id == self.nowPlayingId || id == self.environment.siriTarget.current()?.artistId
          else { return }
          self.nextSong(userInitiated: true, leaving: true)
        }
      self?.starObservation = StarStore.shared.$stars
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.updateHeart() }
    }
  }

  /// What a launch does with the stored queue and its position, shuffle
  /// order and listening, kept apart in the defaults.
  enum StoredQueue: Equatable {
    case restore
    /// There is none, or it is a station, which is not resumed.
    case clear
    /// It could not be read (a failed fetch, or the memory store the app
    /// falls back to when its store cannot be opened); it waits untouched
    /// for a launch that can read it.
    case keep
  }

  /// `rows` is nil when the fetch failed.
  static func storedQueue(rows: Int?, isRadio: Bool, volatileStore: Bool) -> StoredQueue {
    guard let rows, !volatileStore else { return .keep }
    return rows > 0 && !isRadio ? .restore : .clear
  }

  /// The stored index as a launch takes it: one past the end means the last
  /// row (see `init`).
  static func storedIndex(_ index: Int, rows: Int) -> Int {
    rows > 0 ? min(index, rows - 1) : index
  }

  /// The play order a launch restores, as positions in the `rows` stored
  /// rows, and where the song at the stored `activeIndex` is in it. A stored
  /// shuffle order counts only as a permutation of the rows; without one the
  /// rows play as stored, at the stored index.
  static func restoredOrder(
    rows: Int, activeIndex: Int, shuffleOrder: [Int]?
  ) -> (order: [Int]?, index: Int) {
    let order = shuffleOrder.flatMap { $0.sorted() == Array(0..<rows) ? $0 : nil }
    return (order, order?.firstIndex(of: activeIndex) ?? activeIndex)
  }

  /// A stored queue that waits unread (`StoredQueue.keep`) names no song.
  struct StoredQueueUnread: Error {}

  /// The id of the song a launch puts in the player from the stored `rows`
  /// and index, for whoever must know it while no player holds the queue.
  /// The index counts in the stored order whatever order a shuffle plays the
  /// rows in (`persistActiveIndex`). Nil for no queue and for a station.
  static func storedSongId(rows: [QueueEntity], index: Int, volatileStore: Bool) throws -> String? {
    switch storedQueue(
      rows: rows.count, isRadio: rows.first?.isLiveRadio ?? false, volatileStore: volatileStore)
    {
    case .restore:
      let index = storedIndex(index, rows: rows.count)
      return rows.indices.contains(index) ? rows[index].id : nil
    case .clear: return nil
    case .keep: throw StoredQueueUnread()
    }
  }

  /// That song of the queue in the store; throws also when the fetch fails.
  static func storedSongId() throws -> String? {
    let environment = Environment.live
    let rows = try environment.queueStore().fetchQueue()
    return try storedSongId(
      rows: rows, index: environment.defaults.queueActiveIdx,
      volatileStore: environment.isVolatileStore())
  }

  /// Stops playback and forgets the queue; its songs belong to the account
  /// that just logged out.
  func clearForLogout() {
    // No report: the credentials are gone before this runs.
    resetSession()
    dropPendingStarts()
    userStarts += 1
    endConnectionWait(because: "logout")
    player?.pause()
    detachItem()

    queue = []
    activeQueueIdx = 0
    unshuffledQueue = []
    isShuffling = false
    persistShuffleOrder()
    isPlaying = false
    isMediaLoading = false
    isMediaFailed = false
    isStreamingBlocked = false
    isFinished = false
    progress = 0
    coverArt = ""
    reloadedFailedTrackId = nil

    environment.queueStore().clearQueue()
    environment.defaults.removeObject(key: UserDefaultsKeys.queueActiveIdx)
    resetNowPlayingDefaults()
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    MainActor.assumeIsolated {
      updateRatingCommands()
      environment.siriTarget.clear()
    }
  }

  /// Takes the stored rows `item` as the whole new queue and plays the one at
  /// `idx`; `appendToQueue` is the one that adds.
  func addToQueue(idx: Int, item: [QueueEntity]) {
    replaceQueue(item, at: idx)
    setNowPlaying()
  }

  /// Takes `items` as the queue in play order. A new queue starts unshuffled,
  /// since a saved order belongs to the old one; only a restored one passes
  /// its stored order as `unshuffled`.
  func replaceQueue(_ items: [QueueEntity], at idx: Int, unshuffled: [QueueEntity] = []) {
    isShuffling = !unshuffled.isEmpty
    unshuffledQueue = unshuffled
    consecutiveFailures = 0
    activeQueueIdx = idx
    queue = items
    queueReplacements += 1
    persistShuffleOrder()
  }

  var nowPlayingId: String? { nowPlaying?.id }

  func isCurrentTrack(_ id: String?) -> Bool {
    nowPlaying.map { $0.id == id } ?? false
  }

  /// Whether the song is the one in the player, by the id the queue uses.
  func isCurrent(_ song: Song) -> Bool {
    isCurrentTrack(song.playbackID)
  }

  func setNowPlaying(playAudio: Bool = true) {
    endConnectionWait(because: "song change")
    guard let song = nowPlaying else { return }

    self.persistActiveIndex()
    // A queue that ran out is over once a song is put in place, whether or
    // not it then starts.
    self.isFinished = false
    self.handedOffSongId = nil
    self.hasQualified = false
    self.hasTriggeredCache = false
    self.secondsListened = 0
    self.lastObservedTime = 0
    self.resumedAtListened = nil
    self.restartedTrackId = nil
    self.reloadedFailedTrackId = nil

    // Before its 10 s this only cancels downloads no longer upcoming; the
    // song after next may already be on its way.
    precacheUpcoming()
    environment.cache.setPlaying(song.id ?? "")

    // The item itself is attached by play(), so a queue restored at launch
    // streams nothing until the user presses Play.
    self.detachItem()
    self.isMediaLoading = false
    // The song before may have failed; this one has not yet.
    self.isMediaFailed = false
    // Between the two songs, so neither is heard at the other's level.
    if let gain = applyLoudness() {
      RequestLog.shared.trace(String(format: "player gain %.1f dB", gain))
    }

    self.totalDuration = song.duration

    if playAudio {
      self.progress = 0
      // The first observer tick now waits for the stream decision; a kill in
      // between must not restore this song at the previous one's position.
      resetNowPlayingDefaults()
    }
    self.pendingStartPosition = self.progress * self.totalDuration
    // The first tick after a restore must not count the way to the position.
    self.lastObservedTime = self.pendingStartPosition

    // A queue restored at launch stays paused; telling the server it is
    // playing waits until the user actually plays it.
    // play() announces once the audio session is active, so a route that
    // fails to activate reports nothing.
    self.needsNowPlayingAnnouncement = true
    if playAudio {
      self.play()
    }

    self.publishNowPlaying(
      title: song.songName ?? "",
      artist: song.artistName ?? "",
      album: song.albumName ?? "",
      duration: self.totalDuration)
    // Nothing is attached yet, so the restored position is published here.
    if !playAudio {
      self.updateNowPlayingInfo(progress: self.progress, rate: 0.0)
    }

    // Also for a restored queue, so the first tap on the heart is the right way.
    MainActor.assumeIsolated { loadStarred() }
    queueEvents.send(.changed)
  }

  /// Sets the player's volume for the song in place and returns its gain in
  /// dB: under "Normalize volume" the level `Loudness` has for it, else, and
  /// for a station, the full volume and nil.
  @discardableResult
  func applyLoudness() -> Double? {
    let gain =
      environment.normalizeVolume() && !isLiveRadio
      ? nowPlayingId.flatMap(environment.gain) : nil
    player?.volume = gain.map(Loudness.volume) ?? 1
    return gain
  }

  /// Forgets where the stored song stood, what was heard of it and whether
  /// it counted, so a launch restores it from its start as not yet heard.
  private func resetNowPlayingDefaults() {
    environment.defaults.removeObject(key: UserDefaultsKeys.nowPlayingProgress)
    environment.defaults.nowPlayingQualified = false
    environment.defaults.nowPlayingListened = 0
  }

  /// Takes over the listening a song had elsewhere: what was heard there
  /// counts toward its play here, and one that already counted does not
  /// count again.
  func carryOverListening(qualified: Bool, listened: Double) {
    hasQualified = qualified
    secondsListened = listened
    environment.defaults.nowPlayingQualified = qualified
    environment.defaults.nowPlayingListened = listened
  }

  /// Where the song stands, in seconds of the track: the playhead, or where
  /// Play starts it while no item is attached.
  var currentPosition: Double {
    playerItem == nil ? pendingStartPosition : lastObservedTime
  }

  /// Reports the current song as playing to the server, once per song.
  private func announceNowPlaying() {
    guard needsNowPlayingAnnouncement, let song = nowPlaying else { return }
    needsNowPlayingAnnouncement = false
    // A station is no song the server knows.
    guard !isLiveRadio else { return }
    // The lookup at song change may have failed offline, as for a queue
    // restored at launch.
    MainActor.assumeIsolated { loadStarred(refresh: true) }

    environment.report(.starting, song, self.pendingStartPosition)
  }

  /// Tells the server where the announced song stands; PlaybackReporter drops a
  /// playing report within 30 s of the last one.
  private func reportPlayback(_ state: PlaybackReportState, at position: Double? = nil) {
    guard !needsNowPlayingAnnouncement, let song = nowPlaying, !isLiveRadio
    else { return }
    environment.report(state, song, position ?? currentPosition)
  }

  /// Reports the song as stopped before playback moves on, while its entity
  /// is still in the queue; playing it again announces it anew.
  private func reportStopped() {
    reportPlayback(.stopped)
    needsNowPlayingAnnouncement = true
  }

  func addPeriodicTimeObserver() {
    guard let player = self.player else { return }

    let interval = CMTime(seconds: 1, preferredTimescale: CMTimeScale(NSEC_PER_SEC))

    // A callback already queued on main can fire after the track advanced
    // (e.g. via the did-play-to-end fallback); comparing the old track's time
    // against the new track's duration would advance a second time. The item
    // identity check drops those stale callbacks.
    let observedItem = self.playerItem
    timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) {
      [weak self, weak observedItem] time in
      guard let self = self, let observedItem = observedItem,
        self.playerItem === observedItem, time.isNumeric
      else { return }
      self.observed(
        time: self.streamOffset + CMTimeGetSeconds(time), isRunning: (self.player?.rate ?? 0) > 0)
    }
  }

  /// One observer tick of the current item at `currentTime` seconds of the
  /// track: the position shown and stored, what was heard, the listening
  /// session, the pre-cache, the play count and the song's end.
  func observed(time currentTime: Double, isRunning: Bool) {
    if self.totalDuration.isFinite, self.totalDuration > 0 {
      self.progress = currentTime / self.totalDuration
    } else {
      self.progress = 0.0
    }

    let step = currentTime - self.lastObservedTime
    if Self.countsAsListening(step: step, isRunning: isRunning) {
      // A song handed over counts on the other device from there on.
      if !self.isHandedOff {
        self.secondsListened += step
        self.queueEvents.send(.advanced)
      }
      self.countStartPlayed(step)
      self.noteProgress()
    }
    self.lastObservedTime = currentTime

    // Half an hour without playback ends the listening session.
    if isRunning {
      let now = Date()
      if self.sessionStartedAt == nil
        || now.timeIntervalSince(self.lastPlaybackAt ?? .distantPast) > Self.sessionTimeout
      {
        self.resetSession()
        self.sessionStartedAt = now
      }
      self.lastPlaybackAt = now
    }

    environment.defaults.nowPlayingProgress = self.progress
    environment.defaults.nowPlayingListened = self.secondsListened

    if !self.hasTriggeredCache && currentTime >= 10.0 && !self.isLiveRadio {
      self.hasTriggeredCache = true
      self.precacheUpcoming()
    }

    self.qualifyIfDue()

    if Self.tickEndsSong(at: currentTime, duration: self.totalDuration, isRunning: isRunning) {
      self.finishCurrentSong()
    }
  }

  /// Whether an observer tick ends the song: only while it plays, so a seek
  /// to the end while paused waits for Play, and only once the whole song
  /// was heard. An item shorter than its reported duration reports its own
  /// end (AVPlayerItemDidPlayToEndTime).
  static func tickEndsSong(at time: Double, duration: Double, isRunning: Bool) -> Bool {
    isRunning && duration.isFinite && duration > 0 && time >= duration
  }

  /// Whether the step from the last observer tick was heard. The observer
  /// also fires on seeks and rate changes, so only small forward steps while
  /// playing count; ticks arrive every second, and a larger step is a seek,
  /// or a stall whose time was not heard either way.
  static func countsAsListening(step: Double, isRunning: Bool) -> Bool {
    isRunning && step > 0 && step <= 3
  }

  /// Navidrome's rule: a play counts after half the song or four minutes of
  /// listening, whichever comes first; a stream without a length never does.
  static func qualifies(listened: Double, duration: Double) -> Bool {
    duration.isFinite && duration > 0 && listened >= min(0.5 * duration, 240)
  }

  /// A song heard to its end was accepted, also when qualification did not
  /// run this time (counted before a relaunch, or joined late); a last tick
  /// may still owe it the count.
  func finishCurrentSong() {
    qualifyIfDue()
    acceptNowPlaying()
    nextSong()
    environment.defaults.removeObject(key: UserDefaultsKeys.nowPlayingProgress)
  }

  func play() {
    // A remote Play can arrive with nothing queued, as after a logout.
    guard nowPlaying != nil else { return }
    // After the give-up on failed songs, Play or a song picked is a new try.
    if consecutiveFailures > Self.maxConsecutiveFailures { consecutiveFailures = 0 }
    // The queue ran out after this item: a continuation being built starts
    // by itself, also one a pause meant to drop, and a finished build is
    // asked for again.
    if let item = playerItem, item === continuationAfter {
      // Shown as playing, so the next tap pauses and drops it again.
      isPlaying = true
      if isAutoContinuing { continuationGeneration = playGeneration } else { nextSong() }
      return
    }
    playGeneration += 1
    let gen = playGeneration
    // Played on here, the song counts here again.
    handedOffSongId = nil
    cancelSettle()
    pendingStart = PendingStart()
    let wasPlaying = isPlaying
    MainActor.assumeIsolated { publishSiriTarget() }
    // Mixes keep the song library, and so the gains, fresh; this does for a
    // listener without them, for a restored or handed-over queue as well.
    if environment.normalizeVolume(), environment.reachability.canReachServer() {
      environment.refreshLibrary(true)
    }
    RequestLog.shared.note(
      "audio activate \(gen) playing=\(isPlaying) item=\(playerItem != nil)")
    environment.activateAudio { [weak self] success, error in
      // The callback may arrive off-main; playGeneration is only read or written
      // on the main queue.
      Task { @MainActor in
        self?.activationAnswered(gen: gen, wasPlaying: wasPlaying, success: success, error: error)
      }
    }
  }

  /// The audio session answered the activation `play()` asked for under
  /// `gen`; a play, pause or stop since has made the answer stale.
  private func activationAnswered(gen: Int, wasPlaying: Bool, success: Bool, error: Error?) {
    RequestLog.shared.note(
      "audio activated \(gen) success=\(success) current=\(self.playGeneration)"
        + " outputs=\(self.routeOutputs)"
        + (error.map { " error=\(($0 as NSError).domain) \(($0 as NSError).code)" } ?? ""))
    guard gen == self.playGeneration else { return }
    defer { self.noteIfStranded(after: "activation") }
    self.pendingStart?.isActivating = false
    // A dismissed device list completes without an error: the user said
    // no, so nothing tries again.
    if error != nil || !success {
      self.activationFailed(error: error)
      return
    }
    // Playing from here: a later end of an interruption must not restart
    // music the user may pause meanwhile.
    self.resumeAfterInterruption = false
    self.startCurrentSong(wasPlaying: wasPlaying)
  }

  /// No output came: the list was dismissed (no error), or the activation
  /// failed.
  private func activationFailed(error: Error?) {
    debugLog("Audio session activation failed: \(String(describing: error))")
    if error == nil {
      self.endStart()
    } else if self.resumeAfterInterruption {
      // A kept start tries again once the route is quiet, within its
      // resumes.
      self.armSettle()
    } else {
      self.finishStartWatch(
        .silent("activation failed: \(error?.localizedDescription ?? "")"))
    }
    // A song change left no item, and nothing tries again: the song
    // waits paused instead of showing as playing. The watch keeps a
    // failed start for the interruption that may still follow.
    if !self.resumeAfterInterruption, self.isPlaying, self.playerItem == nil,
      !self.environment.keepsStartThroughInterruptions || error == nil
    {
      self.pause()
    }
  }

  /// Plays the song in place: loads it when it has no item, asks once more
  /// for one that failed, else lets the item play.
  private func startCurrentSong(wasPlaying: Bool) {
    if self.playerItem == nil, let song = self.nowPlaying, !self.isLiveRadio {
      // A song that failed before it had an item is asked for once more;
      // a second Play moves on, as for a failed item below.
      if self.isMediaFailed {
        guard self.reloadedFailedTrackId != song.id else {
          self.isPlaying = true
          self.nextSong()
          return
        }
        self.reloadedFailedTrackId = song.id
      }
      self.isFinished = false
      self.isPlaying = true
      self.updateNowPlayingInfo(progress: self.progress, rate: 1.0)
      self.announceNowPlaying()
      self.reportPlayback(.playing)
      self.loadItem(at: self.pendingStartPosition)
      return
    }

    // A failed item cannot play, nor can one already counted as failed
    // (ready but silent); a fresh one gets one more chance.
    if let item = self.playerItem, item.status == .failed || item === self.countedFailedItem,
      let song = self.nowPlaying
    {
      let trackId = song.id
      if self.isLiveRadio {
        // A station has no next song to skip to; each Play connects again.
        self.reloadRadioItem()
      } else if self.reloadedFailedTrackId != trackId {
        self.reloadedFailedTrackId = trackId
        self.isFinished = false
        self.isPlaying = true
        self.resumedAtListened = self.secondsListened
        self.loadItem(at: self.resumePosition)
        self.updateNowPlayingInfo(progress: self.progress, rate: 1.0)
        return
      } else {
        // The failed item may already be counted, which would leave the
        // skip's guard with nothing to do and the player stuck.
        self.isPlaying = true
        self.nextSong()
        return
      }
    }

    self.player?.play()
    self.announceNowPlaying()
    self.reportPlayback(.playing)
    // A repeated Play (cars send one while a song is silent) keeps the
    // pending deadline instead of pushing it back.
    if !wasPlaying || !self.isLoadWatchdogPending { self.armLoadWatchdog() }

    self.isFinished = false
    self.isPlaying = true
    self.updateNowPlayingInfo(progress: self.progress, rate: 1.0)
  }

  func pause() {
    // A mix still being built must not start behind a pause, nor during a
    // call that paused.
    dropPendingStarts()
    // A pause ends a run of resumes; a stall after Play is a fresh one.
    resumedAtListened = nil
    endConnectionWait(because: "pause")
    cancelStall()
    // AVPlayer resumes a stalled item by waiting on its dead connection; Play
    // loads a fresh one where it stopped.
    if itemHasPlayed, currentSourceIsRemote, !isLiveRadio,
      player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
    {
      pendingStartPosition = resumePosition
      RequestLog.shared.note("stall paused at \(Int(pendingStartPosition)) s, play reloads")
      detachItem()
    }
    player?.pause()
    reportPlayback(.paused)

    self.isPlaying = false
    self.updateNowPlayingInfo(progress: self.progress, rate: 0.0)
    queueEvents.send(.paused)
  }

  func stop() {
    reportStopped()
    playGeneration += 1
    // An activation it overtakes is not answered any more; the next play()
    // begins a fresh start.
    pendingStart?.isActivating = false
    cancelSettle()
    resumeAfterInterruption = false
    endConnectionWait(because: "stop")
    cancelStall()
    player?.pause()
    // No observer tick follows while paused, so the reset is applied here.
    // Starting the song over is a new listen, which may count again.
    pendingStartPosition = 0
    progress = 0
    hasQualified = false
    secondsListened = 0
    lastObservedTime = 0
    resetNowPlayingDefaults()
    // A transcode started mid-song has no start to seek back to.
    if streamOffset > 0 || playerItem == nil {
      detachItem()
    } else {
      player?.seek(to: CMTime.zero)
    }
    // A load still in flight was just invalidated; nothing will finish it.
    isMediaLoading = false

    self.isFinished = true
    continuationAfter = nil
    self.isPlaying = false
    // The system's clock runs on from the last rate it was given.
    updateNowPlayingInfo(progress: 0, rate: 0.0)
    MainActor.assumeIsolated { environment.siriTarget.clear() }
  }

  func seek(to progress: Double) {
    if isLiveRadio { return }

    let target = progress * totalDuration
    self.progress = progress
    // A song silent behind a Keep Playing build that still stands is
    // replaced by it: a seek only moves the position shown. Paused since, or
    // playing on, the song seeks as usual.
    if playerItem != nil, isContinuingCurrentSong, player?.rate == 0,
      playGeneration == continuationGeneration
    {
      updateNowPlayingInfo(progress: progress, rate: 0)
      return
    }
    // Play starts the song where the user put it.
    continuationAfter = nil

    switch Self.seekStep(
      hasItem: playerItem != nil, isPlaying: isPlaying, isTranscoded: currentSourceIsTranscoded,
      target: target, offset: streamOffset, position: lastObservedTime)
    {
    case .waitsForPlay:
      // A load still under way would attach at its old target, and without an
      // item no observer tick saves the new position.
      detachItem()
      // The dropped load will not finish.
      isMediaLoading = false
      pendingStartPosition = target
      environment.defaults.nowPlayingProgress = progress
      environment.defaults.nowPlayingListened = self.secondsListened
    case .reloads:
      // A load under way restarts at the target; a transcode cannot seek far,
      // so the server starts a new one there. The new item has not ticked
      // yet, so a failure before its first tick must resume at the target.
      lastObservedTime = target
      loadItem(at: target)
    case .seeksInItem:
      // A short jump forward is not heard either.
      lastObservedTime = target
      player?.seek(
        to: CMTime(seconds: target - streamOffset, preferredTimescale: CMTimeScale(NSEC_PER_SEC)))
      // A fresh grace period from the new position.
      cancelStall()
      if itemHasPlayed { armStallDeadline() } else { armLoadWatchdog() }
    }
    self.updateNowPlayingInfo(progress: progress, rate: isPlaying ? 1.0 : 0.0)
    // While playing, the ticks that follow tell the queue sync.
    if isPlaying { reportPlayback(.playing, at: target) } else { queueEvents.send(.changed) }
  }

  /// What a seek does with the song in place.
  enum SeekStep: Equatable {
    /// Paused without an item: Play starts the song at the target.
    case waitsForPlay
    /// The song loads again at the target: a load is under way, or it is a
    /// transcode, which the server starts there.
    case reloads
    case seeksInItem
  }

  /// `offset` is where the item starts in the track and `position` where
  /// the song stands; a transcode seeks in its item only forward of its
  /// start and at most three seconds from where it is.
  static func seekStep(
    hasItem: Bool, isPlaying: Bool, isTranscoded: Bool, target: Double, offset: Double,
    position: Double
  ) -> SeekStep {
    if !hasItem, !isPlaying { return .waitsForPlay }
    if !hasItem || (isTranscoded && (target < offset || abs(target - position) > 3)) {
      return .reloads
    }
    return .seeksInItem
  }

  func cyclePlaybackMode() {
    switch playbackMode {
    case PlaybackMode.defaultPlayback: setPlaybackMode(PlaybackMode.repeatAlbum)
    case PlaybackMode.repeatAlbum: setPlaybackMode(PlaybackMode.repeatOnce)
    default: setPlaybackMode(PlaybackMode.defaultPlayback)
    }
  }

  func setPlaybackMode(_ mode: String) {
    playbackMode = mode
    environment.defaults.playbackMode = mode
    precacheUpcoming()
    queueEvents.send(.changed)
  }

  // The play functions return whether playback started. An item without
  // songs (e.g. an album whose tracks are still loading) leaves the current
  // queue untouched, so callers only show Now Playing on success.

  @discardableResult
  func playItem<T: Playable>(item: T, startingAt idx: Int = 0) -> Bool {
    guard item.songs.indices.contains(idx) else { return false }
    beginUserStart()
    let queue = environment.queueStore().addToQueue(item: item)
    guard !queue.isEmpty else { return false }
    userStarts += 1
    self.addToQueue(idx: idx, item: queue)
    return true
  }

  @discardableResult
  func shuffleItem<T: Playable>(item: T) -> Bool {
    var shuffledItem = item
    shuffledItem.songs.shuffle()
    return playItem(item: shuffledItem)
  }

  /// Starts something the user chose: a mix in flight and the old session
  /// are dropped.
  func beginUserStart() {
    startGeneration += 1
    reportStopped()
    resetSession()
  }

  /// Drops what would start later, as a pause does, while the song plays on:
  /// an activation still under way, a mix being built, a Keep Playing
  /// continuation, a start the output setup would resume.
  func dropPendingStarts() {
    playGeneration += 1
    startGeneration += 1
    endStart()
  }

  /// Notes in Diagnostics a player left saying it plays with nothing in
  /// place and nothing under way, where a start's activation was answered
  /// and where a Keep Playing build ended. It changes nothing.
  func noteIfStranded(after event: String) {
    guard
      Self.isStranded(
        isPlaying: isPlaying, hasItem: playerItem != nil, isLoading: isMediaLoading,
        isFailed: isMediaFailed, isWaitingForServer: connectionWait != nil,
        isContinuing: isAutoContinuing, start: pendingStart, isSettling: settleWork != nil,
        isHandedOff: isHandedOff, platformKeeps: environment.keepsStartThroughInterruptions)
    else { return }
    RequestLog.shared.trace("player stranded after \(event): \(nowPlayingId ?? "no song")")
  }

  /// Whether a player that says it plays has nothing left that makes a
  /// sound or takes the claim back. Each of these does, so none of them is
  /// stranded: an item, which plays, loads, stalls into its deadline or
  /// fails into a skip; a stream source being asked for; a failed song,
  /// which its skip a second later or the next Play moves on from; the wait
  /// for the server, which probes and gives up; a Keep Playing build, whose
  /// end starts a song or stops; a start whose activation has not answered
  /// or which the output's settle resumes or pauses, and on the watch any
  /// start not heard yet, kept for the interruption that may follow; a song
  /// handed over, which the other device's answer pauses or gives back.
  static func isStranded(
    isPlaying: Bool, hasItem: Bool, isLoading: Bool, isFailed: Bool, isWaitingForServer: Bool,
    isContinuing: Bool, start: PendingStart?, isSettling: Bool, isHandedOff: Bool,
    platformKeeps: Bool
  ) -> Bool {
    let isStarting = isSettling || start?.isActivating == true || (platformKeeps && start != nil)
    return isPlaying && !hasItem && !isLoading && !isFailed && !isWaitingForServer
      && !isContinuing && !isStarting && !isHandedOff
  }

  /// Builds a smart mix and plays it, for Home's button and the intent. False
  /// while a mix is already being built, when none came together, or when the
  /// user started something else in the meantime.
  @MainActor func playSomething() async -> Bool {
    var record: MixRecord?
    let played = await playWhenBuilt {
      let mix = await environment.mix(15, .playSomething)
      record = mix.record
      return .smartShuffle(mix.songs)
    }
    if played, let record { environment.markPlayed(record) }
    return played
  }

  /// Plays an artist's top songs, for the intent; without top songs the
  /// artist's songs from the cached library, offline those on the device,
  /// shuffled. False like `playSomething()`.
  @MainActor func playArtist(id: String, name: String) async -> Bool {
    await playWhenBuilt {
      // A fresh verdict: right after launch the monitor still assumes online,
      // and offline the top songs request could only time out.
      var online = await ConnectivityMonitor.shared.canStream()
      var songs: [Song] = []
      if online {
        do {
          songs = try await RadioService.shared.getTopSongs(artistId: id)
        } catch {
          // A failed request most likely means the link went; the monitor may
          // not know yet.
          online = false
        }
      }
      if songs.isEmpty {
        songs = await SmartPlaybackService.shared
          .songs(byArtist: id, name: name, online: online).shuffled()
      }
      return .artist(id: id, name: name, songs: songs)
    }
  }

  /// Plays the artist's songs in the library, shuffled; offline those on the
  /// device. False like `playArtist`, also when the library has none.
  @MainActor func shuffleArtist(id: String, name: String) async -> Bool {
    await playWhenBuilt {
      let online = await ConnectivityMonitor.shared.canStream()
      let songs = await SmartPlaybackService.shared
        .songs(byArtist: id, name: name, online: online)
      return .artist(id: id, name: name, songs: songs.shuffled())
    }
  }

  /// How a start of Artist Radio ended.
  enum RadioOutcome {
    case played
    /// The server knows no songs similar to the artist's.
    case noSongs
    case failed
    /// Another start was being built, the user started or paused something
    /// meanwhile, or the songs could not be queued: nothing to tell.
    case dropped

    /// What the screens say when nothing played; nil when there is nothing
    /// to tell.
    var message: String? {
      switch self {
      case .noSongs: "No similar songs found for this artist."
      case .failed: "Failed to load Artist Radio. Please try again."
      case .played, .dropped: nil
      }
    }
  }

  /// Plays songs similar to the artist's, unless the user started or paused
  /// something meanwhile.
  @MainActor func playArtistRadio(id: String, name: String) async -> RadioOutcome {
    let generation = startGeneration
    var outcome = RadioOutcome.dropped
    let played = await playWhenBuilt {
      let songs = try? await RadioService.shared.getSimilarSongs(id: id)
      if songs?.isEmpty != false { outcome = songs == nil ? .failed : .noSongs }
      return SongCollection.artistRadio(id: id, name: name, songs: songs ?? [])
    }
    if played { return .played }
    return startGeneration == generation && !Task.isCancelled ? outcome : .dropped
  }

  /// Builds a collection and plays it, unless one is already being built,
  /// the user started something else in the meantime or the caller's task
  /// was cancelled (a screen that ended with it).
  @MainActor private func playWhenBuilt(_ build: () async -> SongCollection) async -> Bool {
    guard !isGeneratingMix else { return false }
    isGeneratingMix = true
    let generation = startGeneration
    let item = await build()
    isGeneratingMix = false
    guard startGeneration == generation, !Task.isCancelled else { return false }
    return playItem(item: item)
  }

  func shuffleCurrentQueue() {
    guard let current = nowPlaying else { return }
    self.isShuffling.toggle()

    if self.isShuffling {
      self.unshuffledQueue = self.queue

      // The song playing leads the shuffled order and plays on.
      var remaining = self.queue
      remaining.remove(at: self.activeQueueIdx)
      remaining.shuffle()

      self.queue = [current] + remaining
      self.activeQueueIdx = 0
    } else {
      // Restore original order and find the current song in it; an index
      // from the shuffled order must never survive into the restored queue.
      self.queue = self.unshuffledQueue
      self.unshuffledQueue = []
      self.activeQueueIdx = self.queue.firstIndex(where: { $0 === current }) ?? 0
    }

    persistActiveIndex()
    persistShuffleOrder()
    precacheUpcoming()
    queueEvents.send(.changed)
  }

  /// Saves the shuffled order as positions in the persisted queue, which
  /// stays in the original order.
  func persistShuffleOrder() {
    guard isShuffling else {
      environment.defaults.shuffleOrder = nil
      return
    }
    environment.defaults.shuffleOrder = queue.compactMap { item in
      unshuffledQueue.firstIndex { $0 === item }
    }
  }

  /// Saves the current song's position in the persisted queue order, which is
  /// the unshuffled one, so a relaunch restores the song that was playing.
  func persistActiveIndex() {
    guard let song = nowPlaying else { return }

    var index = activeQueueIdx
    if isShuffling,
      let unshuffledIndex = unshuffledQueue.firstIndex(where: { $0 === song })
    {
      index = unshuffledIndex
    }
    environment.defaults.queueActiveIdx = index
  }

  func playFromQueue(idx: Int) {
    startGeneration += 1
    userStarts += 1
    reportStopped()
    self.activeQueueIdx = idx
    self.setNowPlaying()
  }

  func prevSong() {
    // Live radio has no tracks; rebuilding it as a song would stop the stream.
    guard !isLiveRadio else { return }
    skippedSinceHandOff = true
    reportStopped()
    if playbackMode != PlaybackMode.repeatOnce, activeQueueIdx > 0 {
      activeQueueIdx -= 1
    }
    setNowPlaying()
  }

  /// `leaving` moves on to another song even where repeat would play this
  /// one again: an avoided song is never repeated.
  func nextSong(userInitiated: Bool = false, leaving: Bool = false) {
    guard !isLiveRadio else { return }
    // While Keep Playing builds the continuation of this song it is already
    // left behind; another Next or an Avoid changes nothing and is no second
    // skip.
    if userInitiated, isContinuingCurrentSong { return }
    if userInitiated {
      skippedSinceHandOff = true
      logSkipIfAbandoned()
    }
    reportStopped()
    if leaving { return leaveSong() }

    let isLast = activeQueueIdx >= queue.count - 1
    switch playbackMode {
    case PlaybackMode.repeatOnce:
      setNowPlaying()
    case PlaybackMode.repeatAlbum:
      activeQueueIdx = isLast ? 0 : activeQueueIdx + 1
      setNowPlaying()
    default:
      if isLast {
        autoPlayOrStop(silencing: userInitiated)
      } else {
        activeQueueIdx += 1
        setNowPlaying()
      }
    }
  }

  /// Plays the next entry that is another song; with none, the song falls
  /// silent and Keep Playing continues or playback stops.
  private func leaveSong() {
    let ids = queue.map(\.id)
    if let next = Self.leavingIndex(ids: ids, from: activeQueueIdx, mode: playbackMode) {
      activeQueueIdx = next
      setNowPlaying()
    } else {
      pause()
      autoPlayOrStop()
    }
  }

  /// Whether an Avoid of the current song moves on to another song: it plays,
  /// and a later entry or Keep Playing's continuation follows; else nothing
  /// skips (paused) or the song only falls silent.
  var leavesForAnotherSong: Bool {
    isPlaying
      && (environment.keepPlaying()
        || Self.leavingIndex(ids: queue.map(\.id), from: activeQueueIdx, mode: playbackMode)
          != nil)
  }

  /// Whether coming back to the watch app shows the player, like the system
  /// Now Playing app: while music plays and after more than a short glance
  /// `away`. The player page shown as it is stays, or its backdrops
  /// re-decode; back from another app, a queue pushed on top of it gives
  /// way.
  static func returnsToPlayer(
    isPlaying: Bool, away: TimeInterval, onPlayerPage: Bool, leftTheApp: Bool, queueShown: Bool
  ) -> Bool {
    isPlaying && away > 8 && (!onPlayerPage || (leftTheApp && queueShown))
  }

  /// The entry `leaveSong` plays: the first after `active` that is another
  /// song, around the queue only under repeat all (repeat one would play the
  /// song again, so it leaves as without repeat); nil when there is none.
  static func leavingIndex(ids: [String?], from active: Int, mode: String) -> Int? {
    guard ids.indices.contains(active) else { return nil }
    let around = mode == PlaybackMode.repeatAlbum ? Array(0..<active) : []
    let order = Array(active + 1..<ids.count) + around
    return order.first { ids[$0] != ids[active] }
  }

  /// Caches the next two songs, so a dropout or a skip does not stop the
  /// music. Only once the current song played 10 s: a song skipped right
  /// away should not cost two downloads.
  func precacheUpcoming() {
    let upcoming = upcomingQueueIndices(2)
    // A song edited out of the next two stops downloading.
    environment.cache.cancelInFlight(Set(upcoming.compactMap { queue[$0].id }))
    guard hasTriggeredCache, !isLiveRadio else { return }
    for idx in upcoming {
      let entry = queue[idx]
      guard let id = entry.id, !id.isEmpty else { continue }
      environment.prefetch(id)
      environment.cache.cacheSong(id, entry.suffix, entry)
    }
  }

  /// The queue indices that play after the current one, at most `count`:
  /// none on repeat one, wrapping around on repeat album, never the current.
  private func upcomingQueueIndices(_ count: Int) -> [Int] {
    Self.upcomingIndices(
      count, queueCount: queue.count, active: activeQueueIdx, mode: playbackMode)
  }

  static func upcomingIndices(_ count: Int, queueCount: Int, active: Int, mode: String) -> [Int] {
    guard queueCount > 1, mode != PlaybackMode.repeatOnce else { return [] }
    let remaining = mode == PlaybackMode.repeatAlbum ? queueCount - 1 : queueCount - 1 - active
    return (0..<max(0, min(count, remaining))).map { (active + 1 + $0) % queueCount }
  }

  deinit {
    if let timeObserverToken = timeObserverToken {
      player?.removeTimeObserver(timeObserverToken)
    }
    player?.pause()
  }
}

// The player screens of both apps: the play button and what they show of the song.
extension PlayerViewModel {
  func togglePlayback() {
    if isPlaying { pause() } else { play() }
  }

  /// Fetching the stream, waiting for its data, as after a skip, or for the
  /// server to be back: what the spinner of both players shows. A song that
  /// failed shows none.
  var isLoading: Bool {
    Self.isLoading(
      failed: isMediaFailed, loading: isMediaLoading, buffering: isBuffering,
      waiting: isWaitingForConnection)
  }

  static func isLoading(failed: Bool, loading: Bool, buffering: Bool, waiting: Bool) -> Bool {
    !failed && (loading || buffering || waiting)
  }

  /// The album of the song in the player, empty while the queue is.
  var nowPlayingAlbumId: String {
    nowPlaying?.albumId ?? ""
  }

  /// A mix or its Keep Playing continuation.
  var isSmartMix: Bool {
    nowPlaying?.playbackOrigin.isMix ?? false
  }

  /// "Smart Mix", else the album or playlist the queue came from.
  var sourceName: String {
    guard let song = nowPlaying else { return "" }
    return song.playbackOrigin.isMix ? "Smart Mix" : song.contextName ?? ""
  }

  /// What Up Next continues: a mix says whether Keep Playing extends it.
  var upNextSource: String {
    guard isSmartMix else { return sourceName }
    return environment.keepPlaying() ? "Smart Mix · Keep Playing on" : "Smart Mix"
  }
}

extension QueueEntity {
  /// A radio station, which has no length.
  var isLiveRadio: Bool { !duration.isFinite }

  /// The song's name and its artist's as rows and players show them.
  var title: String { songName ?? "Unknown" }
  var artist: String { artistName ?? "Unknown" }
}

#if DEBUG
  // For the tests that pin what each transition leaves of the player's
  // state. Here because only this file reaches every field; the keys stay
  // when a field moves or is renamed.
  extension PlayerViewModel {
    /// Every stored field by key: values as they are, dates, observers and
    /// timers by whether they are there, an item by whether it is the one
    /// in the player.
    var debugState: [String: String] {
      func ids(_ rows: [QueueEntity]) -> String { rows.map { $0.id ?? "-" }.joined(separator: ",") }
      func held(_ value: Any?) -> String { value == nil ? "none" : "set" }
      func work(_ item: DispatchWorkItem?) -> String {
        item.map { $0.isCancelled ? "cancelled" : "pending" } ?? "none"
      }
      func item(_ other: AVPlayerItem?) -> String {
        other.map { $0 === playerItem ? "current" : "other" } ?? "none"
      }
      return [
        "queue.ids": ids(queue),
        "queue.index": "\(activeQueueIdx)",
        "queue.mode": playbackMode,
        "queue.shuffling": "\(isShuffling)",
        "queue.stored": ids(unshuffledQueue),
        "queue.failures": "\(consecutiveFailures)",
        "queue.radio": radioURL?.absoluteString ?? "none",
        "queue.finished": "\(isFinished)",

        "flags.playing": "\(isPlaying)",
        "flags.loading": "\(isMediaLoading)",
        "flags.failed": "\(isMediaFailed)",
        "flags.buffering": "\(isBuffering)",
        "flags.blocked": "\(isStreamingBlocked)",
        "flags.waiting": "\(isWaitingForConnection)",
        "flags.generatingMix": "\(isGeneratingMix)",
        "wait": connectionWait.map {
          "reloading=\($0.isReloading) probed=\($0.probedLoad.map(String.init) ?? "none")"
        } ?? "none",

        "song.progress": "\(progress)",
        "song.duration": "\(totalDuration)",
        "song.cover": coverArt,
        "song.qualified": "\(hasQualified)",
        "song.listened": "\(secondsListened)",
        "song.observed": "\(lastObservedTime)",
        "song.startPosition": "\(pendingStartPosition)",
        "song.cacheTriggered": "\(hasTriggeredCache)",
        "song.announcementOwed": "\(needsNowPlayingAnnouncement)",
        "song.resumedAt": resumedAtListened.map { "\($0)" } ?? "none",
        "song.restarted": restartedTrackId ?? "none",
        "song.reloadedFailed": reloadedFailedTrackId ?? "none",
        "song.handedOff": handedOffSongId ?? "none",
        "song.skippedSinceHandOff": "\(skippedSinceHandOff)",
        "song.starred": "\(isStarred)",
        "song.serverStarred": "\(serverStarred)",
        "song.starLookupFailed": "\(starLookupFailed)",

        "item": held(playerItem),
        "item.inPlayer": item(player?.currentItem),
        "item.timeObserver": held(timeObserverToken),
        "item.status": held(playerItemObservation),
        "item.end": held(playbackEndObservation),
        "item.failure": held(playbackFailureObservation),
        "item.accessLog": held(accessLogObservation),
        "item.loadedRanges": held(loadedRangesObservation),
        "item.bufferGrewAt": held(bufferGrewAt),
        "item.hasPlayed": "\(itemHasPlayed)",
        "item.offset": "\(streamOffset)",
        "item.remote": "\(currentSourceIsRemote)",
        "item.transcoded": "\(currentSourceIsTranscoded)",
        "item.countedFailed": item(countedFailedItem),
        "item.watchdog": work(loadWatchdog),
        "item.stall": work(stallDeadline),

        "start.pending": pendingStart.map {
          "resumes=\($0.resumes) played=\($0.played) activating=\($0.isActivating)"
            + " interrupted=\($0.interruptedWhileActivating)"
        } ?? "none",
        "start.settle": work(settleWork),
        "start.resumeAfterInterruption": "\(resumeAfterInterruption)",
        "start.watch": startWatch.map { watch in
          watch.outcome.map { "\($0)" } ?? "waiting"
        } ?? "none",

        "keep.building": "\(isAutoContinuing)",
        "keep.after": item(continuationAfter),
        "keep.generation": "\(continuationGeneration)",

        "session.started": held(sessionStartedAt),
        "session.lastPlayback": held(lastPlaybackAt),
        "session.accepted": lastAcceptedSong.map { "\($0.id),\($0.artist),\($0.albumId)" }
          ?? "none",
        "session.genres": anchorGenres.sorted().joined(separator: ","),

        "counter.play": "\(playGeneration)",
        "counter.start": "\(startGeneration)",
        "counter.load": "\(loadGeneration)",
        "counter.noProgress": "\(noProgressCheck)",
        "counter.userStarts": "\(userStarts)",
        "counter.replacements": "\(queueReplacements)",
        "counter.starLookup": "\(starLookup)",

        "player.volume": "\(player?.volume ?? -1)",
        "wiring.buffering": held(bufferingObservation),
        "wiring.interruptions": "\(interruptionObservation.count)",
        "wiring.reachability": held(reachabilityObservation),
        "wiring.loudness": "\(loudnessObservation.count)",
        "wiring.modes": held(modeObservation),
        "wiring.ratings": held(ratingObservation),
        "wiring.avoids": held(avoidObservation),
        "wiring.stars": held(starObservation),
      ]
    }

    /// Sets every field that belongs to a song, an item, a start, a queue,
    /// a listening session or a Keep Playing build to a value no reset
    /// writes, and the counters to values of their own. The item is never
    /// given to the AVPlayer, so nothing loads or sounds, and no timer or
    /// work item is scheduled.
    func debugDirty() {
      hasQualified = true
      secondsListened = 61
      lastObservedTime = 62
      pendingStartPosition = 63
      hasTriggeredCache = true
      // Announced, as the song of a queue that plays is; a restored one is
      // not yet.
      needsNowPlayingAnnouncement = false
      resumedAtListened = 64
      restartedTrackId = "restarted"
      reloadedFailedTrackId = "reloaded"
      handedOffSongId = "handed"
      skippedSinceHandOff = true
      totalDuration = 65
      progress = 0.66
      coverArt = "dirty"
      isStarred = true
      serverStarred = true
      starLookupFailed = true

      let item = AVPlayerItem(url: URL(fileURLWithPath: "/dev/null"))
      playerItem = item
      // Its callbacks go to a queue of their own, so taking it away on the
      // main thread has nothing queued there to wait for.
      timeObserverToken = player?.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 3600, preferredTimescale: 1),
        queue: DispatchQueue(label: "flo.debug.observer")
      ) { _ in }
      playerItemObservation = AnyCancellable {}
      playbackEndObservation = AnyCancellable {}
      playbackFailureObservation = AnyCancellable {}
      accessLogObservation = AnyCancellable {}
      loadedRangesObservation = AnyCancellable {}
      bufferGrewAt = Date(timeIntervalSince1970: 1)
      itemHasPlayed = true
      streamOffset = 67
      currentSourceIsRemote = true
      currentSourceIsTranscoded = true
      countedFailedItem = item
      loadWatchdog = DispatchWorkItem {}
      stallDeadline = DispatchWorkItem {}

      isPlaying = true
      isMediaLoading = true
      isMediaFailed = true
      isBuffering = true
      isStreamingBlocked = true
      isGeneratingMix = true
      connectionWait = ConnectionWait(
        since: Date(timeIntervalSince1970: 1),
        timer: Timer(timeInterval: 3600, repeats: false) { _ in },
        isReloading: true, probedLoad: 68)

      pendingStart = PendingStart(
        resumes: 1, played: 1.5, isActivating: true, interruptedWhileActivating: true)
      settleWork = DispatchWorkItem {}
      resumeAfterInterruption = true
      startWatch = StartWatch()

      isAutoContinuing = true
      continuationAfter = item
      continuationGeneration = 7

      isShuffling = true
      unshuffledQueue = queue.reversed()
      consecutiveFailures = 2
      radioURL = URL(string: "https://dirty.example/stream")
      isFinished = true

      sessionStartedAt = Date(timeIntervalSince1970: 1)
      lastPlaybackAt = Date(timeIntervalSince1970: 1)
      lastAcceptedSong = ("accepted", "artist", "album")
      anchorGenres = ["dirty"]

      playGeneration = 10
      startGeneration = 20
      loadGeneration = 30
      noProgressCheck = 40
      userStarts = 50
      queueReplacements = 60
      starLookup = 70
    }
  }
#endif
