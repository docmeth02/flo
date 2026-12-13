//
//  TourStep.swift
//  Ownwave
//

import Foundation

/// The first-run tour's steps, each pointing at one element of the app.
enum TourStep: CaseIterable {
  case play, rate, why, peek, taste, send

  /// Set once the tour ended, so it starts by itself only once.
  static let seenKey = "tourSeen"

  var title: String {
    switch self {
    case .play: .playSomething
    case .rate: "Rate as you listen"
    case .why: "Why this song"
    case .peek: "Up Next"
    case .taste: "Your Taste"
    case .send: "Send music to the watch"
    }
  }

  @MainActor var text: String {
    switch self {
    case .play:
      "One tap starts a smart mix built from your listening history. Siri, the Action button and the watch start the same mix."
    case .rate:
      "One star keeps a song out of every mix. Five stars brings it up more often."
    case .why: "Each song in a smart mix shows why it was picked."
    case .peek:
      // An iPad and a Mac show the queue beside or under the player, under it
      // when the window is taller than wide.
      if AppPlatform.isMac {
        "What plays next. Drag a song to move it or remove it from its menu; in a window taller than wide, click Up Next first to open the queue."
      } else if AppPlatform.isPad {
        "What plays next. Drag a song to move it or swipe it away; with the iPad upright, tap Up Next first to open the queue."
      } else {
        "Pull up past the player to see and edit the queue."
      }
    case .taste:
      "What Play Something learns from: 60 days of plays, likes, ratings and skips. Plays, likes and ratings live on your server, so the watch uses the same taste. Anything here can be undone."
    case .send:
      "Albums download on this iPhone over fast Wi-Fi, then move to the watch in the background. You can sign the watch in from here too, without typing on the wrist."
    }
  }

  /// The steps this device shows: without a watch to pair, the tour ends
  /// before sending music to one.
  static let steps = allCases.filter { $0 != .send || WatchLink.isSupported }

  /// The steps whose element is on Now Playing, which covers the tabs.
  var isOnNowPlaying: Bool { self == .rate || self == .why || self == .peek }

  /// "2 of 6", counted over the steps this device shows.
  var position: String { "\((Self.steps.firstIndex(of: self) ?? 0) + 1) of \(Self.steps.count)" }

  var next: TourStep? {
    Self.steps.firstIndex(of: self).flatMap { Self.steps.dropFirst($0 + 1).first }
  }
}
