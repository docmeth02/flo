//
//  Strings.swift
//  Ownwave
//

import Foundation

extension Double {
  /// "3:45", as track lists and the players show a time in seconds.
  var minuteSecond: String {
    Duration.seconds(isFinite ? max(self, 0) : 0).formatted(.time(pattern: .minuteSecond))
  }
}

extension Int64 {
  /// "1.4 GB", a size on disk.
  var fileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}

extension String {
  /// Songs neither on the device nor reachable on the server.
  static let notAvailableOffline = "Not available offline"
  /// The server was asked for a collection's songs and gave no usable answer.
  static let songsNotLoaded = "Could not load the songs"
  /// The phone while `TranscodingSettings.streamingBitRate` is nil.
  static let streamingBlocked = "Streaming on cellular is off"
  /// Core Data runs in memory (`CoreDataManager.isUsingVolatileStore`).
  static let storageUnavailable =
    "Storage unavailable: history, downloads and queued scrobbles are not saved until the app restarts."

  /// The string cut to at most `length` characters, the last one an ellipsis.
  func truncated(to length: Int) -> String {
    count > length ? String(prefix(length - 1)) + "…" : self
  }
}

/// "12 songs · 48 min", the count alone without a length.
func songsAndLength(_ songs: Int, seconds: Double) -> String {
  let count = counted(songs, "song")
  return seconds.isFinite && seconds > 0
    ? "\(count) · \(Int((seconds / 60).rounded())) min" : count
}

extension [Song] {
  /// "12 songs · 48 min", empty while no song is loaded.
  var countAndLength: String {
    guard !isEmpty else { return "" }
    return songsAndLength(
      count, seconds: reduce(0) { $0 + ($1.duration.isFinite ? $1.duration : 0) })
  }
}

extension Playlist {
  /// "3 songs · 16 min" for its row; the comment while the server gives no
  /// count.
  var summary: String {
    guard songCount > 0 else { return comment.isEmpty ? "Playlist" : comment }
    return songsAndLength(songCount, seconds: duration)
  }

  /// Its row's line with "Smart" before the counts of a smart playlist.
  var markedSummary: String {
    guard isSmart else { return summary }
    return songCount > 0 ? "Smart · " + summary : "Smart playlist"
  }

  /// What its screen says when the server lists no songs for it.
  var emptyText: String { isSmart ? "No songs match these rules" : "No songs yet" }

  /// What its songs follow from, for a screen that reloads them when it
  /// changes: a smart playlist's rules, since the server stamps its date at
  /// each build, and the date of a playlist of picked songs.
  var songsStamp: SongsStamp { SongsStamp(rules: rules, updatedAt: isSmart ? "" : updatedAt) }

  struct SongsStamp: Hashable {
    let rules: SmartRules?
    let updatedAt: String
  }

  /// "Playlist · 3 songs · 16 min", or "Smart · …", for its screen, from the server's counts
  /// until `songs` are loaded.
  func meta(loaded songs: [Song], isListed: Bool = false) -> String {
    var length = songs.countAndLength
    // An empty list the server gave is empty, whatever the count said before.
    if length.isEmpty, songCount > 0, !isListed {
      length = songsAndLength(songCount, seconds: duration)
    }
    if length.isEmpty { return isSmart ? "Smart playlist" : "Playlist" }
    return (isSmart ? "Smart · " : "Playlist · ") + length
  }
}
