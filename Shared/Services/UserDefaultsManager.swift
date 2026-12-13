//
//  UserDefaultsManager.swift
//  Ownwave
//

import Foundation

enum UserDefaultsManager {
  private static let sharedDefaults =
    UserDefaults(suiteName: "de.m2-entertainment.ownwave.settings") ?? UserDefaults.standard

  /// Removes the key from the suite it is kept in: the server URL from the
  /// settings suite, everything else from the standard one.
  static func removeObject(key: String) {
    (key == UserDefaultsKeys.serverURL ? sharedDefaults : .standard).removeObject(forKey: key)
  }

  static var serverBaseURL: String {
    get { baseURL(sharedDefaults.string(forKey: UserDefaultsKeys.serverURL) ?? "") }
    set {
      sharedDefaults.set(newValue, forKey: UserDefaultsKeys.serverURL)
    }
  }

  /// A stored server URL without surrounding whitespace or trailing slashes:
  /// endpoints start with "/", and a trailing slash would double it.
  static func baseURL(_ stored: String) -> String {
    var url = stored.trimmingCharacters(in: .whitespacesAndNewlines)
    while url.hasSuffix("/") { url.removeLast() }
    return url
  }

  static var maxBitRate: String {
    get {
      TranscodingSettings.offeredBitRate(
        UserDefaults.standard.string(forKey: UserDefaultsKeys.enableMaxBitRate))
    }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.enableMaxBitRate)
    }
  }

  /// The limit for downloads, from the same choices as streaming.
  static var downloadBitRate: String {
    get {
      TranscodingSettings.offeredBitRate(
        UserDefaults.standard.string(forKey: UserDefaultsKeys.downloadBitRate))
    }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.downloadBitRate)
    }
  }

  /// The phone's streaming limit on cellular, from the same choices.
  static var cellularBitRate: String {
    get {
      TranscodingSettings.offeredBitRate(
        UserDefaults.standard.string(forKey: UserDefaultsKeys.cellularBitRate))
    }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.cellularBitRate)
    }
  }

  /// Whether the phone streams on cellular at all. On by default.
  static var streamOnCellular: Bool {
    get { UserDefaults.standard.object(forKey: UserDefaultsKeys.streamOnCellular) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.streamOnCellular) }
  }

  /// Whether a smart mix's songs say why they were picked. On by default.
  static var showMixReasons: Bool {
    get { UserDefaults.standard.object(forKey: UserDefaultsKeys.showMixReasons) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.showMixReasons) }
  }

  /// The watch's playback and download settings follow the iPhone's (Link.PhoneState).
  static var settingsFollowPhone: Bool {
    get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.settingsFollowPhone) }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.settingsFollowPhone) }
  }

  /// The iPhone shares its playback and download settings with the watch
  /// (Link.PhoneState). On by default.
  static var shareWatchSettings: Bool {
    get {
      UserDefaults.standard.object(forKey: UserDefaultsKeys.shareWatchSettings) as? Bool ?? true
    }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.shareWatchSettings) }
  }

  /// Downloads may use cellular data: the watch's own link (Wi-Fi and the
  /// paired iPhone always can), or the iPhone's. Off by default.
  static var downloadOverCellular: Bool {
    get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.downloadOverCellular) }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.downloadOverCellular) }
  }

  static var streamCacheMaxSize: Int64 {
    get {
      let stored = UserDefaults.standard.object(forKey: UserDefaultsKeys.streamCacheMaxSize)
      return (stored as? Int64) ?? 500 * 1024 * 1024
    }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.streamCacheMaxSize)
    }
  }

  static var keepPlaying: Bool {
    get {
      return UserDefaults.standard.bool(forKey: UserDefaultsKeys.keepPlaying)
    }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.keepPlaying)
    }
  }

  /// A cellular download setting changed while the downloads could not be
  /// restarted; kept so a relaunch in between still restarts them.
  static var downloadsRestartOnActivation: Bool {
    get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.downloadsRestartOnActivation) }
    set {
      UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.downloadsRestartOnActivation)
    }
  }

  /// Whether the queue is saved to the server and another device's saved
  /// queue offered. Off by default.
  static var syncQueue: Bool {
    get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.syncQueue) }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.syncQueue) }
  }

  /// Whether downloaded playlists follow the server's lists by themselves
  /// (`PlaylistSync`). Off by default: a download then stays as it is until
  /// its Update or a change made on this device.
  static var syncPlaylists: Bool {
    get { UserDefaults.standard.bool(forKey: UserDefaultsKeys.syncPlaylists) }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.syncPlaylists) }
  }

  /// The `changed` stamp of the saved queue each account last took over or
  /// turned down; that queue is not offered again.
  static var handledQueueChanges: [String: String] {
    get {
      UserDefaults.standard.dictionary(forKey: UserDefaultsKeys.handledQueueChanges)
        as? [String: String] ?? [:]
    }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.handledQueueChanges) }
  }

  /// Whether songs play at the level their ReplayGain tag gives (`Loudness`).
  /// Off by default.
  static var normalizeVolume: Bool {
    get { UserDefaults.standard.normalizeVolume }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.normalizeVolume) }
  }

  /// "Volume boost": one of `Loudness.boosts`, in dB. Off by default.
  static var volumeBoost: Int {
    get { UserDefaults.standard.volumeBoost }
    set { UserDefaults.standard.set(newValue, forKey: UserDefaultsKeys.volumeBoost) }
  }

  /// How far smart mixes reach past the favourites (Taste's Mix variety).
  static var mixVariety: MixRanker.Variety {
    get {
      UserDefaults.standard.string(forKey: UserDefaultsKeys.mixVariety)
        .flatMap(MixRanker.Variety.init) ?? .balanced
    }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: UserDefaultsKeys.mixVariety) }
  }
}

extension UserDefaults {
  /// "Normalize volume" and "Volume boost" under their keys, as properties
  /// the player can observe: the Settings screens and the watch link write
  /// the keys themselves.
  @objc dynamic var normalizeVolume: Bool { bool(forKey: UserDefaultsKeys.normalizeVolume) }
  @objc dynamic var volumeBoost: Int { integer(forKey: UserDefaultsKeys.volumeBoost) }

  // The other settings the iPhone shares with the watch, each named as its
  // key so the iPhone's link can observe a write: the values are read
  // through `UserDefaultsManager`, which knows their defaults.
  @objc dynamic var shareWatchSettings: Any? { object(forKey: UserDefaultsKeys.shareWatchSettings) }
  @objc dynamic var cellularBitRate: Any? { object(forKey: UserDefaultsKeys.cellularBitRate) }
  @objc dynamic var downloadBitRate: Any? { object(forKey: UserDefaultsKeys.downloadBitRate) }
  @objc dynamic var keepPlaying: Any? { object(forKey: UserDefaultsKeys.keepPlaying) }
  @objc dynamic var downloadOverCellular: Any? {
    object(forKey: UserDefaultsKeys.downloadOverCellular)
  }
  @objc dynamic var mixVariety: Any? { object(forKey: UserDefaultsKeys.mixVariety) }
  @objc dynamic var showMixReasons: Any? { object(forKey: UserDefaultsKeys.showMixReasons) }
  @objc dynamic var syncQueue: Any? { object(forKey: UserDefaultsKeys.syncQueue) }
  @objc dynamic var syncSmartPlaylists: Any? { object(forKey: UserDefaultsKeys.syncPlaylists) }
}
