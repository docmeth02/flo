//
//  AlbumTracks.swift
//  Ownwave
//

import Foundation

extension Album {
  /// The server lists the album without songs.
  struct NoTracks: LocalizedError {
    var errorDescription: String? { "No songs found on this album" }
  }

  /// Its full track list from the server, in album order, for adding it to
  /// a playlist: the songs a screen holds may be only those downloaded.
  func tracks() async throws -> [Song] {
    let songs = try await LibraryAPI.getSongFromAlbum(id: id).sorted(by: Song.albumOrder)
    guard !songs.isEmpty else { throw NoTracks() }
    return songs
  }
}
