//
//  PlayerViewModel+NowPlayingInfo.swift
//  Ownwave
//

import MediaPlayer
import UIKit

// The heart, the system's Now Playing info and the remote commands.
extension PlayerViewModel {
  /// Asks the server whether the current song is starred; a refresh asks
  /// again only when the song change's lookup failed.
  @MainActor func loadStarred(refresh: Bool = false) {
    if !refresh {
      serverStarred = false
      starLookupFailed = false
      updateHeart()
    } else if !starLookupFailed {
      return
    }
    guard let songId = nowPlayingId, !songId.isEmpty else { return }
    starLookup += 1
    let lookup = starLookup
    // Offline the lookup could only time out; it counts as failed, so the
    // next play() asks again. Until the first verdict the monitor assumes the
    // server answers.
    environment.reachability.onFirstVerdict { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, self.starLookup == lookup, self.isCurrentTrack(songId) else { return }
        guard self.environment.reachability.canReachServer() else {
          self.starLookupFailed = true
          return
        }
        self.requestStarred(songId, lookup: lookup)
      }
    }
  }

  @MainActor private func requestStarred(_ songId: String, lookup: Int) {
    // Adopted only if no edit was waiting or made meanwhile: an edit being
    // sent can reach the server after it answered this lookup.
    let canAdopt = !StarStore.shared.isPending(songId)
    let edits = StarStore.shared.editCount
    Task { @MainActor [weak self, environment] in
      let starred = await environment.starred(songId)
      // A newer lookup, another song or a cleared queue (logout) meanwhile.
      guard let self, self.starLookup == lookup, self.isCurrentTrack(songId) else { return }
      self.serverStarred = starred ?? false
      self.starLookupFailed = starred == nil
      if let starred, canAdopt, StarStore.shared.editCount == edits {
        StarStore.shared.adoptServerState(starred, id: songId)
      }
      self.updateHeart()
    }
  }

  /// Runs on every StarStore change, also with an empty queue.
  @MainActor func updateHeart() {
    let songId = nowPlayingId ?? ""
    let starred = !songId.isEmpty && StarStore.shared.isStarred(songId, listed: serverStarred)
    if starred != isStarred { isStarred = starred }
  }

  /// Publishes the current song's cover for the player, and its title,
  /// artist, album, duration and artwork for the system's Now Playing.
  func publishNowPlaying(title: String, artist: String, album: String, duration: Double) {
    let albumId = nowPlayingAlbumId
    coverArt = environment.coverPath(albumId)
    let cover = coverArt.hasPrefix("/") ? UIImage(contentsOfFile: coverArt) : nil
    // The text goes out at once, with the cover when it is on the device and
    // never with the previous song's, which a song without one would keep.
    var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [String: Any]()
    nowPlayingInfo[MPMediaItemPropertyTitle] = title
    nowPlayingInfo[MPMediaItemPropertyArtist] = artist
    nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = album.isEmpty ? nil : album
    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration
    nowPlayingInfo[MPMediaItemPropertyArtwork] = cover.map(Self.artwork)
    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    MainActor.assumeIsolated {
      updateRatingCommands()
      // A song change after something played; play() sets the first one.
      if environment.siriTarget.current() != nil { publishSiriTarget() }
    }

    guard cover == nil, !albumId.isEmpty else { return }
    let trackId = nowPlayingId
    Task { @MainActor [weak self, environment] in
      // Shares the cover cache's single download with the album art views,
      // and only for the song still playing.
      guard let path = await environment.fetchCover(albumId),
        let image = UIImage(contentsOfFile: path), let self, self.isCurrentTrack(trackId)
      else { return }
      var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [String: Any]()
      info[MPMediaItemPropertyArtwork] = Self.artwork(image)
      MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
  }

  /// What "this song" means to Siri: the song in the player, nil for none.
  @MainActor func publishSiriTarget() {
    environment.siriTarget.publish(nowPlaying, isLiveRadio)
  }

  private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
    MPMediaItemArtwork(boundsSize: image.size) { _ in image }
  }

  func updateNowPlayingInfo(progress: TimeInterval, rate: Float) {
    var nowPlayingInfo = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [String: Any]()

    // A station has no length to show a position in.
    let isFinite = totalDuration.isFinite
    nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
      isFinite ? progress * totalDuration : nil
    nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = isFinite ? totalDuration : nil
    nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = rate

    MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
    AppPlatform.publishPlayback(isPlaying: rate > 0)
  }

  func setupRemoteCommandCenter() {
    let commandCenter = MPRemoteCommandCenter.shared()

    // Remote commands can arrive off the main thread; every handler hops to
    // main before touching playback or published state.
    commandCenter.playCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote play playing=\(self.isPlaying)")
        self.play()
      }
      return .success
    }

    commandCenter.pauseCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote pause playing=\(self.isPlaying)")
        self.pause()
      }
      return .success
    }

    if AppPlatform.takesPlayPauseKey {
      commandCenter.togglePlayPauseCommand.addTarget { [weak self] _ in
        guard let self = self else { return .commandFailed }
        Task { @MainActor in
          RequestLog.shared.note("audio remote play/pause playing=\(self.isPlaying)")
          self.togglePlayback()
        }
        return .success
      }
    }

    commandCenter.nextTrackCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote next")
        self.nextSong(userInitiated: true)
      }
      return .success
    }

    commandCenter.previousTrackCommand.addTarget { [weak self] _ in
      guard let self = self else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote previous")
        self.prevSong()
      }
      return .success
    }

    commandCenter.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let self = self, let event = event as? MPChangePlaybackPositionCommandEvent
      else { return .commandFailed }
      let positionTime = event.positionTime
      Task { @MainActor in
        guard !self.isLiveRadio, self.totalDuration > 0 else { return }
        RequestLog.shared.note("audio remote seek")
        self.seek(to: positionTime / self.totalDuration)
      }
      return .success
    }

    // Like and dislike stand for Boost and Avoid; pressing the active one
    // clears the rating.
    commandCenter.likeCommand.localizedTitle = "Boost"
    commandCenter.likeCommand.localizedShortTitle = "Boost"
    commandCenter.likeCommand.addTarget { [weak self] _ in
      Task { @MainActor in
        guard let self, let song = self.nowPlaying else { return }
        let rating = RatingStore.shared.rating(for: song.id ?? "")
        self.rateNowPlaying(rating == RatingStore.boost ? 0 : RatingStore.boost)
      }
      return .success
    }

    commandCenter.dislikeCommand.localizedTitle = "Avoid in Smart Shuffle"
    commandCenter.dislikeCommand.localizedShortTitle = "Avoid"
    commandCenter.dislikeCommand.addTarget { [weak self] _ in
      Task { @MainActor in
        guard let self, let song = self.nowPlaying else { return }
        let rating = RatingStore.shared.rating(for: song.id ?? "")
        self.rateNowPlaying(rating == RatingStore.avoid ? 0 : RatingStore.avoid)
      }
      return .success
    }

    // Siri's and the car's shuffle and repeat. The car draws their state only
    // for commands with a target.
    commandCenter.changeShuffleModeCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangeShuffleModeCommandEvent else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote shuffle \(event.shuffleType.rawValue)")
        self?.setShuffle(event.shuffleType != .off)
      }
      return .success
    }
    commandCenter.changeRepeatModeCommand.addTarget { [weak self] event in
      guard let event = event as? MPChangeRepeatModeCommandEvent else { return .commandFailed }
      Task { @MainActor in
        RequestLog.shared.note("audio remote repeat \(event.repeatType.rawValue)")
        self?.setPlaybackMode(Self.playbackMode(for: event.repeatType))
      }
      return .success
    }
    // @Published hands over the new values before they are set.
    modeObservation = $isShuffling.combineLatest($playbackMode)
      .sink { isShuffling, mode in
        commandCenter.changeShuffleModeCommand.currentShuffleType = isShuffling ? .items : .off
        commandCenter.changeRepeatModeCommand.currentRepeatType = Self.repeatType(for: mode)
      }
  }

  func setShuffle(_ on: Bool) {
    if isShuffling != on { shuffleCurrentQueue() }
  }

  static func repeatType(for mode: String) -> MPRepeatType {
    switch mode {
    case PlaybackMode.repeatAlbum: .all
    case PlaybackMode.repeatOnce: .one
    default: .off
    }
  }

  static func playbackMode(for type: MPRepeatType) -> String {
    switch type {
    case .all: PlaybackMode.repeatAlbum
    case .one: PlaybackMode.repeatOnce
    default: PlaybackMode.defaultPlayback
    }
  }

  /// Rates the now playing song, from the car's Rate sheet or the remote
  /// like and dislike; 0 clears the rating.
  @MainActor func rateNowPlaying(_ rating: Int) {
    guard let song = nowPlaying, !isLiveRadio else { return }
    RatingStore.shared.set(rating, for: song)
  }

  @MainActor func updateRatingCommands() {
    // The commands and their state belong to the player that took them.
    guard environment.registersRemoteCommands else { return }
    let commandCenter = MPRemoteCommandCenter.shared()
    let isRateable = nowPlaying != nil && !isLiveRadio
    let rating = isRateable ? RatingStore.shared.rating(for: nowPlayingId ?? "") : 0
    commandCenter.likeCommand.isEnabled = isRateable
    commandCenter.dislikeCommand.isEnabled = isRateable
    commandCenter.likeCommand.isActive = rating == RatingStore.boost
    commandCenter.dislikeCommand.isActive = rating == RatingStore.avoid
    debugLog(
      "rating commands: rating=\(rating) like=\(commandCenter.likeCommand.isActive) "
        + "dislike=\(commandCenter.dislikeCommand.isActive)")
  }

  @MainActor func toggleStar() {
    guard let songId = nowPlayingId, !songId.isEmpty else { return }
    StarStore.shared.setSong(!isStarred, id: songId)
  }

  /// Whether a listed song is liked: the heart for the song playing, else
  /// StarStore over the state it was listed with.
  @MainActor func isStarred(_ song: Song) -> Bool {
    if isCurrent(song) { return isStarred }
    return StarStore.shared.isStarred(song.playbackID, listed: song.isListedLiked)
  }

  /// What a row shows of a listed song: its heart as `isStarred` answers,
  /// and its own rating where that is a Boost or an Avoid. Two lookups, so
  /// a screen that observes the player, StarStore and RatingStore can hand
  /// every row its marks as plain values.
  @MainActor func marks(of song: Song) -> [SongMark] {
    SongMark.marks(
      isLiked: isStarred(song), rating: RatingStore.shared.rating(for: song.playbackID))
  }
}
