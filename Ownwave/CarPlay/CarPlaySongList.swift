//
//  CarPlaySongList.swift
//  Ownwave
//

import CarPlay
import Combine

/// A pushed list of songs: an album, a playlist, the cached songs or Up
/// Next, and the Liked tab's songs. The playing song's row shows it while
/// the list is on screen, and without the server the songs with no copy on
/// the phone are disabled. Its subscriptions end with it.
@MainActor final class SongListScreen {
  let template: CPListTemplate

  /// A song row by the id the queue uses; `marksPlaying` is false for Up
  /// Next's queued rows, since a song queued twice plays only once.
  private struct Row {
    let id: String
    let item: CPListItem
    var marksPlaying = true
  }

  private weak var controller: CarPlayController?
  private var rows: [Row] = []
  private var subscriptions = Set<AnyCancellable>()
  /// The songs loading; a newer load replaces it.
  private var loading: AnyCancellable?

  /// A list over `template`, which the Liked tab brings along.
  init(template: CPListTemplate, controller: CarPlayController) {
    self.template = template
    self.controller = controller
    observePlaying()
    observeReachability()
  }

  convenience init(title: String, controller: CarPlayController) {
    self.init(template: CPListTemplate(title: title, sections: []), controller: controller)
  }

  /// The album's songs as the phone loads them: the downloaded ones at once,
  /// then the server's list. A downloaded playlist opened as an album loads
  /// as a playlist.
  static func album(_ album: Album, controller: CarPlayController) -> SongListScreen {
    let screen = SongListScreen(title: album.name, controller: controller)
    screen.load(controller.albums.loadSongs(of: album), numbered: !album.isPlaylist) { songs in
      var loaded = album
      loaded.songs = songs
      return loaded
    }
    return screen
  }

  /// The playlist plays as an album, so its songs keep it as their origin.
  /// While it is open, a change to it the library list shows, such as an
  /// edit on the phone, songs an update removed from its download and the
  /// end of an update that brought songs load its songs again.
  static func playlist(_ playlist: Playlist, controller: CarPlayController) -> SongListScreen {
    let screen = SongListScreen(title: playlist.name, controller: controller)
    screen.load(playlist, refreshing: false)
    let id = playlist.id
    let albums = controller.albums
    let changes = albums.$playlists.combineLatest(albums.$songsRevision)
      .compactMap { playlists, revisions in
        playlists.first { $0.id == id }?.songsStamp(revision: revisions[id] ?? 0)
      }
      .removeDuplicates()
      .dropFirst()
      .map { _ in }
    let removals = DownloadSession.shared.songsRemoved.filter { $0 == id }.map { _ in }
    let updates = PlaylistSync.shared.$pending
      .map { $0.contains(id) }
      .removeDuplicates()
      .dropFirst()
      .filter { !$0 }
      .map { _ in }
    changes.merge(with: removals, updates)
      .debounce(for: CarPlayController.settle, scheduler: DispatchQueue.main)
      .sink { [weak screen] in
        screen?.load(albums.playlists.first { $0.id == id } ?? playlist, refreshing: true)
      }
      .store(in: &screen.subscriptions)
    return screen
  }

  /// The songs in the stream cache, most recently played first.
  static func cached(controller: CarPlayController) -> SongListScreen {
    let screen = SongListScreen(title: "Cached", controller: controller)
    let songs = StreamCacheManager.shared.getCachedSongs()
    screen.template.updateSections([screen.songSection(SongCollection.cached(songs))])
    return screen
  }

  /// The playing song, then the rest of the play order under its source.
  static func upNext(controller: CarPlayController) -> SongListScreen {
    let screen = SongListScreen(title: "Up Next", controller: controller)
    screen.template.emptyViewTitleVariants = ["Nothing up next."]
    screen.showUpNext()
    let player = controller.player
    Publishers.CombineLatest(player.$queue, player.$activeQueueIdx)
      .dropFirst()
      .debounce(for: CarPlayController.settle, scheduler: DispatchQueue.main)
      .sink { [weak screen] _ in screen?.showUpNext() }
      .store(in: &screen.subscriptions)
    return screen
  }

  // MARK: - Rows

  /// One row per song of `collection`, at most `limit` or as many as a list
  /// shows; a tap plays the collection from that song. Numbered rows (an
  /// album's) show the track number and the length, the others the cover
  /// and the artist.
  func songSection(
    _ collection: some Playable, header: String? = nil, numbered: Bool = false,
    limit: Int? = nil
  ) -> CPListSection {
    guard let controller else { return CPListSection(items: []) }
    let images = controller.images
    let size = CarPlayImages.rowSize
    var covers: [CarPlayImages.Cover] = []
    rows = collection.songs.prefix(limit ?? CPListTemplate.maximumItemCount).enumerated().map {
      index, song in
      let item: CPListItem
      if numbered {
        item = CPListItem(
          text: song.title, detailText: song.duration.minuteSecond,
          image: song.trackNumber > 0 ? images.number(song.trackNumber, size: size) : nil)
      } else {
        item = CPListItem(
          text: song.title, detailText: song.artist, image: images.tile(Glyph.album, size: size))
        covers.append(.row(item, albumId: song.albumId))
      }
      item.playingIndicatorLocation = .trailing
      item.handler = { [weak controller] _, completion in
        // Offline only the songs on the phone are queued, from this one on.
        let before = DownloadStore.playableNow(Array(collection.songs[..<index]))
        let from = DownloadStore.playableNow(Array(collection.songs[index...]))
        var playable = collection
        playable.songs = before + from
        if let controller, controller.confirmSignedIn() {
          // A row not yet disabled as the connection went.
          if from.first?.playbackID != song.playbackID {
            controller.presentMessage(.notAvailableOffline)
          } else if controller.player.playItem(item: playable, startingAt: before.count) {
            controller.showNowPlaying()
          }
        }
        completion()
      }
      return Row(id: song.playbackID, item: item)
    }
    images.loadCovers(covers, size: size)
    updatePlaying()
    updateEnabled()
    return CPListSection(items: rows.map(\.item), header: header, sectionIndexTitle: nil)
  }

  /// The playlist's songs, as the phone loads them. `refreshing` keeps the
  /// songs shown until the server's list is here.
  private func load(_ playlist: Playlist, refreshing: Bool) {
    guard let controller else { return }
    load(
      controller.albums.loadSongs(of: playlist), numbered: false,
      empty: playlist.emptyText,
      refreshing: refreshing
    ) { songs in
      var loaded = playlist
      loaded.songs = songs
      return Album(from: loaded)
    }
  }

  /// Shows each list `stream` yields under a Shuffle row; `playable` makes
  /// the album the player takes of the songs. A song loader's stream gives
  /// the device's songs, then the server's: `empty` is what an empty list
  /// from the server says, while without it an empty list counts as songs
  /// that could not be loaded.
  /// `refreshing` skips the device's list, so the rows shown stay until the
  /// server answers, and stay when it cannot be asked.
  private func load(
    _ stream: AsyncStream<CollectionSongs.List>, numbered: Bool, empty: String? = nil,
    refreshing: Bool = false, as playable: @escaping ([Song]) -> Album
  ) {
    if !refreshing { template.showsSpinnerWhileEmpty = true }
    let task = Task { [weak self] in
      var isListed = false
      for await list in stream {
        guard let self else { return }
        isListed = list.isListed
        if refreshing, !isListed { continue }
        if list.songs.isEmpty, isListed, let empty {
          rows = []
          template.emptyViewTitleVariants = [empty]
          template.updateSections([])
        } else {
          show(playable(list.songs), numbered: numbered)
        }
      }
      guard let self, !Task.isCancelled else { return }
      template.showsSpinnerWhileEmpty = false
      // Nothing to show and no list from the server, or one without songs
      // and nothing to say of it: there was no server to ask, also after a
      // refresh that cut the first load short, or the songs could not be had.
      if rows.isEmpty, !isListed || empty == nil {
        template.emptyViewTitleVariants = [CollectionSongs.unavailableText]
      }
    }
    loading = AnyCancellable(task.cancel)
  }

  private func show(_ collection: Album, numbered: Bool) {
    guard let controller, !collection.songs.isEmpty else { return }
    let shuffle = CPListItem(
      text: "Shuffle", detailText: collection.songs.countAndLength,
      image: controller.images.tile("shuffle", size: CarPlayImages.rowSize))
    shuffle.handler = { [weak controller] _, completion in
      var playable = collection
      playable.songs = DownloadStore.playableNow(collection.songs)
      if let controller, controller.confirmSignedIn() {
        if playable.songs.isEmpty {
          controller.presentMessage(.notAvailableOffline)
        } else if controller.player.shuffleItem(item: playable) {
          controller.showNowPlaying()
        }
      }
      completion()
    }
    let songs = songSection(
      collection, numbered: numbered, limit: CPListTemplate.maximumItemCount - 1)
    template.updateSections([CPListSection(items: [shuffle]), songs])
  }

  private func showUpNext() {
    guard let controller else { return }
    let player = controller.player
    guard let current = player.nowPlaying else {
      rows = []
      return template.updateSections([])
    }
    let images = controller.images
    let size = CarPlayImages.rowSize
    var covers: [CarPlayImages.Cover] = []
    var rows: [Row] = []
    func row(_ entry: QueueEntity, at index: Int, isCurrent: Bool) -> CPListItem {
      let artist = entry.artistName ?? "Unknown"
      let reason = isCurrent ? nil : RecommendationLog.shared.shownReason(for: entry)
      let item = CPListItem(
        text: entry.songName ?? "Unknown",
        detailText: reason.map { "\(artist) · \($0.label)" } ?? artist,
        image: images.tile(Glyph.album, size: size))
      item.playingIndicatorLocation = .trailing
      item.handler = { [weak controller] _, completion in
        // The queue may have changed since the row was built.
        if let player = controller?.player, !isCurrent, player.queue.indices.contains(index),
          player.queue[index] == entry
        {
          player.playFromQueue(idx: index)
        }
        controller?.showNowPlaying()
        completion()
      }
      covers.append(.row(item, albumId: entry.albumId ?? ""))
      rows.append(Row(id: entry.id ?? "", item: item, marksPlaying: isCurrent))
      return item
    }
    let nowPlaying = CPListSection(
      items: [row(current, at: player.activeQueueIdx, isCurrent: true)], header: "Now Playing",
      sectionIndexTitle: nil)
    let queued = player.upNext.indices.prefix(CPListTemplate.maximumItemCount - 1)
      .map { row(player.queue[$0], at: $0, isCurrent: false) }
    let source = player.upNextSource
    self.rows = rows
    images.loadCovers(covers, size: size)
    updatePlaying()
    updateEnabled()
    template.updateSections(
      queued.isEmpty
        ? [nowPlaying]
        : [
          nowPlaying,
          CPListSection(
            items: queued, header: source.isEmpty ? nil : source, sectionIndexTitle: nil),
        ])
  }

  // MARK: - Playing and offline state

  /// Follows the player while the list is on screen, the playing row's
  /// progress at most once a second; a hidden list does nothing.
  private func observePlaying() {
    guard let controller else { return }
    let player = controller.player
    let template = template
    controller.$visible
      .map { $0 === template }
      .removeDuplicates()
      .map { shown -> AnyPublisher<Void, Never> in
        guard shown else { return Empty().eraseToAnyPublisher() }
        return Publishers.Merge(
          Publishers.CombineLatest3(player.$queue, player.$activeQueueIdx, player.$isPlaying)
            .map { _ in },
          player.clock.$progress
            .throttle(for: .seconds(1), scheduler: DispatchQueue.main, latest: true)
            .map { _ in }
        )
        .eraseToAnyPublisher()
      }
      .switchToLatest()
      // Published values are set after their subscribers hear of them.
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.updatePlaying() }
      .store(in: &subscriptions)
  }

  private func observeReachability() {
    controller?.reachability
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in self?.updateEnabled() }
      .store(in: &subscriptions)
  }

  private func updatePlaying() {
    guard let player = controller?.player else { return }
    let current = player.nowPlayingId
    let progress = CGFloat(player.clock.clampedProgress)
    for row in rows where row.marksPlaying {
      let isCurrent = row.id == current
      let playing = isCurrent && player.isPlaying
      if row.item.isPlaying != playing { row.item.isPlaying = playing }
      let rowProgress = isCurrent ? progress : 0
      if row.item.playbackProgress != rowProgress { row.item.playbackProgress = rowProgress }
    }
  }

  /// Without the server only songs downloaded or cached on the phone play.
  private func updateEnabled() {
    let local =
      ConnectivityMonitor.shared.canReachServer ? nil : DownloadStore.localMediaFileIds()
    for row in rows {
      let enabled = local?.contains(row.id) ?? true
      if row.item.isEnabled != enabled { row.item.isEnabled = enabled }
    }
  }
}
