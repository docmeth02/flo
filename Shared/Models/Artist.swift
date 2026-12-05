//
//  Artist.swift
//  Ownwave
//

import Foundation

struct Artist: Codable, Hashable, Identifiable {
  // Hashed by its id, but equal only with the same fields: a list whose
  // artists gained their roles, a picture or a like is another list to a
  // view or a memo that compares it.
  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }

  let id, name: String
  let albumCount: Int
  let mbzArtistID: String?
  var starred = false
  /// 1 to 5; nil when unrated (Navidrome leaves out a rating of 0).
  var rating: Int?
  /// What the server credits the artist as ("albumartist", "artist",
  /// "composer", …); empty when unknown, as from a list cached before the
  /// roles were kept.
  var roles: Set<String> = []
  /// The server has a picture of the artist, under the cover id `imageId`.
  var hasImage = false

  enum CodingKeys: String, CodingKey {
    case id, name, albumCount, starred, rating, roles, hasImage
    case mbzArtistID = "mbzArtistId"
  }

  /// What only the server's answer has: its counts per role, and the hash of
  /// the artist's picture when there is one.
  private enum ServerKeys: String, CodingKey {
    case stats, imageHash
  }

  private struct RoleKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
  }

  /// Has albums of its own, as opposed to a name credited on single tracks.
  /// An artist of unknown roles counts.
  var isAlbumArtist: Bool { roles.isEmpty || roles.contains("albumartist") }

  /// The cover id of the artist's picture.
  var imageId: String { "ar-\(id)" }
}

extension Artist {
  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.id = try container.decode(String.self, forKey: .id)
    self.name = try container.decode(String.self, forKey: .name)
    self.albumCount = try container.decodeIfPresent(Int.self, forKey: .albumCount) ?? 0
    self.mbzArtistID = try container.decodeIfPresent(String.self, forKey: .mbzArtistID)
    self.starred = try container.decodeIfPresent(Bool.self, forKey: .starred) ?? false
    self.rating = try container.decodeIfPresent(Int.self, forKey: .rating)

    // The server's answer, else the cached list's own fields.
    let server = try decoder.container(keyedBy: ServerKeys.self)
    if let stats = try? server.nestedContainer(keyedBy: RoleKey.self, forKey: .stats) {
      self.roles = Set(stats.allKeys.map(\.stringValue))
    } else {
      self.roles = try container.decodeIfPresent(Set<String>.self, forKey: .roles) ?? []
    }
    // A hash of another shape only costs the picture, not the list.
    if let hash = try? server.decodeIfPresent(String.self, forKey: .imageHash) {
      self.hasImage = !hash.isEmpty
    } else {
      self.hasImage = try container.decodeIfPresent(Bool.self, forKey: .hasImage) ?? false
    }
  }
}
