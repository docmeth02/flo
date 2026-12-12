//
//  SceneModel.swift
//  Ownwave
//

import Combine
import SwiftUI

/// What one window shows over its tabs: Now Playing, Settings as a sheet,
/// the playlist editors, Add to Playlist, the toast and the first-run tour. The player is the app's, so the actions
/// that start something play on it and present the result here only.
@MainActor
final class SceneModel: ObservableObject {
  @Published var isNowPlayingPresented = false
  /// Now Playing shows Up Next: the pager's second page, or the panel under
  /// the player opened.
  @Published var showsQueue = false
  /// Settings as a sheet, in a regular width window.
  @Published var isSettingsPresented = false
  /// A playlist editor's sheet and what it opens with.
  @Published var editing: PlaylistEditing?
  /// Add to Playlist's sheet and the songs it adds.
  @Published var adding: PlaylistAddition?
  /// The sidebar's New Playlist waits to hear which kind.
  @Published var asksPlaylistKind = false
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
    case newSmart(SmartRules.Rule?)
    /// The rules of a playlist the editor can read.
    case rules(Playlist)
    /// A new playlist of picked songs.
    case newList
    /// The songs of a playlist of picked songs, `adding` with its song
    /// search open.
    case songs(Playlist, adding: Bool)

    var id: String {
      switch self {
      case .newSmart: "new"
      case .newList: "new-list"
      case .rules(let playlist), .songs(let playlist, _): playlist.id
      }
    }
  }

  /// What Add to Playlist adds, and how its sheet names it.
  struct PlaylistAddition: Identifiable {
    enum Source {
      case songs([Song])
      /// All its songs, which are asked for when a playlist is picked.
      case album(Album)
    }

    let id = UUID()
    let source: Source
    /// "METAL FORTH", a song's title, "Queue".
    let title: String
    /// "BABYMETAL · 13 songs".
    let detail: String
    /// The album whose cover stands for it.
    let coverAlbumId: String
    /// The name a new playlist of it starts with.
    let suggestedName: String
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

  // Ends with the window.
  private var logout: NSObjectProtocol?

  init() {
    logout = SessionEvents.onLogout { [weak self] in self?.signedOut() }
  }

  deinit {
    if let logout { SessionEvents.remove(logout) }
  }

  /// A logout ends a tour; `tourSeen` is only set at its end, so it starts
  /// over after the next login instead of halfway. What the window presented
  /// was the signed-out account's.
  private func signedOut() {
    tour = nil
    closePresentations()
    dismissToast()
  }

  /// A playlist draft or an addition is open: it is left only through its
  /// own Cancel, its Save or a logout, so nothing else may present or
  /// navigate.
  var holdsDraft: Bool { editing != nil || adding != nil }

  /// Clears the window for something to present or navigate to, unless a
  /// draft is open; false then, and nothing changed.
  func takeOver() -> Bool {
    guard !holdsDraft else { return false }
    closePresentations()
    return true
  }

  /// Closes Now Playing, the Settings sheet and what a playlist asked.
  func closePresentations() {
    isNowPlayingPresented = false
    isSettingsPresented = false
    editing = nil
    adding = nil
    asksPlaylistKind = false
    renaming = nil
    deleting = nil
  }

  /// Up Next's Clear, with the toast to take it back.
  func clearUpNext() {
    showUndo(of: player.clearUpNext(), "Cleared Up Next")
  }

  /// The toast for rows taken out of Up Next, whose Undo puts them back
  /// where they were; none when nothing was taken out.
  func showUndo(of removed: [RemovedQueueEntry], _ text: String) {
    guard !removed.isEmpty else { return }
    show(text) { [player] in player.undoRemove(removed) }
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
    guard takeOver() else { return }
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

  /// Asks which kind a new playlist is, where no menu can: a sidebar action
  /// is a plain action to the system.
  func askPlaylistKind() {
    guard ConnectivityMonitor.shared.canReachServer else { return show(.notAvailableOffline) }
    asksPlaylistKind = true
  }

  /// Opens the editor on a new smart playlist, in place of Now Playing and
  /// Settings.
  func newSmartPlaylist(startingWith rule: SmartRules.Rule? = nil) {
    present(.newSmart(rule))
  }

  /// Only rules the editor can read: it never writes over others.
  func editRules(of playlist: Playlist) {
    guard playlist.hasEditableRules else { return }
    present(.rules(playlist))
  }

  /// Opens the editor on a new playlist of picked songs.
  func newPlaylist() {
    present(.newList)
  }

  /// `adding` opens the editor on its song search, as for a playlist that
  /// has no songs yet.
  func editSongs(of playlist: Playlist, adding: Bool = false) {
    guard playlist.hasEditableSongs else { return }
    present(.songs(playlist, adding: adding))
  }

  /// Opens Add to Playlist over whatever shows, Now Playing included, so it
  /// takes nothing over.
  func addToPlaylist(_ addition: PlaylistAddition) {
    guard ConnectivityMonitor.shared.canReachServer else { return show(.notAvailableOffline) }
    guard !holdsDraft else { return }
    adding = addition
  }

  /// Add to Playlist for the whole queue in its play order, the songs
  /// already played included; a station has none.
  func addQueueToPlaylist() {
    let songs = player.queue.filter { !$0.isLiveRadio }.map(Song.init(from:))
    guard let first = songs.first else { return }
    let source = player.sourceName.isEmpty ? "Queue" : player.sourceName
    addToPlaylist(
      PlaylistAddition(
        source: .songs(songs), title: "Queue", detail: songs.countAndLength,
        coverAlbumId: first.albumId,
        suggestedName: "\(source), \(Date().formatted(.dateTime.day().month(.wide)))"))
  }

  private func present(_ editing: PlaylistEditing) {
    guard ConnectivityMonitor.shared.canReachServer else { return show(.notAvailableOffline) }
    guard takeOver() else { return }
    self.editing = editing
  }

  /// Shows the reason when the server did not take the name.
  func rename(_ playlist: Playlist, to name: String) async {
    await changed("Could not rename the playlist") {
      try await self.app.albums.rename(playlist, to: name)
    }
  }

  /// Deletes the playlist on the server, and its download here with it.
  func delete(_ playlist: Playlist) async {
    await changed("Could not delete the playlist") { try await self.app.albums.delete(playlist) }
  }

  private func changed(_ failure: String, _ change: () async throws -> Void) async {
    do {
      try await change()
    } catch {
      showFailure(failure, for: error)
    }
  }

  /// Says why a playlist change failed: `text`, that the server cannot be
  /// reached, or that an album has no songs. A change cut off, by a logout
  /// or its closed sheet, says nothing.
  func showFailure(_ text: String, for error: Error) {
    if error is CancellationError { return }
    if let empty = error as? Album.NoTracks { return show(empty.localizedDescription) }
    show(ConnectivityMonitor.shared.canReachServer ? text : .notAvailableOffline)
  }

  /// Brings a playlist's download to the songs the server lists now and
  /// says how it went.
  func update(_ playlist: Playlist) async {
    if let message = await PlaylistSync.shared.update(playlist).message { show(message) }
  }

  /// Stops a playlist's download and its update.
  func cancelDownload(of playlist: Playlist) {
    CollectionDownload.cancel(playlist.id)
  }

  /// A download that started says how: at which bitrate, or that it waits
  /// for Wi-Fi.
  private func announce(_ outcome: CollectionDownload.Outcome) {
    guard outcome == .ready else {
      if let text = outcome.message(device: AppPlatform.deviceName) { show(text) }
      return
    }
    let bitRate = UserDefaultsManager.downloadBitRate
    if AppPlatform.isOnCellular, !UserDefaultsManager.downloadOverCellular {
      show("Downloads when on Wi-Fi")
    } else {
      show("Downloading \(TranscodingSettings.phrase(bitRate))")
    }
  }
}

extension SceneModel.PlaylistAddition {
  /// A song: its title over its artist, with its album's cover.
  init(song: Song) {
    self.init(
      source: .songs([song]), title: song.title, detail: song.artist, coverAlbumId: song.albumId,
      suggestedName: song.title)
  }

  /// An album: its name over "Artist · 13 songs", the count only while its
  /// songs are loaded.
  init(album: Album) {
    let count = album.songs.isEmpty ? nil : counted(album.songs.count, "song")
    self.init(
      source: .album(album), title: album.name,
      detail: [album.albumArtist, count].compactMap { $0 }.joined(separator: " · "),
      coverAlbumId: album.id, suggestedName: album.name)
  }
}
