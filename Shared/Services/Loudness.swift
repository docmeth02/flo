//
//  Loudness.swift
//  Ownwave
//

import Combine
import Foundation

/// "Normalize volume": the level each song plays at so that songs sound
/// equally loud. The levels are the ReplayGain track gains the server read
/// from the files' tags. They are kept per song id from the song library
/// sync, so a queue entry, a download and a cached song all find theirs,
/// offline as well.
final class Loudness: @unchecked Sendable {
  static let shared = Loudness()

  /// A library's gains in dB, by playback id.
  struct Table: Equatable {
    let gains: [String: Double]
    /// The median gain. A song without a tag plays at it, so it is not far
    /// louder than the songs that have one; nil for a library without tags.
    let typical: Double?

    init(gains: [String: Double] = [:]) {
      self.gains = gains
      typical = gains.isEmpty ? nil : gains.values.sorted()[gains.count / 2]
    }

    init(_ songs: [Song]) {
      self.init(
        gains: Dictionary(
          songs.compactMap { song in song.trackGain.map { (song.playbackID, $0) } },
          uniquingKeysWith: { first, _ in first }))
    }

    func gain(for id: String) -> Double? {
      gains[id] ?? typical
    }
  }

  /// No song is this far above the reference level; a tag that says more is
  /// broken and would all but mute its song.
  static let lowestGain = -24.0

  /// "Volume boost": how many dB above the reference level songs play.
  static let boosts = [0, 3, 6]

  static func label(boost: Int) -> String {
    boost == 0 ? "Off" : "+\(boost) dB"
  }

  /// The player volume for a gain. A song louder than the reference level,
  /// raised by the boost, is turned down to it; the player cannot amplify, so
  /// a quieter one plays as it is.
  static func volume(gain: Double, boost: Double = 0) -> Float {
    Float(min(1, pow(10, (max(gain, lowestGain) + boost) / 20)))
  }

  /// Sent when the gains changed.
  let changes = PassthroughSubject<Void, Never>()

  // The sync adopts from its own task; the player asks on the main thread.
  private let lock = NSLock()
  private var table = Table()

  private init() {}

  func gain(for id: String) -> Double? {
    lock.withLock { table.gain(for: id) }
  }

  /// Reads the gains the last sync saved, at launch, ahead of other
  /// launch work: a song that starts before them plays at full volume
  /// until they are here.
  func load() {
    let generation = LibraryCacheManager.shared.generation
    Task(priority: .userInitiated) {
      let gains = await LibraryCacheManager.read {
        $0.load([String: Double].self, forKey: .songGains)
      }
      guard let gains else { return }
      // Neither over a sync's newer gains nor after a logout.
      let loaded = lock.withLock {
        guard table.gains.isEmpty, generation == LibraryCacheManager.shared.generation else {
          return false
        }
        table = Table(gains: gains)
        return true
      }
      if loaded { changes.send() }
    }
  }

  /// Takes the gains of the synced library and saves them for the next
  /// launch. A sync that outlived a logout is not saved, and so not taken.
  func adopt(_ songs: [Song], generation: Int) {
    let synced = Table(songs)
    // The save stays under the lock, so a logout's `clear()` comes after it.
    let changed = lock.withLock {
      guard synced != table,
        LibraryCacheManager.shared.save(synced.gains, forKey: .songGains, generation: generation)
      else { return false }
      table = synced
      return true
    }
    if changed { changes.send() }
  }

  /// On logout, after the library cache was cleared.
  func clear() {
    lock.withLock { table = Table() }
    changes.send()
  }
}
