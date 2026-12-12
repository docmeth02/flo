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
  /// A tag that names something: not empty, and not a stand-in for a
  /// missing one (the app's "Unknown Genre", Navidrome's "[Unknown Artist]").
  var isKnownTag: Bool {
    let name = trimmingCharacters(in: .whitespaces)
    return !name.isEmpty && !Self.tagStandIns.contains(name)
  }

  private static let tagStandIns: Set<String> = [
    "Unknown Artist", "Unknown Album", "Unknown Genre", "[Unknown Artist]", "[Unknown Album]",
  ]

  /// Songs neither on the device nor reachable on the server.
  static let notAvailableOffline = "Not available offline"

  /// A row's line while its songs arrive: "Downloading · 40%".
  static func downloading(percent: Int) -> String { "Downloading · \(percent)%" }

  /// The server was asked for a collection's songs and gave no usable answer.
  static let songsNotLoaded = "Could not load the songs"
  /// The phone while `TranscodingSettings.streamingBitRate` is nil.
  static let streamingBlocked = "Streaming on cellular is off"
  /// Core Data runs in memory (`CoreDataManager.isUsingVolatileStore`).
  static let storageUnavailable =
    "Storage unavailable: history, downloads and queued scrobbles are not saved until the app restarts."
  /// The button that starts a smart mix, and what it reads while one is
  /// being built.
  static let playSomething = "Play Something"
  static let buildingMix = "Building mix…"
  /// The line under Play Something on the phone's Home and in the car.
  static let playSomethingLine = "New mix from your whole taste"
  /// The line under a station's name.
  static let internetRadio = "Internet radio"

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

  /// Its line in a row too narrow for `markedSummary`, the watch's: a smart
  /// playlist's reads "25 songs" after its mark, which stands for "Smart".
  var rowLine: String { isSmart ? Self.smartLine(songs: songCount) : summary }

  /// "25 songs" for the line after a smart playlist's mark, or "Smart
  /// playlist" while the count is unknown.
  static func smartLine(songs: Int) -> String {
    songs > 0 ? counted(songs, "song") : "Smart playlist"
  }

  /// The glyph before `rowLine`: a smart playlist's mark.
  var rowMark: String? { isSmart ? Glyph.smartPlaylist : nil }

  /// What its screen says when the server lists no songs for it.
  var emptyText: String { isSmart ? "No songs match these rules" : "No songs yet" }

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
