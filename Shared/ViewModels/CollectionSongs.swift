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
  /// Bumped by `reload()`, so the screen's task runs again.
  @Published private(set) var reloads = 0
  private var isLoaded = false
  /// When the songs shown were loaded.
  private var loadedAt: Date?
  /// The load under way replaces songs already shown.
  private var isRefresh = false

  /// Shows each list `makeStream`'s stream yields. Once loaded the stream is
  /// not made at all, since a song loader asks the server as soon as it is.
  func load(_ makeStream: () -> AsyncStream<[Song]>) async {
    guard !isLoaded else { return }
    // A song loader's stream gives the device's songs, then the server's.
    var lists = 0
    for await songs in makeStream() {
      lists += 1
      // A refresh keeps what is shown until the server's list is here.
      if isRefresh, lists == 1 { continue }
      self.songs = songs
      isListed = lists > 1
    }
    isRefresh = false
    isLoaded = !Task.isCancelled && !songs.isEmpty
    if isLoaded { loadedAt = Date() }
  }

  /// Asks the server for the songs again and keeps the ones shown until it
  /// answers, as after a change to a playlist on screen.
  func refresh() {
    isLoaded = false
    isRefresh = true
    reloads += 1
  }

  /// `refresh()` for songs loaded longer ago than a library list stays
  /// fresh, as when the app comes back to the front.
  func refreshIfStale() {
    guard let loadedAt, Date().timeIntervalSince(loadedAt) >= ListState.reloadAfter else { return }
    refresh()
  }

  /// Loads the songs again, as after a removed download.
  func reload() {
    isLoaded = false
    isListed = false
    isRefresh = false
    reloads += 1
  }
}
