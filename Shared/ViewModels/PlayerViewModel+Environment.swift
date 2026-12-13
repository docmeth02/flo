//
//  PlayerViewModel+Environment.swift
//  Ownwave
//

import AVFoundation
import Combine

/// Where the player keeps its place across launches: the current song's
/// index in the stored queue, how far it was and what was heard of it, the
/// repeat mode and a shuffle's order.
struct PlayerDefaults {
  let store: UserDefaults

  private static let shuffleOrderKey = "queueShuffleOrder"

  var queueActiveIdx: Int {
    get { store.integer(forKey: UserDefaultsKeys.queueActiveIdx) }
    nonmutating set { store.set(newValue, forKey: UserDefaultsKeys.queueActiveIdx) }
  }

  var nowPlayingProgress: Double {
    get { store.double(forKey: UserDefaultsKeys.nowPlayingProgress) }
    nonmutating set { store.set(newValue, forKey: UserDefaultsKeys.nowPlayingProgress) }
  }

  /// Listening time of the current song so far, kept across a relaunch.
  var nowPlayingListened: Double {
    get { store.double(forKey: UserDefaultsKeys.nowPlayingListened) }
    nonmutating set { store.set(newValue, forKey: UserDefaultsKeys.nowPlayingListened) }
  }

  /// Whether the current song already counted as a play.
  var nowPlayingQualified: Bool {
    get { store.bool(forKey: UserDefaultsKeys.nowPlayingQualified) }
    nonmutating set { store.set(newValue, forKey: UserDefaultsKeys.nowPlayingQualified) }
  }

  var playbackMode: String {
    get { store.string(forKey: UserDefaultsKeys.playbackMode) ?? PlaybackMode.defaultPlayback }
    nonmutating set { store.set(newValue, forKey: UserDefaultsKeys.playbackMode) }
  }

  /// A shuffled queue's play order as positions in the stored queue, which
  /// stays in the original order; nil while it is not shuffled.
  var shuffleOrder: [Int]? {
    get { store.array(forKey: Self.shuffleOrderKey) as? [Int] }
    nonmutating set {
      if let newValue {
        store.set(newValue, forKey: Self.shuffleOrderKey)
      } else {
        store.removeObject(forKey: Self.shuffleOrderKey)
      }
    }
  }

  func removeObject(key: String) {
    store.removeObject(forKey: key)
  }
}

extension PlayerViewModel {
  /// What the player asks about the server being in reach.
  struct Reachability {
    var canReachServer: () -> Bool
    var isServerReachable: () -> Bool
    /// A verdict at most `maxAge` seconds old, probing for a fresh one.
    var canStream: (_ maxAge: TimeInterval) async -> Bool
    var probeIfIdle: () -> Void
    /// Every verdict on the server, a repeated one too.
    var reachable: () -> AnyPublisher<Bool, Never>
    var onFirstVerdict: (@escaping (Bool) -> Void) -> Void
  }

  /// The songs cached ahead of the one playing.
  struct Cache {
    var setPlaying: (_ mediaFileId: String) -> Void
    var cancelInFlight: (_ keeping: Set<String>) -> Void
    var cacheSong: (_ mediaFileId: String, _ originalSuffix: String?, _ from: QueueEntity?) -> Void
    /// Whether the file was a cached copy, which is gone now.
    var evict: (_ file: URL) -> Bool
  }

  /// What "this song" means to Siri.
  struct SiriTarget {
    var publish: @MainActor (QueueEntity?, _ isLiveRadio: Bool) -> Void
    var clear: @MainActor () -> Void
    var current: @MainActor () -> NowPlayingTarget.Target?
  }

  /// What the player reaches outside itself. The apps take `live`; a test
  /// stands in for each piece, so a player can be built without the stored
  /// queue, the settings, the audio session or the server of the device.
  struct Environment {
    /// Asked at every use: the shared store may only open after the player
    /// exists.
    var queueStore: () -> PlaybackService
    /// Asked after the first fetch, which opens the store.
    var isVolatileStore: () -> Bool
    var defaults: PlayerDefaults
    var keepPlaying: () -> Bool
    var normalizeVolume: () -> Bool
    /// In dB.
    var volumeBoost: () -> Double
    var activateAudio: (@escaping (Bool, Error?) -> Void) -> Void
    var keepsStartThroughInterruptions: Bool
    /// The port types of the outputs of the current route.
    var routeOutputs: () -> [String]
    var settleDelay: TimeInterval

    var reachability: Reachability
    /// A downloaded or cached copy of the song.
    var localFile: (_ mediaFileId: String) -> URL?
    var streamSource:
      @MainActor (_ songId: String, _ originalSuffix: String?, _ offset: Int) async
        -> Result<StreamSource, StreamSourceFailure>
    var forgetDecision: (_ songId: String) -> Void
    var prefetch: (_ songId: String) -> Void
    var cache: Cache
    /// Tells the server where the song stands, which counts no play.
    var report: (PlaybackReportState, QueueEntity, _ positionSeconds: Double) -> Void
    /// Counts the song as played.
    var submit: (QueueEntity) -> Void
    var recordHeard: (QueueEntity, PlaybackOrigin, _ listenedSeconds: Double) -> Void
    var recordSkip: (QueueEntity, PlaybackOrigin, _ listenedSeconds: Double) -> Void
    var siriTarget: SiriTarget
    /// The song's level in dB for "Normalize volume", nil when unknown.
    var gain: (_ songId: String) -> Double?
    /// The album's cover on the device, empty for none.
    var coverPath: (_ albumId: String) -> String
    /// That cover fetched into the cache, nil when it cannot be.
    var fetchCover: (_ albumId: String) async -> String?
    /// Whether the server has the song starred, nil when it could not tell.
    var starred: (_ songId: String) async -> Bool?
    var mix:
      (_ count: Int, SmartPlaybackService.MixMode) async -> (songs: [Song], record: MixRecord?)
    /// The song's genres from the cached library.
    var genres: (_ songId: String) async -> [String]
    /// Fetches the song library again: when it is stale, or at once.
    var refreshLibrary: (_ onlyIfStale: Bool) -> Void
    var markPlayed: @MainActor (MixRecord) -> Void
    /// The lock screen's and the car's commands; one player per process
    /// takes them.
    var registersRemoteCommands: Bool
    #if DEBUG
      /// The launch actions of the simulator hooks.
      var runsDebugActions = true
    #endif

    static let live = Environment(
      queueStore: { PlaybackService.shared },
      isVolatileStore: { CoreDataManager.shared.isUsingVolatileStore },
      defaults: PlayerDefaults(store: .standard),
      keepPlaying: { UserDefaultsManager.keepPlaying },
      normalizeVolume: { UserDefaultsManager.normalizeVolume },
      volumeBoost: { Double(UserDefaultsManager.volumeBoost) },
      activateAudio: AppPlatform.activateAudio,
      keepsStartThroughInterruptions: AppPlatform.keepsStartThroughInterruptions,
      routeOutputs: {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
      },
      settleDelay: PlayerViewModel.settleDelay,
      reachability: Reachability(
        canReachServer: { ConnectivityMonitor.shared.canReachServer },
        isServerReachable: { ConnectivityMonitor.shared.isServerReachable },
        canStream: { await ConnectivityMonitor.shared.canStream(maxAge: $0) },
        probeIfIdle: { ConnectivityMonitor.shared.probeIfIdle() },
        reachable: { ConnectivityMonitor.shared.$isServerReachable.eraseToAnyPublisher() },
        onFirstVerdict: { ConnectivityMonitor.shared.onFirstVerdict($0) }),
      localFile: { DownloadStore.localFileURL(mediaFileId: $0) },
      streamSource: {
        await StreamSources.shared.resolveStreamSource(
          songId: $0, originalSuffix: $1, offset: $2)
      },
      forgetDecision: { StreamSources.shared.forgetTranscodeDecision(songId: $0) },
      prefetch: { StreamSources.shared.prefetchTranscodeDecision(songId: $0) },
      cache: Cache(
        setPlaying: { StreamCacheManager.shared.setCurrentlyPlaying(mediaFileId: $0) },
        cancelInFlight: { StreamCacheManager.shared.cancelAllInFlight(keeping: $0) },
        cacheSong: {
          StreamCacheManager.shared.cacheSong(mediaFileId: $0, originalSuffix: $1, from: $2)
        },
        evict: { StreamCacheManager.shared.evict(fileURL: $0) }),
      report: {
        PlaybackReporter.shared.reportPlayback(state: $0, nowPlaying: $1, positionSeconds: $2)
      },
      submit: { PlaybackReporter.shared.submit($0) },
      recordHeard: {
        PlaybackJournal.shared.recordHeard($0, origin: $1, listenedSeconds: $2)
      },
      recordSkip: { PlaybackJournal.shared.recordSkip($0, origin: $1, listenedSeconds: $2) },
      siriTarget: SiriTarget(
        publish: { NowPlayingTarget.publish($0, isLiveRadio: $1) },
        clear: { NowPlayingTarget.current = nil },
        current: { NowPlayingTarget.current }),
      gain: { Loudness.shared.gain(for: $0) },
      coverPath: { DownloadStore.coverURL(albumId: $0) },
      fetchCover: { await CoverArtCacheManager.shared.coverPath(albumId: $0) },
      starred: { await LibraryAPI.isStarred(songId: $0) },
      mix: { await SmartPlaybackService.shared.mix(count: $0, mode: $1) },
      genres: {
        await SmartPlaybackService.shared.libraryIndex(allowSync: false).songs[$0]?.genres ?? []
      },
      refreshLibrary: { onlyIfStale in
        if onlyIfStale {
          SmartPlaybackService.shared.refreshStaleSongLibrary()
        } else {
          SmartPlaybackService.shared.refreshSongLibrary()
        }
      },
      markPlayed: { RecommendationLog.shared.markPlayed($0) },
      registersRemoteCommands: true)
  }
}
