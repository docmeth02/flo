//
//  Glyph.swift
//  Ownwave
//

import SwiftUI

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

/// A boosted song wears the star of the rating it has, an avoided one the
/// thumb of the action that set it, on a row as on the watch's player.
extension SongMark {
  var systemImage: String {
    switch self {
    case .liked: "heart.fill"
    case .boosted: "star.fill"
    case .avoided: "hand.thumbsdown.fill"
    }
  }

  var color: Color {
    switch self {
    case .liked: .liked
    case .boosted: .warning
    case .avoided: .destructive
    }
  }
}
