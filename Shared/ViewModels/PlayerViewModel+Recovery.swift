//
//  PlayerViewModel+Recovery.swift
//  Ownwave
//

import AVFoundation
import Combine

// Item loading, buffering, stalls, the connection wait and failed streams.
extension PlayerViewModel {
  /// Tracks the current item's loading state for both songs and radio.
  func observeItemStatus(trackId: String?) {
    let item = playerItem
    // Built before it is stored: storing into the attached item while this
    // reads it would be two accesses at once.
    let observation = item?.publisher(for: \.status)
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak item] status in
        // A late report for a replaced item must not touch the new one's flags.
        guard let self = self, let item, item === self.playerItem else { return }
        // The song a Keep Playing build follows keeps the build's loading.
        guard !self.isContinuingCurrentSong else { return }
        switch status {
        case .readyToPlay:
          // Waiting for the first data shows as buffering from here on.
          self.isMediaLoading = false
          self.isMediaFailed = false
        case .failed:
          self.isMediaLoading = false
          self.handleStreamFailure(trackId: trackId, item: item)
        case .unknown:
          // Every new item starts here; it is still loading.
          break
        @unknown default:
          break
        }
      }
    attached?.statusObservation = observation
  }

  func observeBuffering() {
    bufferingObservation = player?.publisher(for: \.timeControlStatus)
      .removeDuplicates()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] status in
        guard let self else { return }
        let waitReason = self.player?.reasonForWaitingToPlay.map { " \($0.rawValue)" } ?? ""
        RequestLog.shared.note("audio player \(status.rawValue)\(waitReason)")
        let isWaiting = status == .waitingToPlayAtSpecifiedRate
        if isWaiting { self.armStallDeadline() }
        guard isWaiting != self.isBuffering else { return }
        debugLog("buffering \(isWaiting)")
        self.isBuffering = isWaiting
      }
  }

  /// An on-the-fly transcode stays connected while it plays, because AVPlayer
  /// stops reading once a little is buffered, and a connection that sits idle
  /// can be cut on the way (a reverse proxy's send timeout, nginx closes one
  /// after 60 s by default, or the cellular link). Asking for the whole rest
  /// of the song fetches it in one go; at the transcode's bitrate that is a
  /// few megabytes. A direct play is left to AVPlayer: it arrives at full
  /// speed anyway, and an original file can be large. Logs once when nearly
  /// all of it is buffered without a gap; a transcode of unknown length is
  /// timed from its bytes and can end a little short.
  private func bufferWholeSong(of item: AVPlayerItem, from offset: Double) {
    guard totalDuration.isFinite, totalDuration > offset else { return }
    let length = totalDuration - offset
    item.preferredForwardBufferDuration = length
    let attachedAt = Date()
    attached?.bufferGrewAt = attachedAt
    var loadedEnd = 0.0
    // Built first, like the status observation.
    let loadedRanges = item.publisher(for: \.loadedTimeRanges)
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak item] ranges in
        guard let self, let item, item === self.playerItem else { return }
        let end = ranges.map { CMTimeRangeGetEnd($0.timeRangeValue).seconds }.max() ?? 0
        if end > loadedEnd {
          loadedEnd = end
          self.attached?.bufferGrewAt = Date()
        }
        guard let ahead = Self.bufferedAhead(of: item),
          item.currentTime().seconds + ahead >= length * 0.9
        else { return }
        RequestLog.shared.note(
          String(
            format: "player buffered through %.0f of %.0f s after %.1f s",
            item.currentTime().seconds + ahead, length, Date().timeIntervalSince(attachedAt)))
        self.attached?.loadedRangesObservation = nil
      }
    attached?.loadedRangesObservation = loadedRanges
  }

  /// Seconds buffered without a gap from the playhead on; loaded ranges can
  /// have holes.
  private static func bufferedAhead(of item: AVPlayerItem) -> Double? {
    let now = item.currentTime()
    return item.loadedTimeRanges.map(\.timeRangeValue).first { $0.containsTime(now) }
      .map { CMTimeRangeGetEnd($0).seconds - now.seconds }
  }

  /// Gives a remote song that stopped for data after it had played
  /// `stallTimeout` to move on. One deadline per item, ended by progress, a
  /// pause, a seek or another item; a pending settle postpones it.
  func armStallDeadline() {
    guard let attached, attached.stallDeadline == nil, isPlaying, attached.hasPlayed,
      attached.isRemote, !isLiveRadio,
      player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
    else { return }
    let item = attached.item
    let trackId = nowPlayingId
    let ahead = Self.bufferedAhead(of: item).map { String(format: "%.1f s", $0) } ?? "-"
    // A transcode still loading: how long ago its data last grew.
    let dataAge =
      attached.loadedRangesObservation != nil
      ? attached.bufferGrewAt.map { Date().timeIntervalSince($0) } : nil
    RequestLog.shared.note(
      "stall armed at \(Int(songProgress.lastObservedTime)) s ahead=\(ahead)"
        + (dataAge.map { String(format: " data=%.0f s", $0) } ?? "")
        + " reason=" + (player?.reasonForWaitingToPlay?.rawValue ?? "-"))
    let deadline = DispatchWorkItem { [weak self, weak item] in
      guard let self, let item, item === self.playerItem else { return }
      self.attached?.stallDeadline = nil
      if self.startAttempt.settleWork != nil {
        self.armStallDeadline()
        return
      }
      guard self.isPlaying, self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
      else { return }
      RequestLog.shared.note("stall fired at \(Int(self.songProgress.lastObservedTime)) s")
      self.recoverStalledItem(item, trackId: trackId)
    }
    self.attached?.stallDeadline = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.stallTimeout, execute: deadline)
    if let dataAge, let grewAt = attached.bufferGrewAt {
      reloadCutTranscode(
        item, trackId: trackId, grewAt: grewAt, after: max(0, Self.stallTimeout - dataAge))
    }
  }

  /// A transcode short of its end whose data stopped coming in lost its
  /// connection, so its deadline counts from the last data: `stallTimeout`
  /// after it, the song reloads if the server answers. Without an answer, or
  /// with new data meanwhile, the stall deadline stays, so a dead spot is
  /// waited out as before.
  private func reloadCutTranscode(
    _ item: AVPlayerItem, trackId: String?, grewAt: Date, after delay: TimeInterval
  ) {
    let check = noProgressCheck
    Task { @MainActor [weak self, weak item, environment] in
      try? await Task.sleep(for: .seconds(delay))
      guard self?.noProgressCheck == check, self?.attached?.bufferGrewAt == grewAt else { return }
      let reachable = await environment.reachability.canStream(0)
      guard reachable, let self, let item, item === self.playerItem, self.isPlaying,
        self.noProgressCheck == check, self.startAttempt.settleWork == nil,
        self.attached?.loadedRangesObservation != nil, self.attached?.bufferGrewAt == grewAt,
        self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
      else { return }
      RequestLog.shared.note("stall cut at \(Int(self.songProgress.lastObservedTime)) s")
      self.cancelStall()
      self.handleStreamFailure(trackId: trackId, item: item)
    }
  }

  /// A stalled song reloads where it stopped, or waits while the server is
  /// out of reach. Internal for the debug hooks.
  func recoverStalledItem(_ item: AVPlayerItem, trackId: String?) {
    handleNoProgress(of: item, cause: "stall") { [weak self, weak item] in
      self?.handleStreamFailure(trackId: trackId, item: item)
    }
  }

  /// Ends a stall deadline and any connectivity check started for it; a
  /// pause, a seek or another item gives the song a fresh start.
  func cancelStall() {
    attached?.stallDeadline?.cancel()
    attached?.stallDeadline = nil
    noProgressCheck += 1
  }

  /// An item that made no progress in time: a remote song waits while the
  /// server is out of reach, otherwise `broken` handles the item. Progress, a
  /// pause, a seek or another item during the probe end it.
  private func handleNoProgress(
    of item: AVPlayerItem, cause: String, broken: @escaping () -> Void
  ) {
    guard attached?.isRemote == true else {
      broken()
      return
    }
    let check = noProgressCheck
    Task { @MainActor [weak self, weak item, environment] in
      let reachable = await environment.reachability.canStream(0)
      // Playing again before the next progress tick counts as progress too.
      guard let self, let item, item === self.playerItem, self.isPlaying,
        self.noProgressCheck == check, self.player?.timeControlStatus != .playing
      else { return }
      if reachable {
        broken()
      } else {
        self.enterConnectionWait(cause: cause)
      }
    }
  }

  /// The current item played on: its load and any stall are over.
  func noteProgress() {
    attached?.hasPlayed = true
    finishStartWatch(.heard)
    consecutiveFailures = 0
    songProgress.reloadedFailedTrackId = nil
    attached?.loadWatchdog?.cancel()
    cancelStall()
    endConnectionWait(because: "playing")
  }

  /// Keeps the song, its position and the wish to play while the server is
  /// out of reach. Probes every `connectionProbeInterval`, reloads once a
  /// probe reaches the server and pauses after `connectionWaitLimit`.
  /// Internal for the debug hooks.
  func enterConnectionWait(cause: String) {
    let position = resumePosition
    detachItem()
    songProgress.pendingStartPosition = position
    isMediaLoading = false
    isMediaFailed = false
    // The system's elapsed clock stops with the song.
    updateNowPlayingInfo(progress: progress, rate: 0)
    guard connectionWait == nil else {
      connectionWait?.isReloading = false
      RequestLog.shared.note("connection wait goes on at \(Int(position)) s cause=\(cause)")
      return
    }
    let timer = Timer.scheduledTimer(
      withTimeInterval: Self.connectionProbeInterval, repeats: true
    ) { [weak self] _ in self?.connectionWaitTick() }
    connectionWait = ConnectionWait(since: Date(), timer: timer)
    RequestLog.shared.note("connection wait entered at \(Int(position)) s cause=\(cause)")
    environment.reachability.probeIfIdle()
  }

  private func connectionWaitTick() {
    guard let wait = connectionWait else { return }
    guard Date().timeIntervalSince(wait.since) < Self.connectionWaitLimit else {
      endConnectionWait(because: "gave up")
      pause()
      return
    }
    RequestLog.shared.note("connection wait probe")
    environment.reachability.probeIfIdle()
  }

  /// The server answered: a waiting song loads again where it was, unless a
  /// load is already under way.
  func reloadAfterConnectionWait() {
    guard let wait = connectionWait, !wait.isReloading else { return }
    RequestLog.shared.note("connection wait reload at \(Int(songProgress.pendingStartPosition)) s")
    loadItem(at: songProgress.pendingStartPosition)
    connectionWait?.probedLoad = loadGeneration
  }

  /// A server that answers probes but not for this song (a hung music
  /// mount) would keep the wait reloading it; the song counts as failed once
  /// a fresh probe still reaches the server, else the wait goes on. The wait
  /// stays reloading meanwhile, so the probe starts no other load.
  private func skipIfServerAnswers(trackId: String?, load: Int) {
    Task { @MainActor [weak self, environment] in
      let reachable = await environment.reachability.canStream(0)
      guard let self, self.loadGeneration == load, self.isCurrentTrack(trackId), self.isPlaying,
        self.connectionWait != nil
      else { return }
      guard reachable else { return self.enterConnectionWait(cause: "no stream source") }
      RequestLog.shared.note("connection wait: server answers, song does not")
      self.isMediaFailed = true
      self.skipFailedTrack(trackId: trackId)
    }
  }

  func endConnectionWait(because cause: String) {
    guard let wait = connectionWait else { return }
    wait.timer.invalidate()
    connectionWait = nil
    RequestLog.shared.note("connection wait left: \(cause)")
  }

  /// A player whose item failed can end up failed itself, and a failed
  /// AVPlayer refuses every later item; start over with a fresh one. Callers
  /// have already removed the time observer from the old player.
  func replacePlayerIfFailed() {
    guard let old = player, old.status == .failed else { return }
    player = AVPlayer()
    RequestLog.shared.trace("replaced failed player")
  }

  /// Detaches every observer tied to the current item.
  func tearDownItemObservers() {
    if let timeObserverToken = attached?.timeObserverToken {
      player?.removeTimeObserver(timeObserverToken)
      attached?.timeObserverToken = nil
    }
    attached?.statusObservation = nil
    attached?.endObservation = nil
    attached?.failureObservation = nil
    attached?.accessLogObservation = nil
    attached?.loadedRangesObservation = nil
    attached?.loadWatchdog?.cancel()
    cancelStall()
  }

  /// Removes the current item and its observers; a stream source still being
  /// resolved for it is dropped when it arrives.
  func detachItem() {
    loadGeneration += 1
    tearDownItemObservers()
    player?.replaceCurrentItem(with: nil)
    attached = nil
  }

  /// Attaches the now playing song's item, starting at `position` seconds of
  /// the track: a transcode is started there by the server, anything else is
  /// seeked there. Remote songs wait for the server's transcode decision.
  func loadItem(at position: Double) {
    guard let song = nowPlaying, !isLiveRadio else { return }
    detachItem()
    replacePlayerIfFailed()
    songProgress.pendingStartPosition = position
    isMediaLoading = true
    isMediaFailed = false
    isStreamingBlocked = false
    connectionWait?.isReloading = true

    let generation = loadGeneration
    let trackId = song.id
    let songId = trackId ?? ""

    if let fileURL = environment.localFile(songId) {
      attachItem(
        url: fileURL, trackId: trackId, isRemote: false, isTranscoded: false, offset: 0,
        seekTo: position)
      return
    }

    let suffix = song.suffix
    Task { @MainActor [weak self, environment] in
      let result = await environment.streamSource(songId, suffix, Int(position))
      guard let self, self.loadGeneration == generation, self.isCurrentTrack(trackId) else {
        return
      }
      if case .failure(.blocked) = result {
        self.isMediaLoading = false
        self.isStreamingBlocked = true
        self.pause()
        return
      }
      // Paused, Play asks again.
      if case .failure(.unavailable) = result {
        self.isMediaLoading = false
        guard self.isPlaying else { return }
        if self.connectionWait?.probedLoad == generation {
          self.skipIfServerAnswers(trackId: trackId, load: generation)
        } else {
          self.enterConnectionWait(cause: "no stream source")
        }
        return
      }
      guard case .success(let source) = result, let url = URL(string: source.url) else {
        self.isMediaLoading = false
        self.isMediaFailed = true
        self.skipFailedTrack(trackId: trackId)
        return
      }

      let startsAtOffset = source.isTranscoded && position > 0
      self.attachItem(
        url: url, trackId: trackId, isRemote: true, isTranscoded: source.isTranscoded,
        offset: startsAtOffset ? floor(position) : 0, seekTo: startsAtOffset ? nil : position)
    }
  }

  /// An item for a stream or a file, kept off cellular while streaming there
  /// is off (`streamsOverCellular`).
  static func streamItem(_ url: URL) -> AVPlayerItem {
    let options = [AVURLAssetAllowsCellularAccessKey: TranscodingSettings.streamsOverCellular]
    return AVPlayerItem(asset: AVURLAsset(url: url, options: options))
  }

  private func attachItem(
    url: URL, trackId: String?, isRemote: Bool, isTranscoded: Bool, offset: Double,
    seekTo position: Double?
  ) {
    let item = Self.streamItem(url)
    attached = AttachedItem(
      item: item, streamOffset: offset, isRemote: isRemote, isTranscoded: isTranscoded)
    if isTranscoded { bufferWholeSong(of: item, from: offset) }
    player?.replaceCurrentItem(with: item)

    observeItemStatus(trackId: trackId)

    // A server that never answers leaves the item loading forever without
    // reporting .failed, and a stream can also break or hang mid-song; the
    // load watchdog and the stall deadline catch the silent cases, a break
    // resumes, waits for the server or skips. Each observation is built
    // before it is stored, like the status observation.
    let failure = NotificationCenter.default
      .publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak item] notification in
        self?.handleStreamFailure(
          trackId: trackId, item: item,
          error: notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
      }
    attached?.failureObservation = failure

    // What the player itself saw of the stream: how long it took to start,
    // stalls and errors.
    let accessLog = NotificationCenter.default
      .publisher(for: .AVPlayerItemNewAccessLogEntry, object: item)
      .merge(
        with: NotificationCenter.default.publisher(
          for: .AVPlayerItemNewErrorLogEntry, object: item)
      )
      .receive(on: DispatchQueue.main)
      .sink { [weak item] notification in
        if notification.name == .AVPlayerItemNewErrorLogEntry {
          guard let event = item?.errorLog()?.events.last else { return }
          RequestLog.shared.note(
            "player error \(event.errorDomain) \(event.errorStatusCode) \(event.errorComment ?? "")"
          )
        } else if let event = item?.accessLog()?.events.last {
          RequestLog.shared.note(
            String(
              format: "player access startup=%.1f transfer=%.1f stalls=%d kbps=%.0f",
              event.startupTime, event.transferDuration, event.numberOfStalls,
              event.observedBitrate / 1000))
        }
      }
    attached?.accessLogObservation = accessLog

    // The item's end ends the song; the periodic check only covers an item
    // that plays on past its reported duration. The observation is per-item,
    // so a track advanced by the periodic check never double-fires here.
    let end = NotificationCenter.default
      .publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak item] _ in
        // A late end of a replaced item must not end the new one's song.
        guard let self, let item, item === self.playerItem else { return }
        // A transcode whose encoder died ends cleanly, far short of the song.
        if self.attached?.isTranscoded == true, self.totalDuration.isFinite,
          self.songProgress.lastObservedTime < self.totalDuration - 10
        {
          self.handleStreamFailure(trackId: trackId, item: item)
          return
        }
        self.finishCurrentSong()
      }
    attached?.endObservation = end

    if let position, position > 0 {
      player?.seek(to: CMTime(seconds: position, preferredTimescale: CMTimeScale(NSEC_PER_SEC)))
    }
    addPeriodicTimeObserver()

    if isPlaying {
      player?.play()
      armLoadWatchdog()
    }
    // Re-anchors the system's elapsed time clock.
    updateNowPlayingInfo(progress: progress, rate: isPlaying ? 1.0 : 0.0)

    // AVPlayer loads bypass the request log's Alamofire monitor.
    if isRemote {
      RequestLog.shared.note(
        "player stream offset=\(Int(offset))\(isTranscoded ? " transcode" : "")")
    }
  }

  /// A stream that breaks mid-song resumes where it was instead of skipping
  /// ahead: a transcode restarts there, direct play seeks there. Failing to
  /// load, or breaking again within 30 s of the last resume, counts as failed.
  /// A broken connection waits for the server instead. `error` is the
  /// failure notification's; the item's own error is used without one.
  private func handleStreamFailure(trackId: String?, item: AVPlayerItem?, error: Error? = nil) {
    // KVO and the failure notification can both report the same item, and a
    // late report can arrive for an item already replaced.
    guard let item, item === playerItem else { return }
    // The load watchdog already counted this item and scheduled the skip.
    guard attached?.countedFailed != true else { return }
    // The song a Keep Playing continuation is built after is not recovered:
    // it ended, or the user skipped it and it stays silent.
    guard !isContinuingCurrentSong else { return }
    // Only a cached file that cannot be read goes; a silent one may just
    // wait for the output. The song then streams, once, while it can;
    // offline it is skipped.
    let evicted =
      item.status == .failed && attached?.isRemote != true
      && ((item.asset as? AVURLAsset)?.url).map(environment.cache.evict) ?? false
    let failure = StreamFailure(
      evictedCachedCopy: evicted, isCurrent: isCurrentTrack(trackId), isLiveRadio: isLiveRadio,
      isRemote: attached?.isRemote == true, isPlaying: isPlaying,
      wasRestarted: songProgress.restartedTrackId == trackId,
      canReachServer: environment.reachability.canReachServer(),
      mayStream: TranscodingSettings.streamingBitRate != nil,
      isConnectionError: ConnectivityMonitor.isConnectionError(error ?? item.error),
      isServerReachable: environment.reachability.isServerReachable(),
      position: songProgress.lastObservedTime,
      heardSinceResume: songProgress.resumedAtListened.map { songProgress.secondsListened - $0 })
    // The server may no longer accept the decision's token.
    if failure.isRemoteSong, let trackId {
      environment.forgetDecision(trackId)
    }

    switch Self.failureAction(failure) {
    case .streamInstead:
      songProgress.restartedTrackId = trackId
      loadItem(at: resumePosition)
    case .wait:
      enterConnectionWait(cause: "stream error")
    case .keepForPlay:
      songProgress.pendingStartPosition = resumePosition
      detachItem()
      isMediaFailed = true
      songProgress.reloadedFailedTrackId = nil
    case .startAgain:
      songProgress.restartedTrackId = trackId
      loadItem(at: songProgress.pendingStartPosition)
    case .skip:
      isMediaFailed = true
      skipFailedTrack(trackId: trackId)
    case .resume:
      let position = floor(songProgress.lastObservedTime)
      songProgress.resumedAtListened = songProgress.secondsListened
      RequestLog.shared.note("stream resume at \(Int(position)) s")
      loadItem(at: position)
    }
  }

  /// What `handleStreamFailure` knows of the item that failed.
  struct StreamFailure {
    /// It was a cached copy that could not be read, and is gone now.
    var evictedCachedCopy = false
    /// The failure is of the song in the player.
    var isCurrent = true
    var isLiveRadio = false
    var isRemote = true
    var isPlaying = true
    /// The song was already asked for a second time.
    var wasRestarted = false
    var canReachServer = true
    /// Streaming is allowed on this network.
    var mayStream = true
    var isConnectionError = false
    var isServerReachable = true
    /// Where the song stood, in seconds.
    var position: Double = 0
    /// Listening time since the last mid-song resume, nil without one.
    var heardSinceResume: Double?

    /// Only the current queue entry's remote song is waited for, reloaded
    /// or resumed; anything else that fails is skipped.
    var isRemoteSong: Bool { isCurrent && !isLiveRadio && isRemote }
  }

  enum FailureAction: Equatable {
    /// The cached copy is gone; the song streams, once.
    case streamInstead
    /// A broken connection: the song waits for the server.
    case wait
    /// Paused, the dead item is dropped so that Play loads the song again
    /// where it was; its status may still read ready, which play() would
    /// otherwise trust. Each such break is a stream that died, not a failed
    /// reload, so Play reloads it again rather than moving on.
    case keepForPlay
    /// A song that never got going is asked for once more: the server
    /// rejects a decision's token after a rescan touched the file.
    case startAgain
    case skip
    /// The song loads again where it broke.
    case resume
  }

  static func failureAction(_ failure: StreamFailure) -> FailureAction {
    if failure.evictedCachedCopy, failure.isPlaying, failure.isCurrent, !failure.wasRestarted,
      failure.canReachServer, failure.mayStream
    {
      return .streamInstead
    }
    let remoteSong = failure.isRemoteSong
    if remoteSong, failure.isPlaying,
      failure.isConnectionError || !failure.isServerReachable
    {
      return .wait
    }
    if remoteSong, !failure.isPlaying { return .keepForPlay }
    if remoteSong, failure.position <= 5, !failure.wasRestarted { return .startAgain }
    guard remoteSong, failure.isPlaying, failure.position > 5,
      failure.heardSinceResume.map({ $0 >= 30 }) ?? true
    else { return .skip }
    return .resume
  }

  /// A watchdog is armed and has not run yet.
  var isLoadWatchdogPending: Bool { attached?.loadWatchdog.map { !$0.isCancelled } ?? false }

  /// Treats an item that has not played after `loadTimeout` of trying as
  /// failed, or as a connection wait while the server is out of reach. A user
  /// who paused in the meantime is left alone, and so is a ready item the
  /// player is not waiting for (the system paused it).
  func armLoadWatchdog() {
    attached?.loadWatchdog?.cancel()
    guard let item = playerItem, attached?.hasPlayed != true, !isLiveRadio else { return }

    let trackId = nowPlayingId
    let watchdog = DispatchWorkItem { [weak self, weak item] in
      self?.attached?.loadWatchdog = nil
      guard let self = self, self.isPlaying, let item = item, self.playerItem === item,
        self.attached?.hasPlayed != true
      else { return }
      if self.startAttempt.settleWork != nil {
        self.armLoadWatchdog()
        return
      }
      guard
        item.status != .readyToPlay
          || self.player?.timeControlStatus == .waitingToPlayAtSpecifiedRate
      else { return }
      self.handleNoProgress(of: item, cause: "load timeout") { [weak self, weak item] in
        // A slow cell can leave a ready item silent; it is asked for once
        // more before it counts as failed.
        if item?.status == .readyToPlay {
          self?.handleStreamFailure(trackId: trackId, item: item)
        } else {
          self?.player?.pause()
          self?.skipFailedTrack(trackId: trackId)
        }
      }
    }
    attached?.loadWatchdog = watchdog
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.loadTimeout, execute: watchdog)
  }

  enum AfterFailure: Equatable {
    /// The next song follows after a moment.
    case skip
    case giveUp(refreshesLibrary: Bool)
  }

  /// What follows the `count`th failed song in a row: a skip, or after
  /// `maxConsecutiveFailures` the give-up. Several songs in a row failing
  /// on a reachable server usually means the server rebuilt its library and
  /// the cached song ids are gone, so the first give-up fetches it again.
  static func afterFailure(count: Int, reachable: Bool) -> AfterFailure {
    guard count > maxConsecutiveFailures else { return .skip }
    return .giveUp(refreshesLibrary: count == maxConsecutiveFailures + 1 && reachable)
  }

  /// A failed stream (deleted file, transcoder error, corrupt cache) never
  /// reaches its end, so nothing would advance and playback would sit silent.
  /// Skip ahead after a moment, but stop after a few failures in a row so a
  /// broken library does not burn through the whole queue; an unreachable
  /// server is waited for instead.
  private func skipFailedTrack(trackId: String?) {
    attached?.loadWatchdog?.cancel()
    // Paused playback stays paused; pressing Play reloads the failed item.
    guard isPlaying, isCurrentTrack(trackId),
      !isLiveRadio, attached?.countedFailed != true
    else {
      return
    }
    endConnectionWait(because: "song failed")
    attached?.countedFailed = true
    consecutiveFailures += 1
    // Domain and code only: the error names the stream's address.
    let failure = (playerItem?.error as NSError?).map { " error=\($0.domain) \($0.code)" } ?? ""
    RequestLog.shared.trace(
      "stream failed: \(trackId ?? "") (\(consecutiveFailures) in a row) "
        + "item=\(String(describing: playerItem?.status.rawValue))\(failure)")
    if case .giveUp(let refreshesLibrary) = Self.afterFailure(
      count: consecutiveFailures, reachable: environment.reachability.isServerReachable())
    {
      // Nothing is playing any more, and the UI must say so.
      isMediaLoading = false
      pause()
      if refreshesLibrary { environment.refreshLibrary(false) }
      return
    }

    let generation = playGeneration
    let load = loadGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      // A pause or play in the meantime means the user took over, a seek
      // loaded the song again.
      guard let self, self.playGeneration == generation, self.loadGeneration == load,
        self.isCurrentTrack(trackId)
      else { return }
      self.nextSong()
    }
  }
}
