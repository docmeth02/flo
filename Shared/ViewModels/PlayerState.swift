//
//  PlayerState.swift
//  Ownwave
//

import AVFoundation
import Combine

// The player's state by what it belongs to and how long it lives, each
// group replaced or reset as one.
extension PlayerViewModel {
  /// The listening session Keep Playing continues: when it began, when a
  /// tick last saw it play, the last song heard out (never a skip) and the
  /// genres the first such song set.
  struct ListeningSession {
    var startedAt: Date?
    var lastPlaybackAt: Date?
    var lastAccepted: (id: String, artist: String, albumId: String)?
    var anchorGenres: Set<String> = []
  }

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
}
