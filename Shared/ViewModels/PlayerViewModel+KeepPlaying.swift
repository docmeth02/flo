//
//  PlayerViewModel+KeepPlaying.swift
//  Ownwave
//

import Foundation

// Skips, qualification, the listening session and the Keep Playing mix.
extension PlayerViewModel {
  /// Pressing next on a barely heard song is a negative signal for smart
  /// shuffle. Only early, user-initiated abandonment counts: natural track
  /// ends, radio, repeat modes that restart the same track and accidental
  /// starts under five seconds do not.
  func logSkipIfAbandoned() {
    guard let song = self.nowPlaying, !self.isLiveRadio else { return }
    guard
      Self.isAbandoned(
        listened: songProgress.secondsListened, duration: totalDuration, progress: progress,
        mode: playbackMode, queueCount: queue.count, qualified: songProgress.hasQualified)
    else { return }

    environment.recordSkip(song, song.playbackOrigin, self.songProgress.secondsListened)
  }

  /// Whether leaving the song now is an early skip (see
  /// `logSkipIfAbandoned`).
  static func isAbandoned(
    listened: Double, duration: Double, progress: Double, mode: String, queueCount: Int,
    qualified: Bool
  ) -> Bool {
    guard !qualified else { return false }

    let restartsSameTrack =
      mode == PlaybackMode.repeatOnce
      || (queueCount == 1 && mode != PlaybackMode.defaultPlayback)
    guard !restartsSameTrack else { return false }

    return duration.isFinite && duration > 0 && listened >= 5 && progress < 0.3
  }

  /// Something the user started, a logout or a long break ends the session.
  func resetSession() {
    // The last tick's time stays: only a tick reads it, and only after it
    // found a session begun.
    session = ListeningSession(lastPlaybackAt: session.lastPlaybackAt)
  }

  /// Counts the song once it `qualifies`; seeking ahead does not count. Runs
  /// on main: journal writes stay on the view context's queue and the
  /// submission is asynchronous inside the service.
  func qualifyIfDue() {
    guard !songProgress.hasQualified, let song = nowPlaying,
      Self.qualifies(listened: songProgress.secondsListened, duration: totalDuration)
    else { return }
    songProgress.hasQualified = true
    environment.defaults.nowPlayingQualified = true
    debugLog(
      "qualified after \(String(format: "%.1f", songProgress.secondsListened))s of "
        + "\(String(format: "%.0f", totalDuration))s")
    environment.recordHeard(song, song.playbackOrigin, songProgress.secondsListened)
    environment.submit(song)
    acceptNowPlaying()
  }

  /// A song heard out seeds the next continuation; the first one of the
  /// session also anchors its genres.
  func acceptNowPlaying() {
    guard let song = nowPlaying, let id = song.id, !id.isEmpty else { return }
    session.lastAccepted = (id, song.artistName ?? "", song.albumId ?? "")
    guard session.anchorGenres.isEmpty else { return }
    let started = session.startedAt
    Task { @MainActor [weak self, environment] in
      let genres = await environment.genres(id)
      guard let self, self.session.startedAt == started, self.session.anchorGenres.isEmpty else {
        return
      }
      self.session.anchorGenres = Set(genres)
    }
  }

  /// A Keep Playing build is under way for the song in the player: it began
  /// on this item, or with no item on either side (a last song that failed
  /// without one, or whose item had not arrived). A song with an item of its
  /// own put in place since is not the one the build follows.
  var isContinuingCurrentSong: Bool {
    Self.continues(building: continuation.isBuilding, item: playerItem, after: continuation.after)
  }

  /// `item` is the one in the player and `after` the one the build began
  /// on, each nil for none.
  static func continues<Item: AnyObject>(building: Bool, item: Item?, after: Item?) -> Bool {
    guard building else { return false }
    guard let item else { return after == nil }
    return item === after
  }

  /// How a Keep Playing build ends.
  enum ContinuationEnd: Equatable {
    /// The user started or paused something meanwhile; the mix is left.
    case drop
    /// Songs were queued meanwhile and play instead of the mix.
    case next
    /// Nothing follows: Keep Playing was turned off, or no mix came.
    case stop
    case play
  }

  /// The ordered queue contents are compared too (`sameQueue`), so a new
  /// queue that happens to start on the same song is not overwritten.
  static func continuation(
    sameSong: Bool, sameStart: Bool, sameQueue: Bool, keepPlaying: Bool, hasNext: Bool,
    isEmpty: Bool
  ) -> ContinuationEnd {
    guard sameSong, sameStart else { return .drop }
    guard sameQueue, keepPlaying else { return hasNext ? .next : .stop }
    return isEmpty ? .stop : .play
  }

  /// Continues the queue that ran out with a Keep Playing mix, or stops.
  /// `silencing`: the user skipped the last song; one whose item is in place
  /// and not waiting for its activation falls silent until the mix is in
  /// place. One still loading or activating goes on, and the mix replaces it.
  func autoPlayOrStop(silencing: Bool = false) {
    guard environment.keepPlaying(), let lastPlayed = nowPlaying else {
      self.stop()
      return
    }
    guard !continuation.isBuilding else {
      // A build under way for this song answers this request too, also when
      // a Play voided it meanwhile; its end checks that the song and the
      // queue are still the ones it was built for.
      if isContinuingCurrentSong { continuation.generation = playGeneration }
      return
    }
    continuation.isBuilding = true
    continuation.after = playerItem
    let silenced = silencing && playerItem != nil && startAttempt.pending?.isActivating != true
    if silenced { silenceSkippedSong() }
    let silencedLoad = loadGeneration

    // Capture the playback context before the queue is replaced. Until a song
    // was heard out, the session continues from the one that just ended.
    let lastPlayedId = lastPlayed.id
    let accepted = self.session.lastAccepted
    let seedId = accepted?.id ?? lastPlayedId ?? ""
    let seed = SmartPlaybackService.Seed(
      artist: accepted?.artist ?? lastPlayed.artistName ?? "",
      albumId: accepted?.albumId ?? lastPlayed.albumId ?? "")
    let sessionGenres = self.session.anchorGenres
    let sessionMinutes = self.session.startedAt.map { Date().timeIntervalSince($0) / 60 } ?? 0
    let queueIdList = self.queue.compactMap { $0.id }
    let queueIds = Set(queueIdList)
    // The mix must not start playing behind the user's back.
    continuation.generation = playGeneration

    Task { [weak self, environment] in
      // A session without an anchor yet keeps to the seed's genres.
      let anchorGenres =
        sessionGenres.isEmpty ? Set(await environment.genres(seedId)) : sessionGenres
      debugLog(
        "keep playing: seed=\(seedId) accepted=\(accepted != nil) artist=\(seed.artist) "
          + "album=\(seed.albumId) anchorGenres=\(anchorGenres.sorted()) "
          + "sessionMinutes=\(String(format: "%.1f", sessionMinutes)) queueIds=\(queueIds.count)")
      let (songs, record) = await environment.mix(
        10,
        .keepPlaying(
          SmartPlaybackService.KeepPlayingContext(
            seed: seed, anchorGenres: anchorGenres, sessionMinutes: sessionMinutes,
            queueIds: queueIds)))

      await MainActor.run { [weak self] in
        guard let self = self else { return }
        self.continuation.isBuilding = false
        defer { self.noteIfStranded(after: "keep playing") }

        switch Self.continuation(
          sameSong: self.isCurrentTrack(lastPlayedId),
          sameStart: self.playGeneration == self.continuation.generation,
          sameQueue: self.queue.compactMap({ $0.id }) == queueIdList,
          keepPlaying: self.environment.keepPlaying(),
          hasNext: self.queue.indices.contains(self.activeQueueIdx + 1), isEmpty: songs.isEmpty)
        {
        case .drop:
          // Dropped by a pause or a handoff while the skipped song is still in
          // the player: no continuation is loading any more, and a silent
          // song still shown as playing pauses.
          if silenced, self.loadGeneration == silencedLoad {
            self.isMediaLoading = false
            if self.isPlaying, self.player?.rate == 0 { self.pause() }
          }
          return
        case .next:
          self.nextSong()
          return
        case .stop:
          self.stop()
          return
        case .play:
          break
        }
        debugLog("keep playing: \(songs.count) songs follow")

        let autoPlay = SongCollection.keepPlaying(songs)
        // A mix that could not be stored ends playback like an empty one.
        let queue = self.environment.queueStore().addToQueue(item: autoPlay)
        guard !queue.isEmpty else {
          self.stop()
          return
        }
        // Through addToQueue, so shuffle state and failure counts reset like
        // for any other new queue.
        self.addToQueue(idx: 0, item: queue)
        if let record { self.environment.markPlayed(record) }
      }
    }
  }

  /// The skipped song stops counting and nothing of it starts again: the
  /// load watchdog and a stall end here, and while the build runs its item's
  /// status, failures and seeks leave it alone. Its item stays, so a Play
  /// meanwhile keeps the build (see `play()`). The screens show the
  /// continuation loading until the build ends; each of its ends clears that
  /// or puts a song in place that loads anew.
  private func silenceSkippedSong() {
    attached?.loadWatchdog?.cancel()
    cancelStall()
    player?.pause()
    isMediaFailed = false
    isMediaLoading = true
    // The system's elapsed clock stops with the song.
    updateNowPlayingInfo(progress: progress, rate: 0)
  }
}
