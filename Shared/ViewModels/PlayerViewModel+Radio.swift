//
//  PlayerViewModel+Radio.swift
//  Ownwave
//

import AVFoundation

// Live radio stations.
extension PlayerViewModel {
  /// Reconnects a failed radio station to its own stream URL; the song
  /// stream endpoint knows nothing about stations.
  func reloadRadioItem() {
    guard let radioURL = radioURL else { return }
    tearDownItemObservers()
    attachRadioItem(radioURL)
  }

  private func attachRadioItem(_ url: URL) {
    replacePlayerIfFailed()
    let item = Self.streamItem(url)
    attached = AttachedItem(item: item)
    player?.replaceCurrentItem(with: item)
    observeItemStatus(trackId: nowPlayingId)
    addPeriodicTimeObserver()
  }

  @discardableResult
  func playRadioItem(radio: Radio) -> Bool {
    guard let radioUrl = Self.normalizedRadioURL(from: radio.streamUrl) else {
      return false
    }
    beginUserStart()
    endConnectionWait(because: "radio")

    let item = radio.toPlayable()
    let queue = environment.queueStore().addToQueue(item: item)
    guard !queue.isEmpty else { return false }
    userStarts += 1

    replaceQueue(queue, at: 0)
    // Nothing of the song before is the station's; its start is still to
    // be announced, as after any change of song.
    self.songProgress = SongProgress(needsNowPlayingAnnouncement: true)
    // Nothing of the replaced queue is left waiting: no song for streaming,
    // no pre-cache download.
    isStreamingBlocked = false
    environment.cache.cancelInFlight([])

    // A queued end notification from the previous track must not advance the
    // radio queue; live streams have no track end.
    detachItem()
    // A station plays at full volume, whatever the song before it played at.
    applyLoudness()

    self.radioURL = radioUrl
    attachRadioItem(radioUrl)

    self.isMediaLoading = true
    self.isMediaFailed = false
    self.totalDuration = queue[0].duration
    self.progress = 0.0

    self.play()

    self.publishNowPlaying(
      title: item.name, artist: queue[0].artistName ?? "", album: "", duration: 0)
    environment.defaults.removeObject(key: UserDefaultsKeys.nowPlayingProgress)
    return true
  }

  /// The station's URL as given, else percent-encoded, else either with https
  /// in front; a stream needs a scheme and a host.
  private static func normalizedRadioURL(from streamUrl: String) -> URL? {
    let trimmed = streamUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    for base in [trimmed, "https://\(trimmed)"] {
      let encoded = base.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
      for text in [base, encoded].compactMap({ $0 }) {
        if let url = URL(string: text), url.scheme != nil, url.host != nil { return url }
      }
    }
    return nil
  }
}
