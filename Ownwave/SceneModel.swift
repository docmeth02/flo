//
//  SceneModel.swift
//  Ownwave
//

import Combine
import SwiftUI

/// What one window shows over its tabs: Now Playing, Settings as a sheet,
/// the smart playlist editor, the toast and the first-run tour. The player is the app's, so the actions
/// that start something play on it and present the result here only.
@MainActor
final class SceneModel: ObservableObject {
  @Published var isNowPlayingPresented = false
  /// Now Playing shows Up Next: the pager's second page, or the panel under
  /// the player opened.
  @Published var showsQueue = false
  /// Settings as a sheet, in a regular width window.
  @Published var isSettingsPresented = false
  /// The smart playlist editor's sheet and what it opens with.
  @Published var editing: PlaylistEditing?
  /// The playlist whose new name is asked for.
  @Published var renaming: Playlist?
  /// The playlist whose deletion waits to be confirmed.
  @Published var deleting: Playlist?
  @Published private(set) var toast: Toast?
  /// The first-run tour's step on screen; nil while no tour runs. The tabs
  /// take the tour to each step's screen.
  @Published var tour: TourStep? {
    didSet { if tour == nil, Self.touring === self { Self.touring = nil } }
  }

  /// The keyboard's Search and Settings, which the window's tabs carry out.
  let requests = PassthroughSubject<Request, Never>()

  enum Request {
    case search, settings
  }

  enum PlaylistEditing: Identifiable {
    /// A new smart playlist, starting with a rule when given.
    case new(SmartRules.Rule?)
    /// The rules of a playlist the editor can read.
    case rules(Playlist)

    var id: String {
      switch self {
      case .new: "new"
      case .rules(let playlist): playlist.id
      }
    }
  }

  struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let undo: (() -> Void)?

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
  }

  /// The window whose tour runs: only one window starts it.
  private static weak var touring: SceneModel?

  private var app: AppModel { .shared }
  private var player: PlayerViewModel { app.player }
  private var toastDismissal: Task<Void, Never>?
  private var logout: AnyCancellable?

  init() {
    // Ends with the window, unlike `AppModel.onLogout`.
    logout = NotificationCenter.default.publisher(for: .didLogout)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in MainActor.assumeIsolated { self?.signedOut() } }
  }

  /// A logout ends a tour; `tourSeen` is only set at its end, so it starts
  /// over after the next login instead of halfway. What the window presented
  /// was the signed-out account's.
  private func signedOut() {
    tour = nil
    closePresentations()
    dismissToast()
  }

  /// Closes Now Playing, the Settings sheet and what a playlist asked.
  func closePresentations() {
    isNowPlayingPresented = false
    isSettingsPresented = false
    editing = nil
    renaming = nil
    deleting = nil
  }

  /// Shows `text` at the bottom for a few seconds, with Undo when given.
  func show(_ text: String, undo: (() -> Void)? = nil) {
    let toast = Toast(text: text, undo: undo)
    self.toast = toast
    toastDismissal?.cancel()
    toastDismissal = Task {
      try? await Task.sleep(for: .seconds(3.8))
      guard !Task.isCancelled, self.toast == toast else { return }
      self.toast = nil
    }
  }

  func dismissToast() {
    toastDismissal?.cancel()
    toast = nil
  }

  /// Opens Now Playing on the player, or with `queue` on Up Next, in place
  /// of Settings.
  func showNowPlaying(queue: Bool = false) {
    isSettingsPresented = false
    editing = nil
    showsQueue = queue
    isNowPlayingPresented = true
  }

  /// Starts the tour at `step`, unless another window shows it.
  func startTour(at step: TourStep) {
    guard Self.touring == nil || Self.touring === self else { return }
    Self.touring = self
    tour = step
  }

  // MARK: - Playing

  // Each shows the player once something plays.

  func play(_ item: some Playable, startingAt index: Int = 0) {
    if player.playItem(item: item, startingAt: index) { showNowPlaying() }
  }

  func shuffle(_ item: some Playable) {
    if player.shuffleItem(item: item) { showNowPlaying() }
  }

  func playSomething() async {
    if await player.playSomething() { showNowPlaying() }
  }

  /// Takes over the queue another device saved, at its position, or says
  /// why its song cannot play here now.
  func adopt(_ offer: PlayQueueSync.Offer) {
    switch PlayQueueSync.shared.adopt(offer) {
    case .playing: showNowPlaying()
    case .unplayable(let reason): show(reason)
    case .dropped: break
    }
  }

  /// Top songs online, else the artist's songs on this device.
  func playArtist(id: String, name: String) async {
    if await player.playArtist(id: id, name: name) { showNowPlaying() }
  }

  /// The artist's songs in the library, shuffled; offline those on this
  /// device.
  func shuffleArtist(id: String, name: String) async {
    if await player.shuffleArtist(id: id, name: name) { showNowPlaying() }
  }

  /// Songs similar to the artist's; the outcome tells why none played.
  func playArtistRadio(_ artist: Artist) async -> PlayerViewModel.RadioOutcome {
    let outcome = await player.playArtistRadio(id: artist.id, name: artist.name)
    if outcome == .played { showNowPlaying() }
    return outcome
  }

  func play(_ radio: Radio) {
    guard !app.isRadioBlocked else { return show(.streamingBlocked) }
    if player.playRadioItem(radio: radio) { showNowPlaying() }
  }

  // MARK: - Downloading

  /// Downloads the songs of an album this device does not have yet.
  func download(_ album: Album) {
    Task { announce(await CollectionDownload.start(album)) }
  }

  /// Downloads a playlist with its mosaic cover.
  func download(_ playlist: Playlist) {
    Task { announce(await CollectionDownload.start(playlist)) }
  }

  // MARK: - Playlists

  // Each needs the server: a change is sent at once and never kept for later.

  /// Opens the editor on a new smart playlist, in place of Now Playing and
  /// Settings.
  func newSmartPlaylist(startingWith rule: SmartRules.Rule? = nil) {
    present(.new(rule))
  }

  /// Only rules the editor can read: it never writes over others.
  func editRules(of playlist: Playlist) {
    guard playlist.hasEditableRules else { return }
    present(.rules(playlist))
  }

  private func present(_ editing: PlaylistEditing) {
    guard ConnectivityMonitor.shared.canReachServer else { return show(.notAvailableOffline) }
    closePresentations()
    self.editing = editing
  }

  /// False, with the reason shown, when the server did not take the name.
  @discardableResult
  func rename(_ playlist: Playlist, to name: String) async -> Bool {
    await changed("Could not rename the playlist") {
      try await self.app.albums.rename(playlist, to: name)
    }
  }

  /// Deletes the playlist on the server, and its download here with it.
  @discardableResult
  func delete(_ playlist: Playlist) async -> Bool {
    await changed("Could not delete the playlist") { try await self.app.albums.delete(playlist) }
  }

  private func changed(_ failure: String, _ change: () async throws -> Void) async -> Bool {
    do {
      try await change()
      return true
    } catch {
      show(ConnectivityMonitor.shared.canReachServer ? failure : .notAvailableOffline)
      return false
    }
  }

  /// Brings a smart playlist's download to the songs the server lists now.
  func update(_ playlist: Playlist) {
    Task {
      switch await PlaylistSync.shared.update(playlist) {
      case .started: show("Updating the download")
      case .updated: show("Download updated")
      case .upToDate: show("Already up to date")
      case .unavailable: show(.notAvailableOffline)
      case .empty: show("No songs match now. The download stays as it is.")
      case .notSaved: show("Could not start the update")
      case .superseded: break
      }
    }
  }

  /// Stops a playlist's download and its update.
  func cancelDownload(of playlist: Playlist) {
    PlaylistSync.shared.stop(playlist.id)
    DownloadSession.shared.cancel(collectionId: playlist.id)
  }

  private func announce(_ outcome: CollectionDownload.Outcome) {
    switch outcome {
    case .ready:
      let bitRate = UserDefaultsManager.downloadBitRate
      if AppPlatform.isOnCellular, !UserDefaultsManager.downloadOverCellular {
        show("Downloads when on Wi-Fi")
      } else {
        show("Downloading \(TranscodingSettings.phrase(bitRate))")
      }
    case .unavailable: show(.notAvailableOffline)
    case .downloaded: show("Already on this \(AppPlatform.deviceName)")
    case .accountChanged, .underway: break
    }
  }
}
