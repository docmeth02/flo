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

  /// Shows each list `makeStream`'s stream yields. Once loaded the stream is
  /// not made at all, since a song loader asks the server as soon as it is.
  func load(_ makeStream: () -> AsyncStream<[Song]>) async {
    guard !isLoaded else { return }
    // A song loader's stream gives the device's songs, then the server's.
    var lists = 0
    for await songs in makeStream() {
      self.songs = songs
      lists += 1
      isListed = lists > 1
    }
    isLoaded = !Task.isCancelled && !songs.isEmpty
  }

  /// Loads the songs again, as after a removed download.
  func reload() {
    isLoaded = false
    isListed = false
    reloads += 1
  }
}
