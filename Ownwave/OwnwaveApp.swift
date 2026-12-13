//
//  OwnwaveApp.swift
//  Ownwave
//

import SwiftUI
import UIKit

/// Hands each background session's events to its owner: the device's
/// downloads or the songs on their way to the watch.
final class AppDelegate: NSObject, UIApplicationDelegate {
  func application(
    _ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
    completionHandler: @escaping () -> Void
  ) {
    if identifier == WatchSend.identifier {
      WatchSend.shared.handleBackgroundEvents(completion: completionHandler)
    } else {
      DownloadSession.shared.handleBackgroundEvents(completion: completionHandler)
    }
  }
}

@main
struct OwnwaveApp: App {
  @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate

  init() {
    // First, since an intent can run right after a launch it caused.
    PlayRequest.handler = { try await AppModel.shared.perform($0) }
    AppLaunch.warmUp()
    if WatchLink.isSupported {
      _ = WatchSend.shared
      WatchLink.shared.activate()
    }
    // The Mac build has no widgets: it carries neither the extension nor the
    // App Group they read from.
    #if !targetEnvironment(macCatalyst)
      WidgetPublisher.shared.start()
    #endif
  }

  var body: some Scene {
    WindowGroup {
      RootView()
    }
    .commands { KeyCommands() }
  }
}

/// The hardware keyboard's shortcuts: the transport on the app's player,
/// Search and Settings in the window in front.
private struct KeyCommands: Commands {
  @ObservedObject private var player = AppModel.shared.player
  @ObservedObject private var auth = AppModel.shared.auth
  @FocusedObject private var scene: SceneModel?

  var body: some Commands {
    CommandMenu("Playback") {
      // As Now Playing's buttons; a station has no songs to skip.
      Group {
        Button(player.isPlaying ? "Pause" : "Play", action: player.togglePlayback)
          .keyboardShortcut(.space, modifiers: [])
        Group {
          Button("Next") { player.nextSong(userInitiated: true) }
            .keyboardShortcut(.rightArrow)
          Button("Previous", action: player.prevSong)
            .keyboardShortcut(.leftArrow)
        }
        .disabled(player.isLiveRadio)
      }
      .disabled(!auth.isLoggedIn || player.nowPlaying == nil)
    }
    // A Mac's Edit menu drops the item after the text editing group, whose
    // Find already takes Cmd-F.
    CommandGroup(after: AppPlatform.isMac ? CommandGroupPlacement.pasteboard : .textEditing) {
      Button("Search") { scene?.requests.send(.search) }
        .keyboardShortcut("f")
        .disabled(scene == nil || !auth.isLoggedIn)
    }
    CommandGroup(replacing: .appSettings) {
      Button("Settings") { scene?.requests.send(.settings) }
        .keyboardShortcut(",")
        .disabled(scene == nil || !auth.isLoggedIn)
    }
  }
}
