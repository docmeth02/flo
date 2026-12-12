//
//  PlayerViewModel+Debug.swift
//  Ownwave
//

#if DEBUG
  import AVFoundation

  // Simulator verification only. FLO_DEBUG_PLAY_SOMETHING=1 starts a smart mix
  // a few seconds after launch; FLO_DEBUG_BROKEN_FIRST=1 puts an unknown song
  // first; FLO_DEBUG_SEEK=<0...1> then seeks the first track to that
  // position; the queue state is logged along the way. FLO_DEBUG_BITRATE=<kbps>
  // sets the bitrate limit to one Settings offers (it stays in the simulator's
  // defaults), FLO_DEBUG_RESUME_AT=<s> breaks the remote stream once it reaches that
  // position, and FLO_DEBUG_DUMP_LOG=<s> logs the request log at that time.
  // FLO_DEBUG_RATE=<playbackID>:<0-5> rates a song at launch;
  // FLO_DEBUG_SKIP_AFTER=<s> presses next once the first song was heard that long.
  // Also without a mix: FLO_DEBUG_PAUSE_AFTER=<s> pauses a song playing once
  // it was heard that long; FLO_DEBUG_QUEUE_SYNC=on|off sets "Sync queue",
  // =adopt|dismiss also takes or turns down the first offer.
  // FLO_DEBUG_STALL=<s> treats the remote item as stalled <s> seconds after the
  // mix started (the simulator never stalls); FLO_DEBUG_STALL=<s>:offline
  // enters the connection wait instead.
  extension PlayerViewModel {
    func runDebugLaunchActions() {
      let env = ProcessInfo.processInfo.environment
      if let kbps = env["FLO_DEBUG_BITRATE"] {
        UserDefaultsManager.maxBitRate = kbps
        debugLog("max bitrate set to \(kbps)")
      }
      if let rate = env["FLO_DEBUG_RATE"]?.split(separator: ":"), rate.count == 2,
        let rating = Int(rate[1])
      {
        let id = String(rate[0])
        Task { @MainActor in
          RatingStore.shared.set(rating, playbackID: id)
          debugLog("rated \(id) \(rating)")
        }
      }
      if let delay = env["FLO_DEBUG_DUMP_LOG"].flatMap(Double.init) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
          let entries = RequestLog.shared.entries
          debugLog("request log: \(entries.count) entries")
          for entry in entries.reversed() {
            debugLog(
              "  \(String(format: "%.1f", entry.startedAt)) \(entry.text) "
                + "status=\(entry.status.map(String.init) ?? "-") error=\(entry.error ?? "-")")
          }
        }
      }
      if let pauseAfter = env["FLO_DEBUG_PAUSE_AFTER"].flatMap(Double.init) {
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
          guard let self, self.isPlaying, self.songProgress.secondsListened >= pauseAfter else {
            return
          }
          timer.invalidate()
          debugLog("pausing after \(self.songProgress.secondsListened)s")
          self.pause()
        }
      }
      if let sync = env["FLO_DEBUG_QUEUE_SYNC"] {
        Task { @MainActor in
          PlayQueueSync.shared.isEnabled = sync != "off"
          guard sync == "adopt" || sync == "dismiss" else { return }
          for _ in 0..<60 {
            try? await Task.sleep(for: .milliseconds(500))
            guard let offer = PlayQueueSync.shared.offer else { continue }
            debugLog(
              "queue sync debug: offer \(offer.song.title) at \(Int(offer.queue.position)) s")
            if sync == "adopt" {
              let taken = PlayQueueSync.shared.adopt(offer)
              debugLog(
                "queue sync debug: adopted=\(taken) now \(self.nowPlaying?.songName ?? "") "
                  + "at \(Int(self.currentPosition)) s playing=\(self.isPlaying)")
            } else {
              PlayQueueSync.shared.dismiss(offer)
            }
            return
          }
          debugLog("queue sync debug: no offer within 30 s")
        }
      }

      runQueueDebugAction()
      guard env["FLO_DEBUG_PLAY_SOMETHING"] == "1" else { return }

      if let resumeAt = env["FLO_DEBUG_RESUME_AT"].flatMap(Double.init) {
        // Posts the failure notification AVPlayer sends for a broken stream,
        // so the real recovery path runs.
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
          guard let self, self.songProgress.lastObservedTime >= resumeAt,
            self.attached?.isRemote == true,
            let item = self.playerItem
          else { return }
          timer.invalidate()
          debugLog("simulating stream failure at \(self.songProgress.lastObservedTime)")
          NotificationCenter.default.post(
            name: .AVPlayerItemFailedToPlayToEndTime, object: item,
            userInfo: [
              AVPlayerItemFailedToPlayToEndTimeErrorKey: NSError(domain: "flo-debug", code: -1)
            ])
        }
      }

      if let stall = env["FLO_DEBUG_STALL"]?.split(separator: ":"),
        let after = stall.first.flatMap({ Double($0) })
      {
        DispatchQueue.main.asyncAfter(deadline: .now() + 5 + after) { [weak self] in
          guard let self, self.isPlaying, self.attached?.isRemote == true,
            let item = self.playerItem
          else {
            debugLog("stall: no remote item playing")
            return
          }
          debugLog("simulating stall at \(self.songProgress.lastObservedTime)")
          if stall.last == "offline" {
            self.enterConnectionWait(cause: "debug")
          } else {
            self.recoverStalledItem(item, trackId: self.nowPlayingId)
          }
        }
      }

      if let skipAfter = env["FLO_DEBUG_SKIP_AFTER"].flatMap(Double.init) {
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
          guard let self, self.songProgress.secondsListened >= skipAfter else { return }
          timer.invalidate()
          debugLog("skipping after \(self.songProgress.secondsListened)s")
          self.nextSong(userInitiated: true)
        }
      }

      DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
        Task { @MainActor in
          if env["FLO_DEBUG_BROKEN_FIRST"] == "1" {
            // A song id the server does not know ahead of a mix, to exercise
            // failed streams.
            let songs = await SmartPlaybackService.shared.mix(count: 15, mode: .playSomething).songs
            guard let first = songs.first else { return debugLog("mix generated: 0 songs") }
            let broken = Song(
              id: "broken-\(first.id)", title: "Broken", albumId: first.albumId,
              albumName: first.albumName, artist: first.artist, trackNumber: 1, discNumber: 1,
              bitRate: 0, sampleRate: 0, suffix: first.suffix, duration: first.duration,
              mediaFileId: "broken-\(first.id)")
            self.playItem(
              item: SongCollection(id: "debug", name: "Debug", songs: [broken] + songs))
          } else {
            let played = await self.playSomething()
            debugLog("play something: \(played) queue=\(self.queue.count)")
          }

          if let seek = env["FLO_DEBUG_SEEK"].flatMap(Double.init) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self.seek(to: seek)
            debugLog("seeked to \(seek)")
          }
        }
      }

      Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
        guard let self = self, let song = self.nowPlaying else { return }
        debugLog(
          "queue=\(self.queue.count) idx=\(self.activeQueueIdx) playing=\(self.isPlaying) "
            + "song=\(song.id ?? "") progress=\(String(format: "%.2f", self.progress)) "
            + "session=\(self.session.startedAt.map { "\(Int(-$0.timeIntervalSinceNow))s" } ?? "none")"
        )
      }
    }
  }
#endif
