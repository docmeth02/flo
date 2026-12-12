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

  /// What the player keeps of the song in place: what was heard of it,
  /// where it stands and how its stream was helped along. A fresh one takes
  /// its place when another song does.
  struct SongProgress {
    var hasQualified = false
    /// Audible playback of the song; unlike the playhead position, seeking
    /// cannot inflate or erase it.
    var secondsListened: Double = 0
    var lastObservedTime: Double = 0
    /// Where Play starts the song while no item is attached (restored queue,
    /// stop, a load still waiting for its stream source).
    var pendingStartPosition: Double = 0
    var hasTriggeredCache = false
    /// The song handed over to the other device, which counts it from the
    /// handover on; this one stops counting it (PlayerViewModel+Adoption).
    var handedOffSongId: String?
    /// Listening time at the last mid-song resume; a stream that breaks
    /// again before 30 s more were heard is skipped rather than resumed over
    /// and over. Listening time, not position: a seek back must not block
    /// the next resume.
    var resumedAtListened: Double?
    /// The song whose stream was asked for a second time after failing
    /// before it got going, or that streams because its cached copy could
    /// not be read; unlike reloadedFailedTrackId it survives the new item
    /// playing, so a stream that keeps dying right after its start is not
    /// reloaded forever.
    var restartedTrackId: String?
    /// The song whose failed item Play already reloaded once; a second
    /// failure goes through the capped skip instead of reloading again.
    /// Cleared once the song plays.
    var reloadedFailedTrackId: String?
    /// The server has not been told yet that the song plays.
    var needsNowPlayingAnnouncement = false

    /// The song from its start as a new listen, which may count again. What
    /// a stop keeps: the song stays handed over, its reloads stay counted
    /// and songs cached ahead of it stay so.
    mutating func startOver() {
      pendingStartPosition = 0
      hasQualified = false
      secondsListened = 0
      lastObservedTime = 0
    }
  }

  /// The item in the player with what is its alone: its observers, where it
  /// starts in the track, where it comes from, and the deadlines that guard
  /// it. All of it goes when the item is detached.
  struct AttachedItem {
    let item: AVPlayerItem
    var timeObserverToken: Any?
    var statusObservation: AnyCancellable?
    var endObservation: AnyCancellable?
    var failureObservation: AnyCancellable?
    var accessLogObservation: AnyCancellable?
    var loadedRangesObservation: AnyCancellable?
    /// When the transcode last received data.
    var bufferGrewAt: Date?
    /// The item has played; before that the load watchdog guards it.
    var hasPlayed = false
    /// Track seconds at the item's time 0; above 0 only for a transcode the
    /// server started mid-track.
    var streamOffset: Double = 0
    var isRemote = false
    var isTranscoded = false
    /// Its failure was already counted; KVO, the failure notification and
    /// Play can all report the same one.
    var countedFailed = false
    var loadWatchdog: DispatchWorkItem?
    var stallDeadline: DispatchWorkItem?
  }

  /// Keep Playing's continuation of a queue that ran out.
  struct Continuation {
    /// A mix is being built. Its task alone ends this, whatever became of
    /// the queue meanwhile, so a second build never starts beside it.
    var isBuilding = false
    /// The item the queue ran out after, which the continuation follows.
    /// Play leaves it alone: it would start an ended song.
    weak var after: AVPlayerItem?
    /// The `playGeneration` the continuation being built starts under; any
    /// play, pause or stop since means the user took over.
    var generation = 0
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

  /// A start with what waits on it: the wait for the output setup to go
  /// quiet, whether the end of an interruption or that wait may resume it,
  /// and the handoff that waits to hear how it went.
  struct StartAttempt {
    var pending: PendingStart?
    var settleWork: DispatchWorkItem?
    var resumeAfterInterruption = false
    /// An adopted start whose outcome a handoff waits for.
    var watch: StartWatch?

    mutating func cancelSettle() {
      settleWork?.cancel()
      settleWork = nil
    }

    /// A stop overtakes the start: its activation is not answered any more
    /// and nothing resumes it. The handoff's wait stays, since Keep Playing
    /// may still be heard after the stop.
    mutating func overtaken() {
      pending?.isActivating = false
      cancelSettle()
      resumeAfterInterruption = false
    }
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
