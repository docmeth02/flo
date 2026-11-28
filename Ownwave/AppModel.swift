//
//  AppModel.swift
//  Ownwave
//

import SwiftUI

/// Owns the view models for the app's whole life, so intents, widgets and
/// the car reach the player without a view. Each window presents what it
/// shows through its own `SceneModel`.
@MainActor
final class AppModel: ObservableObject {
  static let shared = AppModel()

  let auth = AuthViewModel()
  let player = PlayerViewModel()
  let albums = AlbumViewModel()
  /// The stations, one list for every screen and the car.
  let radios = RadiosViewModel()

  /// The window that became active last, where a toast without a window of
  /// its own shows.
  weak var front: SceneModel?

  private init() {
    // The next account must not see this one's stations.
    Self.onLogout { AppModel.shared.radios.reset() }
    PlayQueueSync.shared.attach(player)
  }

  /// Runs `action` on the main actor after every logout.
  static func onLogout(_ action: @escaping @MainActor () -> Void) {
    NotificationCenter.default.addObserver(forName: .didLogout, object: nil, queue: .main) { _ in
      Task { @MainActor in action() }
    }
  }

  /// Shows `text` in the window in front: for the watch link and the
  /// handoff, which belong to no window.
  func show(_ text: String, undo: (() -> Void)? = nil) {
    front?.show(text, undo: undo)
  }

  /// The liked lists for the screens and the car, by the view model's rule.
  var likedSongs: [Song] { albums.likedSongs(player) }
  var likedAlbums: [Album] { albums.likedAlbums }
  var likedArtists: [Artist] { albums.likedArtists }

  /// A station is a live stream, so none plays while streaming is off on
  /// cellular.
  var isRadioBlocked: Bool { TranscodingSettings.streamingBitRate == nil }

  /// Plays what Siri, Shortcuts, the Action Button or a widget asked for
  /// while the intent waits, so it also plays on a locked device. The player
  /// is called directly, as the car does, so Now Playing does not open over
  /// the lock screen.
  func perform(_ request: PlayRequest) async throws {
    // Signed out, a stale cache would build a mix the app cannot play.
    guard auth.isLoggedIn else { throw PlayFailure.signedOut }
    let played =
      switch request {
      case .something: await player.playSomething()
      case .artist(let id, let name): await player.playArtist(id: id, name: name)
      }
    if !played { throw PlayFailure.nothingPlayed }
  }
}
