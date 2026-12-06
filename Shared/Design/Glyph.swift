//
//  Glyph.swift
//  Ownwave
//

import Foundation

/// The SF Symbols that stand for an album, an artist, a playlist and a
/// station on every screen: the glyph tiles, the placeholders and the
/// buttons that play them.
enum Glyph {
  static let album = "square.stack"
  static let artist = "music.mic"
  static let playlist = "music.note.list"
  /// Marks a playlist the server builds from rules.
  static let smartPlaylist = "line.3.horizontal.decrease"
  static let radio = "dot.radiowaves.up.forward"
}
