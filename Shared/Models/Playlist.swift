//
//  Playlist.swift
//  Ownwave
//

import Foundation

struct Playlist: Codable, Identifiable, Hashable, Playable {
  let id: String
  var name: String
  let comment: String
  let ownerName: String
  let coverArtId: String?
  var songs: [Song] = []
  /// The server's counts, 0 when unknown.
  var songCount = 0
  var duration: Double = 0
  /// When it last changed, ISO 8601; empty when unknown.
  var updatedAt = ""
  /// The rules the server builds it from; nil for a playlist of picked songs.
  var rules: SmartRules?
  /// The id of the user it belongs to; empty when unknown.
  var ownerId = ""
  /// The server imports it from a file, which can replace rules saved here.
  var isImported = false
  var isPlaylist: Bool { true }
  var isSmart: Bool { rules != nil }
  /// The server's cover for it, a mosaic of its albums.
  var artId: String { coverArtId ?? Self.mosaicId(for: id) }

  /// The id of the server's mosaic cover for the playlist `id`.
  static func mosaicId(for id: String) -> String { id.hasPrefix("pl-") ? id : "pl-\(id)" }

  enum CodingKeys: String, CodingKey {
    case id
    case name
    case comment
    case ownerName
    case coverArtId
    case songs
    case songCount
    case duration
    case updatedAt
    case rules
    case ownerId
    case isImported = "sync"
  }

  init(
    id: String = "",
    name: String = "",
    comment: String = "",
    songs: [Song] = []
  ) {
    self.id = id
    self.name = name
    self.comment = comment
    self.ownerName = ""
    self.coverArtId = nil
    self.songs = songs
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.id = try container.decode(String.self, forKey: .id)
    self.name = try container.decode(String.self, forKey: .name)
    self.comment = try container.decode(String.self, forKey: .comment)
    self.ownerName = try container.decode(String.self, forKey: .ownerName)
    self.coverArtId = try container.decodeIfPresent(String.self, forKey: .coverArtId)
    self.songs = try container.decodeIfPresent([Song].self, forKey: .songs) ?? []
    self.songCount = try container.decodeIfPresent(Int.self, forKey: .songCount) ?? 0
    self.duration = try container.decodeIfPresent(Double.self, forKey: .duration) ?? 0
    self.updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
    // Rules never fail the list they come in: they are kept as they are.
    self.rules = (try? container.decodeIfPresent(SmartRules.self, forKey: .rules)) ?? nil
    self.ownerId = try container.decodeIfPresent(String.self, forKey: .ownerId) ?? ""
    self.isImported = try container.decodeIfPresent(Bool.self, forKey: .isImported) ?? false
  }
}

extension Playlist {
  /// What its songs follow from, for a screen that reloads them when it
  /// changes: a smart playlist's rules, since the server stamps its date at
  /// each build; for a playlist of picked songs its date and `revision`,
  /// which counts the changes made on this device that the date does not
  /// show.
  struct SongsStamp: Hashable {
    let rules: SmartRules?
    let updatedAt: String
    let revision: Int
  }

  func songsStamp(revision: Int) -> SongsStamp {
    SongsStamp(
      rules: rules, updatedAt: isSmart ? "" : updatedAt, revision: isSmart ? 0 : revision)
  }

  /// Whether `userId` may rename and delete it; a playlist whose owner is
  /// unknown belongs to nobody here.
  func isOwned(by userId: String?) -> Bool {
    !ownerId.isEmpty && ownerId == userId
  }

  var isOwned: Bool { isOwned(by: AuthService.shared.signedInUserId) }

  /// Whether its rules can be changed here: its owner's, understood by the
  /// editor, and not a file's that the server reads again.
  var hasEditableRules: Bool { isOwned && !isImported && rules?.tree != nil }

  /// Whether its songs can be picked here: its owner's playlist of picked
  /// songs, not a file's.
  var hasEditableSongs: Bool { isOwned && !isImported && !isSmart }
}
