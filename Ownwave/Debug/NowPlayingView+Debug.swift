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
  // cover. FLO_DEBUG_SHOWN_RATING=<0-5> draws the stars and their label at
  // that rating whatever the song's is, for screenshots of each label
  // without rating anything on the account.
  extension NowPlayingView {
    static let debugShownRating = ProcessInfo.processInfo.environment["FLO_DEBUG_SHOWN_RATING"]
      .flatMap(Int.init)
      .map { min(max($0, 0), 5) }

    func runDebugUpNext(_ show: () -> Void) async {
      guard ProcessInfo.processInfo.environment["FLO_DEBUG_UPNEXT"] == "1" else { return }
      try? await Task.sleep(for: .seconds(2))
      show()
      debugLog("up next hook")
    }
  }

  extension View {
    func debugPlayerSize() -> some View {
      debugScaled(sizeIn: "FLO_DEBUG_PLAYER_SIZE") {
        $0
          .safeAreaPadding(.top, 24)
          .safeAreaPadding(.bottom, 20)
          .frame(width: $1.width, height: $1.height)
          .clipped()
      }
    }
  }
#endif
