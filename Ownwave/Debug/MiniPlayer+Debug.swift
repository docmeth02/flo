//
//  MiniPlayer+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // FLO_DEBUG_RADIO=1 plays the first internet radio station from the mini
  // player a few seconds after launch, which opens Now Playing on it; with
  // FLO_DEBUG_PAUSE_AFTER=1 it pauses at once. FLO_DEBUG_RADIO=bar plays it
  // without opening Now Playing, so the mini player shows the station. The
  // station replaces the queue.
  // FLO_DEBUG_MINI_EMPTY=1 draws the mini player as if nothing were queued,
  // without clearing the queue.
  extension MiniPlayer {
    static let debugShowsEmpty = ProcessInfo.processInfo.environment["FLO_DEBUG_MINI_EMPTY"] == "1"

    func runDebugRadio(in scene: SceneModel) async {
      let mode = ProcessInfo.processInfo.environment["FLO_DEBUG_RADIO"]
      guard mode == "1" || mode == "bar" else { return }
      let radios = AppModel.shared.radios
      await radios.refresh()
      try? await Task.sleep(for: .seconds(3))
      guard let radio = radios.radios.first else { return debugLog("radio hook: no station") }
      if mode == "bar" {
        _ = AppModel.shared.player.playRadioItem(radio: radio)
      } else {
        scene.play(radio)
      }
      debugLog("radio hook: \(radio.name)")
    }
  }
#endif
