//
//  AppLaunch.swift
//  Ownwave
//

import AVFoundation

/// What both apps do once at launch, before the first screen.
enum AppLaunch {
  #if DEBUG
    /// The process runs tests, as their host or as the test runner itself:
    /// nothing in it may use the simulator's own login.
    static let hostsTests =
      ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  #endif

  @MainActor static func warmUp() {
    do {
      try AVAudioSession.sharedInstance().setCategory(
        .playback, mode: .default, policy: .longFormAudio)
    } catch {
      RequestLog.shared.trace("audio category not set: \(error.localizedDescription)")
    }

    // Starts the phone's network path monitor, so the first stream already
    // knows whether it is on cellular.
    _ = AppPlatform.isOnCellular
    StreamCacheManager.shared.reconcile()
    // Responses carry credentials, which must not stay in the shared disk cache.
    URLCache.shared.removeAllCachedResponses()

    // Created now, so its triggers exist and the scrobbles queued in an
    // earlier session go out at launch.
    _ = ScrobbleQueueManager.shared
    // Request times count from here.
    _ = RequestLog.shared
    // Imports the server's play log when the app becomes active.
    _ = ListeningHistoryStore.shared
    // Journal rows older than its windows only take space.
    PlaybackJournal.shared.pruneOld()
    // Sends rating edits the server has not confirmed yet.
    _ = RatingStore.shared
    // Restores the played mixes, and is there to forget them on a logout.
    _ = RecommendationLog.shared
    // A relaunch for finished downloads delivers them to this session.
    _ = DownloadSession.shared
    // The songs' levels for "Normalize volume", before the first one plays.
    Loudness.shared.load()
    // Finishes the playlist updates a relaunch interrupted.
    PlaylistSync.shared.start()

    #if DEBUG
      SmartPlaybackService.shared.runDebugLaunchActions()
    #endif
  }
}
