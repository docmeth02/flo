//
//  NowPlayingView+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_UPNEXT=1 shows the queue shortly
  // after Now Playing opens, for screenshots: the pager turns to Up Next, the
  // panel under the player opens. FLO_DEBUG_PLAYER_SIZE=<width>x<height> lays
  // Now Playing out at that size, scaled to fit, with an iPad's status bar
  // and home indicator, so the landscape arrangement can be shot on a
  // portrait simulator: the window canvas hook does not reach a full-screen
  // cover.
  extension NowPlayingView {
    func runDebugUpNext(_ show: () -> Void) async {
      guard ProcessInfo.processInfo.environment["FLO_DEBUG_UPNEXT"] == "1" else { return }
      try? await Task.sleep(for: .seconds(2))
      show()
      debugLog("up next hook")
    }
  }

  // FLO_DEBUG_RADIO=1 plays the first internet radio station from the mini
  // player a few seconds after launch, which opens Now Playing on it; with
  // FLO_DEBUG_PAUSE_AFTER=1 it pauses at once. The station replaces the queue.
  extension MiniPlayer {
    func runDebugRadio(in scene: SceneModel) async {
      guard ProcessInfo.processInfo.environment["FLO_DEBUG_RADIO"] == "1" else { return }
      let radios = AppModel.shared.radios
      await radios.refresh()
      try? await Task.sleep(for: .seconds(3))
      guard let radio = radios.radios.first else { return debugLog("radio hook: no station") }
      scene.play(radio)
      debugLog("radio hook: \(radio.name)")
    }
  }

  extension View {
    @ViewBuilder func debugPlayerSize() -> some View {
      let size = ProcessInfo.processInfo.environment["FLO_DEBUG_PLAYER_SIZE"]?
        .split(separator: "x").compactMap { Double($0) }
      if let size, size.count == 2 {
        GeometryReader { proxy in
          let scale = min(proxy.size.width / size[0], proxy.size.height / size[1])
          self
            .safeAreaPadding(.top, 24)
            .safeAreaPadding(.bottom, 20)
            .frame(width: size[0], height: size[1])
            .clipped()
            .scaleEffect(scale)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
      } else {
        self
      }
    }
  }
#endif
