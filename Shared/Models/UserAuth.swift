//
//  UserAuth.swift
//  Ownwave
//

import Foundation

struct UserAuth: Codable {
  let id: String
  let name: String
  let username: String
  /// Read by nothing here, but kept in the stored login: earlier builds
  /// cannot read a stored login without it.
  let isAdmin: Bool
  let subsonicSalt: String
  let subsonicToken: String
  let token: String

  init(
    id: String, username: String, name: String, isAdmin: Bool,
    subsonicSalt: String = "", subsonicToken: String = "", token: String = ""
  ) {
    self.id = id
    self.name = name
    self.username = username
    self.isAdmin = isAdmin
    self.subsonicSalt = subsonicSalt
    self.subsonicToken = subsonicToken
    self.token = token
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)

    self.id = try container.decode(String.self, forKey: .id)
    self.name = try container.decode(String.self, forKey: .name)
    self.username = try container.decode(String.self, forKey: .username)
    self.isAdmin = try container.decodeIfPresent(Bool.self, forKey: .isAdmin) ?? false
    self.subsonicSalt = try container.decode(String.self, forKey: .subsonicSalt)
    self.subsonicToken = try container.decode(String.self, forKey: .subsonicToken)
    self.token = try container.decodeIfPresent(String.self, forKey: .token) ?? ""
  }
}
