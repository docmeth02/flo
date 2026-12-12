//
//  PlayerViewModel+Environment.swift
//  Ownwave
//

import AVFoundation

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
  /// What the player reaches outside itself. The apps take `live`; a test
  /// stands in for each piece, so a player can be built without the stored
  /// queue, the settings or the audio session of the device.
  struct Environment {
    /// Asked at every use: the shared store may only open after the player
    /// exists.
    var queueStore: () -> PlaybackService
    /// Asked after the first fetch, which opens the store.
    var isVolatileStore: () -> Bool
    var defaults: PlayerDefaults
    var keepPlaying: () -> Bool
    var normalizeVolume: () -> Bool
    var activateAudio: (@escaping (Bool, Error?) -> Void) -> Void
    var keepsStartThroughInterruptions: Bool
    /// The port types of the outputs of the current route.
    var routeOutputs: () -> [String]
    var settleDelay: TimeInterval

    static let live = Environment(
      queueStore: { PlaybackService.shared },
      isVolatileStore: { CoreDataManager.shared.isUsingVolatileStore },
      defaults: PlayerDefaults(store: .standard),
      keepPlaying: { UserDefaultsManager.keepPlaying },
      normalizeVolume: { UserDefaultsManager.normalizeVolume },
      activateAudio: AppPlatform.activateAudio,
      keepsStartThroughInterruptions: AppPlatform.keepsStartThroughInterruptions,
      routeOutputs: {
        AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue)
      },
      settleDelay: PlayerViewModel.settleDelay)
  }
}
