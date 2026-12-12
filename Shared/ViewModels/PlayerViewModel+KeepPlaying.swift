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
    guard !self.hasQualified else { return }

    let restartsSameTrack =
      self.playbackMode == PlaybackMode.repeatOnce
      || (self.queue.count == 1 && self.playbackMode != PlaybackMode.defaultPlayback)
    guard !restartsSameTrack else { return }

    guard self.totalDuration.isFinite, self.totalDuration > 0,
      self.secondsListened >= 5, self.progress < 0.3
    else { return }

    PlaybackJournal.shared.recordSkip(
      song, origin: song.playbackOrigin,
      listenedSeconds: self.secondsListened)
  }

  /// Something the user started, a logout or a long break ends the session.
  func resetSession() {
    sessionStartedAt = nil
    lastAcceptedSong = nil
    anchorGenres = []
  }

  /// Counts the song once it `qualifies`; seeking ahead does not count. Runs
  /// on main: journal writes stay on the view context's queue and the
  /// submission is asynchronous inside the service.
  func qualifyIfDue() {
    guard !hasQualified, let song = nowPlaying,
      Self.qualifies(listened: secondsListened, duration: totalDuration)
    else { return }
    hasQualified = true
    environment.defaults.nowPlayingQualified = true
    debugLog(
      "qualified after \(String(format: "%.1f", secondsListened))s of "
        + "\(String(format: "%.0f", totalDuration))s")
    PlaybackJournal.shared.recordHeard(
      song, origin: song.playbackOrigin, listenedSeconds: secondsListened)
    PlaybackReporter.shared.submit(song)
    acceptNowPlaying()
  }

  /// A song heard out seeds the next continuation; the first one of the
  /// session also anchors its genres.
  func acceptNowPlaying() {
    guard let song = nowPlaying, let id = song.id, !id.isEmpty else { return }
    lastAcceptedSong = (id, song.artistName ?? "", song.albumId ?? "")
    guard anchorGenres.isEmpty else { return }
    let session = sessionStartedAt
    Task { @MainActor [weak self] in
      let genres =
        await SmartPlaybackService.shared.libraryIndex(allowSync: false).songs[id]?.genres ?? []
      guard let self, self.sessionStartedAt == session, self.anchorGenres.isEmpty else { return }
      self.anchorGenres = Set(genres)
    }
  }

  /// A Keep Playing build is under way for the song in the player: it began
  /// on this item, or with no item on either side (a last song that failed
  /// without one, or whose item had not arrived). A song with an item of its
  /// own put in place since is not the one the build follows.
  var isContinuingCurrentSong: Bool {
    guard isAutoContinuing else { return false }
    guard let item = playerItem else { return continuationAfter == nil }
    return item === continuationAfter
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
    guard !isAutoContinuing else {
      // A build under way for this song answers this request too, also when
      // a Play voided it meanwhile; its end checks that the song and the
      // queue are still the ones it was built for.
      if isContinuingCurrentSong { continuationGeneration = playGeneration }
      return
    }
    isAutoContinuing = true
    continuationAfter = playerItem
    let silenced = silencing && playerItem != nil && pendingStart?.isActivating != true
    if silenced { silenceSkippedSong() }
    let silencedLoad = loadGeneration

    // Capture the playback context before the queue is replaced. Until a song
    // was heard out, the session continues from the one that just ended.
    let lastPlayedId = lastPlayed.id
    let accepted = self.lastAcceptedSong
    let seedId = accepted?.id ?? lastPlayedId ?? ""
    let seed = SmartPlaybackService.Seed(
      artist: accepted?.artist ?? lastPlayed.artistName ?? "",
      albumId: accepted?.albumId ?? lastPlayed.albumId ?? "")
    let sessionGenres = self.anchorGenres
    let sessionMinutes = self.sessionStartedAt.map { Date().timeIntervalSince($0) / 60 } ?? 0
    let queueIdList = self.queue.compactMap { $0.id }
    let queueIds = Set(queueIdList)
    // The mix must not start playing behind the user's back.
    continuationGeneration = playGeneration

    Task { [weak self] in
      // A session without an anchor yet keeps to the seed's genres.
      let anchorGenres =
        sessionGenres.isEmpty
        ? Set(
          await SmartPlaybackService.shared.libraryIndex(allowSync: false).songs[seedId]?.genres
            ?? [])
        : sessionGenres
      debugLog(
        "keep playing: seed=\(seedId) accepted=\(accepted != nil) artist=\(seed.artist) "
          + "album=\(seed.albumId) anchorGenres=\(anchorGenres.sorted()) "
          + "sessionMinutes=\(String(format: "%.1f", sessionMinutes)) queueIds=\(queueIds.count)")
      let (songs, record) = await SmartPlaybackService.shared.mix(
        count: 10,
        mode: .keepPlaying(
          SmartPlaybackService.KeepPlayingContext(
            seed: seed, anchorGenres: anchorGenres, sessionMinutes: sessionMinutes,
            queueIds: queueIds)))

      await MainActor.run { [weak self] in
        guard let self = self else { return }
        self.isAutoContinuing = false
        defer { self.noteIfStranded(after: "keep playing") }

        // Discard the mix if the user started something else while it was
        // being generated — the ordered queue contents are compared too, so a
        // new queue that happens to start on the same song is not overwritten.
        guard self.isCurrentTrack(lastPlayedId), self.playGeneration == self.continuationGeneration
        else {
          // Dropped by a pause or a handoff while the skipped song is still in
          // the player: no continuation is loading any more, and a silent
          // song still shown as playing pauses.
          if silenced, self.loadGeneration == silencedLoad {
            self.isMediaLoading = false
            if self.isPlaying, self.player?.rate == 0 { self.pause() }
          }
          return
        }
        guard self.queue.compactMap({ $0.id }) == queueIdList, self.environment.keepPlaying()
        else {
          // Songs queued while the mix was built play instead of it; with
          // none and Keep Playing turned off meanwhile, playback ends.
          if self.queue.indices.contains(self.activeQueueIdx + 1) {
            self.nextSong()
          } else {
            self.stop()
          }
          return
        }

        guard !songs.isEmpty else {
          self.stop()
          return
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
        if let record { RecommendationLog.shared.markPlayed(record) }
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
    loadWatchdog?.cancel()
    cancelStall()
    player?.pause()
    isMediaFailed = false
    isMediaLoading = true
    // The system's elapsed clock stops with the song.
    updateNowPlayingInfo(progress: progress, rate: 0)
  }
}
