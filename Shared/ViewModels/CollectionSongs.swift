//
//  CollectionSongs.swift
//  Ownwave
//

import Foundation

/// The songs of an album or playlist screen, loaded once per screen: a
/// return from a screen pushed on top keeps them, also offline. A load cut
/// short by that push or left empty runs again on the next appear, and so
/// does one after `reload()`.
@MainActor
final class CollectionSongs: ObservableObject {
  @Published private(set) var songs: [Song] = []
  /// The server gave the songs shown, not only the device: none of them then
  /// means the list is empty, not that it could not be asked for.
  @Published private(set) var isListed = false
  /// A load is under way or about to start (the screen's first one, or the
  /// one `refresh()` or `reload()` asks for), and no songs are shown yet.
  @Published private(set) var isLoading = true
  /// The last load ended with no songs and no list from the server: the
  /// collection is not on the device and could not be asked for.
  @Published private(set) var isUnavailable = false
  /// What a screen says while `isUnavailable`: the server is away, or it
  /// was asked and gave no usable answer.
  static var unavailableText: String {
    ConnectivityMonitor.shared.canReachServer ? .songsNotLoaded : .notAvailableOffline
  }
  /// Bumped by `reload()`, so the screen's task runs again.
  @Published private(set) var reloads = 0
  private var isLoaded = false
  /// When the songs were last asked for.
  private var askedAt: Date?
  /// The next load replaces songs already shown.
  private var isRefresh = false
  /// Counts the loads: one a newer load took over from changes nothing more.
  private var loads = 0

  /// What a song loader's stream yields: the device's songs, then, with
  /// `isListed`, the server's list.
  typealias List = (songs: [Song], isListed: Bool)

  /// Shows each list `makeStream`'s stream yields. Once loaded the stream is
  /// not made at all, since a song loader asks the server as soon as it is.
  func load(_ makeStream: () -> AsyncStream<List>) async {
    guard !isLoaded else { return }
    loads += 1
    askedAt = Date()
    let load = loads
    let refreshes = isRefresh
    isRefresh = false
    isLoading = songs.isEmpty
    isUnavailable = false
    var gotServerList = false
    for await list in makeStream() {
      guard load == loads else { return }
      // A refresh keeps what is shown until the server's list is here.
      if refreshes, !list.isListed { continue }
      gotServerList = list.isListed
      songs = list.songs
      isListed = list.isListed
      // Nothing on the device, as after a removed download: the server's
      // list is still on its way.
      isLoading = songs.isEmpty && !isListed
    }
    guard load == loads else { return }
    // Cancelled, as by the push of a screen or a reload, it leaves both to
    // the load that follows.
    if !Task.isCancelled {
      isLoading = false
      isUnavailable = songs.isEmpty && !isListed
    }
    // Cut short before the server's list, the next load is a refresh still.
    if refreshes, !gotServerList, Task.isCancelled { isRefresh = true }
    isLoaded = !Task.isCancelled && !songs.isEmpty
  }

  /// Asks the server for the songs again and keeps the ones shown until it
  /// answers, as after a change to a playlist on screen.
  func refresh() {
    isLoaded = false
    isRefresh = true
    isLoading = songs.isEmpty
    isUnavailable = false
    reloads += 1
  }

  /// `refresh()` for songs asked for longer ago than a library list stays
  /// fresh, as when the app comes back to the front. Counted from the
  /// asking, so a server that does not answer is not asked at every return,
  /// and songs shown from the device alone are asked for again.
  func refreshIfStale() {
    guard let askedAt, Date().timeIntervalSince(askedAt) >= ListState.reloadAfter else { return }
    refresh()
  }

  /// Loads the songs again, as after a removed download.
  func reload() {
    isLoaded = false
    isListed = false
    isRefresh = false
    isLoading = songs.isEmpty
    isUnavailable = false
    reloads += 1
  }
}
