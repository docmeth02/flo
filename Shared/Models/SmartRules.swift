//
//  SmartRules.swift
//  Ownwave
//

import Foundation

/// Any JSON value, kept as it came.
enum JSONValue: Codable, Hashable {
  case null
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([JSONValue].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: JSONValue].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null: try container.encodeNil()
    case .bool(let value): try container.encode(value)
    case .int(let value): try container.encode(value)
    case .double(let value): try container.encode(value)
    case .string(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }
}

/// A smart playlist's rules, which the server stores and evaluates
/// (Navidrome's criteria JSON). Kept as they came, so rules another client
/// made survive untouched; `tree` is what the editor understands of them.
struct SmartRules: Codable, Hashable {
  let raw: JSONValue

  init(from decoder: any Decoder) throws {
    raw = try JSONValue(from: decoder)
  }

  func encode(to encoder: any Encoder) throws {
    try raw.encode(to: encoder)
  }

  /// The rules of an edited `tree`, with the refresh interval its order
  /// asks for.
  init(_ tree: Tree) {
    raw = tree.encoded
  }

  /// The rules as the editor holds them; nil when they use a field, a
  /// comparison or a key it does not know, or nest deeper than it goes.
  var tree: Tree? { Tree(raw) }
}

extension SmartRules {
  /// How deep groups nest in the editor, the outermost included.
  static let maxDepth = 3
  /// How long a random pick stays the same, so every device shows the same
  /// songs; other orders follow each change at once.
  static let randomRefresh = "1d"

  /// What a rule tests.
  enum Field: String, CaseIterable, Hashable {
    case artist
    case albumArtist = "albumartist"
    case album, title, genre, year
    case liked = "loved"
    case albumLiked = "albumloved"
    case artistLiked = "artistloved"
    case rating
    case albumRating = "albumrating"
    case artistRating = "artistrating"
    case playCount = "playcount"
    case lastPlayed = "lastplayed"
    case dateAdded = "dateadded"
    /// Membership of another playlist, which the server writes as
    /// `inPlaylist` with the playlist's id.
    case playlist

    enum Kind { case text, number, stars, flag, days, playlist }

    var kind: Kind {
      switch self {
      case .artist, .albumArtist, .album, .title, .genre: .text
      case .year, .playCount: .number
      case .rating, .albumRating, .artistRating: .stars
      case .liked, .albumLiked, .artistLiked: .flag
      case .lastPlayed, .dateAdded: .days
      case .playlist: .playlist
      }
    }

    var label: String {
      switch self {
      case .artist: "Artist"
      case .albumArtist: "Album artist"
      case .album: "Album"
      case .title: "Title"
      case .genre: "Genre"
      case .year: "Year"
      case .liked: "Liked"
      case .albumLiked: "Album liked"
      case .artistLiked: "Artist liked"
      case .rating: "Rating"
      case .albumRating: "Album rating"
      case .artistRating: "Artist rating"
      case .playCount: "Play count"
      case .lastPlayed: "Last played"
      case .dateAdded: "Date added"
      case .playlist: "Playlist"
      }
    }

    var comparisons: [Comparison] {
      switch kind {
      case .text: [.is, .isNot, .contains, .notContains]
      case .number: [.is, .isNot, .greater, .less, .range]
      case .stars: [.is, .isNot, .atLeast, .atMost]
      case .flag: [.is]
      case .days: [.inTheLast, .notInTheLast]
      case .playlist: [.is, .isNot]
      }
    }

    /// What a new rule on the field starts with.
    var initialValue: Value {
      switch kind {
      case .text: .text("")
      case .number: .number(self == .year ? Calendar.current.component(.year, from: Date()) : 0)
      case .stars: .number(4)
      case .flag: .flag(true)
      case .days: .number(30)
      case .playlist: .playlist("")
      }
    }
  }

  enum Comparison: String, Hashable {
    case `is`, isNot, contains, notContains
    case greater = "gt"
    case less = "lt"
    case range = "inTheRange"
    /// Stars from a number up or down, which the server has no word for:
    /// "at least 4" is sent as "greater than 3".
    case atLeast, atMost
    case inTheLast, notInTheLast

    func label(for field: Field) -> String {
      switch (self, field.kind) {
      case (.is, .playlist): "is in"
      case (.isNot, .playlist): "is not in"
      case (.is, _): "is"
      case (.isNot, _): "is not"
      case (.contains, _): "contains"
      case (.notContains, _): "does not contain"
      case (.greater, _): field == .year ? "after" : "more than"
      case (.less, _): field == .year ? "before" : "less than"
      case (.range, _): "in the range"
      case (.atLeast, _): "at least"
      case (.atMost, _): "at most"
      case (.inTheLast, _): "in the last"
      case (.notInTheLast, _): "not in the last"
      }
    }
  }

  enum Value: Hashable {
    case text(String)
    /// A count, a year, stars (0 is unrated) or days.
    case number(Int)
    case range(Int, Int)
    case flag(Bool)
    /// A playlist's id.
    case playlist(String)
  }

  /// One test. The id tells rows apart while editing; two rules that test
  /// the same are equal.
  struct Rule: Hashable, Identifiable {
    let id = UUID()
    var field: Field
    var comparison: Comparison
    var value: Value

    init(_ field: Field, _ comparison: Comparison? = nil, _ value: Value? = nil) {
      self.field = field
      self.comparison = comparison ?? field.comparisons[0]
      self.value = value ?? field.initialValue
    }

    /// The song is rated 5.
    static var boosted: Rule { Rule(.rating, .is, .number(5)) }
    /// The song is not rated 1.
    static var notAvoided: Rule { Rule(.rating, .isNot, .number(1)) }

    static func == (lhs: Rule, rhs: Rule) -> Bool {
      lhs.field == rhs.field && lhs.comparison == rhs.comparison && lhs.value == rhs.value
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(field)
      hasher.combine(comparison)
      hasher.combine(value)
    }

    /// The field changed: the comparison and value start over when the old
    /// ones do not fit it.
    mutating func setField(_ field: Field) {
      let keeps = field.kind == self.field.kind
      self.field = field
      if !field.comparisons.contains(comparison) { comparison = field.comparisons[0] }
      if !keeps { value = field.initialValue }
    }

    /// The comparison changed: a range and a single number turn into each
    /// other.
    mutating func setComparison(_ comparison: Comparison) {
      self.comparison = comparison
      switch (comparison, value) {
      case (.range, .number(let number)): value = .range(number, number)
      case (.range, .range): break
      case (_, .range(let lower, _)): value = .number(lower)
      default: break
      }
    }

    var isComplete: Bool {
      switch (field.kind, value) {
      case (.text, .text(let text)): !text.trimmingCharacters(in: .whitespaces).isEmpty
      case (.stars, .number(let stars)): (0...5).contains(stars)
      case (.days, .number(let days)): days >= 1
      case (.number, .number(let number)): number >= 0
      case (.number, .range(let lower, let upper)): lower >= 0 && lower <= upper
      case (.flag, .flag): true
      case (.playlist, .playlist(let id)): !id.isEmpty
      default: false
      }
    }
  }

  /// Rules of which all or any must hold.
  struct Group: Hashable, Identifiable {
    let id = UUID()
    var matchesAll = true
    var nodes: [Node] = []

    init(matchesAll: Bool = true, _ nodes: [Node] = []) {
      self.matchesAll = matchesAll
      self.nodes = nodes
    }

    static func == (lhs: Group, rhs: Group) -> Bool {
      lhs.matchesAll == rhs.matchesAll && lhs.nodes == rhs.nodes
    }

    func hash(into hasher: inout Hasher) {
      hasher.combine(matchesAll)
      hasher.combine(nodes)
    }

    /// The layers of groups from this one down.
    var depth: Int {
      1
        + (nodes.map {
          if case .group(let group) = $0 { group.depth } else { 0 }
        }.max() ?? 0)
    }

    var isComplete: Bool {
      !nodes.isEmpty
        && nodes.allSatisfy {
          switch $0 {
          case .rule(let rule): rule.isComplete
          case .group(let group): group.isComplete
          }
        }
    }
  }

  enum Node: Hashable, Identifiable {
    case rule(Rule)
    case group(Group)

    var id: UUID {
      switch self {
      case .rule(let rule): rule.id
      case .group(let group): group.id
      }
    }
  }

  /// The order of the songs, which the server writes as a sort string.
  enum Order: String, CaseIterable, Hashable {
    case album = "albumartist,album,discnumber,tracknumber"
    case title
    case random
    case mostPlayed = "-playcount,title"
    case recentlyPlayed = "-lastplayed"
    case recentlyAdded = "-dateadded"
    case newest = "-year,album,discnumber,tracknumber"
    case topRated = "-rating,title"

    var label: String {
      switch self {
      case .album: "Artist and album"
      case .title: "Title"
      case .random: "Random"
      case .mostPlayed: "Most played"
      case .recentlyPlayed: "Recently played"
      case .recentlyAdded: "Recently added"
      case .newest: "Newest first"
      case .topRated: "Highest rated"
      }
    }

    /// The order a stored sort means: its fields lowercased, a leading "+"
    /// dropped and an `order` of "desc" turned into signs, as other clients
    /// write "playcount" with "desc".
    init?(sort: String, descending: Bool) {
      let keys = sort.split(separator: ",").map { key -> String in
        var key = key.trimmingCharacters(in: .whitespaces).lowercased()
        if key.hasPrefix("+") { key.removeFirst() }
        guard descending, key != "random" else { return key }
        return key.hasPrefix("-") ? String(key.dropFirst()) : "-" + key
      }
      let match = Order.allCases.first { order in
        let own = order.rawValue.split(separator: ",").map(String.init)
        // The tie-breakers after the first key are this app's own.
        return own == keys || (keys.count == 1 && own.first == keys[0] && order != .album)
      }
      guard let match else { return nil }
      self = match
    }
  }

  /// The rules as the editor shows and changes them.
  struct Tree: Hashable {
    var match = Group()
    var order = Order.album
    /// The most songs, nil for all that match.
    var limit: Int?

    static let limits = 1...10_000

    init(match: Group = Group(), order: Order = .album, limit: Int? = nil) {
      self.match = match
      self.order = order
      self.limit = limit
    }

    /// A new playlist's rules, starting with `rule` when given.
    init(startingWith rule: Rule?) {
      self.init(match: Group(rule.map { [.rule($0)] } ?? []))
    }

    /// Whether the rules can be saved: every group holds a rule and every
    /// rule a value the server can take.
    var isComplete: Bool {
      match.isComplete && limit.map(Self.limits.contains) ?? true
    }
  }
}

// MARK: - The editor's changes

/// The editor's changes to a draft, each finding its rule or group by id
/// wherever it sits in the tree.
extension SmartRules.Tree {
  func rule(_ id: UUID) -> SmartRules.Rule? { match.rule(id) }

  mutating func editRule(_ id: UUID, _ change: (inout SmartRules.Rule) -> Void) {
    match.modify(id) { node in
      guard case .rule(var rule)? = node else { return }
      change(&rule)
      node = .rule(rule)
    }
  }

  /// Changes the group `id`, the outermost one included.
  mutating func editGroup(_ id: UUID, _ change: (inout SmartRules.Group) -> Void) {
    guard id != match.id else { return change(&match) }
    match.modify(id) { node in
      guard case .group(var group)? = node else { return }
      change(&group)
      node = .group(group)
    }
  }

  /// Removes a rule or a nested group, and with a group's last rule the
  /// group: an empty one could not be saved.
  mutating func remove(_ id: UUID) {
    match.modify(id) { $0 = nil }
    match.dropEmptyGroups()
  }
}

extension SmartRules.Group {
  fileprivate func rule(_ id: UUID) -> SmartRules.Rule? {
    for node in nodes {
      switch node {
      case .rule(let rule) where rule.id == id: return rule
      case .group(let group): if let rule = group.rule(id) { return rule }
      case .rule: break
      }
    }
    return nil
  }

  fileprivate mutating func dropEmptyGroups() {
    nodes = nodes.compactMap { node in
      guard case .group(var group) = node else { return node }
      group.dropEmptyGroups()
      return group.nodes.isEmpty ? nil : .group(group)
    }
  }

  /// Hands the node `id` to `change`, at any depth; a node set to nil is
  /// removed. False when no node has that id.
  @discardableResult
  fileprivate mutating func modify(
    _ id: UUID, _ change: (inout SmartRules.Node?) -> Void
  ) -> Bool {
    for index in nodes.indices {
      if nodes[index].id == id {
        var node: SmartRules.Node? = nodes[index]
        change(&node)
        if let node { nodes[index] = node } else { nodes.remove(at: index) }
        return true
      }
      if case .group(var group) = nodes[index], group.modify(id, change) {
        nodes[index] = .group(group)
        return true
      }
    }
    return false
  }
}

// MARK: - The server's shape

extension SmartRules.Tree {
  private static let knownKeys: Set<String> = [
    "all", "any", "sort", "order", "limit", "refreshDelay",
  ]

  fileprivate init?(_ raw: JSONValue) {
    guard case .object(let object) = raw, Set(object.keys).isSubset(of: Self.knownKeys),
      let match = SmartRules.Group(object), match.depth <= SmartRules.maxDepth
    else { return nil }
    self.match = match

    var descending = false
    switch object["order"] {
    case nil, .null: break
    case .string(let order) where ["asc", "desc"].contains(order.lowercased()):
      descending = order.lowercased() == "desc"
    default: return nil
    }
    switch object["sort"] {
    case nil, .null:
      // Without a sort the server orders by title.
      guard !descending else { return nil }
      order = .title
    case .string(let sort):
      guard let order = SmartRules.Order(sort: sort, descending: descending) else { return nil }
      self.order = order
    default: return nil
    }
    switch object["limit"] {
    case nil, .null, .int(0): limit = nil
    case .int(let limit) where Self.limits.contains(limit): self.limit = limit
    default: return nil
    }
    // A refresh interval another client chose would be lost by a save here.
    switch object["refreshDelay"] {
    case nil, .null: break
    case .string(SmartRules.randomRefresh) where order == .random: break
    default: return nil
    }
  }

  fileprivate var encoded: JSONValue {
    var object = match.encodedObject
    object["sort"] = .string(order.rawValue)
    if let limit { object["limit"] = .int(limit) }
    if order == .random { object["refreshDelay"] = .string(SmartRules.randomRefresh) }
    return .object(object)
  }
}

extension SmartRules.Group {
  /// The group an object with one `all` or `any` list holds.
  fileprivate init?(_ object: [String: JSONValue]) {
    let lists = ["all", "any"].compactMap { key in object[key].map { (key, $0) } }
    guard lists.count == 1, case .array(let entries) = lists[0].1, !entries.isEmpty else {
      return nil
    }
    var nodes: [SmartRules.Node] = []
    for entry in entries {
      guard case .object(let object) = entry, object.count == 1, let (key, value) = object.first
      else { return nil }
      if key == "all" || key == "any" {
        guard let group = SmartRules.Group(object) else { return nil }
        nodes.append(.group(group))
      } else {
        guard let rule = SmartRules.Rule(operator: key, value) else { return nil }
        nodes.append(.rule(rule))
      }
    }
    self.init(matchesAll: lists[0].0 == "all", nodes)
  }

  fileprivate var encodedObject: [String: JSONValue] {
    [
      matchesAll ? "all" : "any": .array(
        nodes.map {
          switch $0 {
          case .rule(let rule): rule.encoded
          case .group(let group): .object(group.encodedObject)
          }
        })
    ]
  }
}

extension SmartRules.Rule {
  /// The rule of `{operator: {field: value}}`.
  fileprivate init?(operator name: String, _ body: JSONValue) {
    guard case .object(let object) = body, object.count == 1, let (key, value) = object.first
    else { return nil }

    if name == "inPlaylist" || name == "notInPlaylist" {
      guard key == "id", case .string(let id) = value, !id.isEmpty else { return nil }
      self.init(.playlist, name == "inPlaylist" ? .is : .isNot, .playlist(id))
      return
    }
    // The server reads field names without regard to case.
    guard let field = SmartRules.Field(rawValue: key.lowercased()), field != .playlist,
      let comparison = SmartRules.Comparison(rawValue: name)
    else { return nil }

    switch (field.kind, comparison, value) {
    case (.text, .is, .string(let text)), (.text, .isNot, .string(let text)),
      (.text, .contains, .string(let text)), (.text, .notContains, .string(let text)):
      self.init(field, comparison, .text(text))
    case (.number, .is, .int(let number)), (.number, .isNot, .int(let number)),
      (.number, .greater, .int(let number)), (.number, .less, .int(let number)):
      self.init(field, comparison, .number(number))
    case (.number, .range, .array(let bounds)):
      guard bounds.count == 2, case .int(let lower) = bounds[0], case .int(let upper) = bounds[1]
      else { return nil }
      self.init(field, .range, .range(lower, upper))
    case (.stars, .is, .int(let stars)), (.stars, .isNot, .int(let stars)):
      self.init(field, comparison, .number(stars))
    case (.stars, .greater, .int(let stars)):
      self.init(field, .atLeast, .number(stars + 1))
    case (.stars, .less, .int(let stars)):
      self.init(field, .atMost, .number(stars - 1))
    case (.flag, .is, .bool(let flag)):
      self.init(field, .is, .flag(flag))
    case (.flag, .isNot, .bool(let flag)):
      self.init(field, .is, .flag(!flag))
    case (.days, .inTheLast, .int(let days)), (.days, .notInTheLast, .int(let days)):
      self.init(field, comparison, .number(days))
    default:
      return nil
    }
    guard isComplete else { return nil }
  }

  fileprivate var encoded: JSONValue {
    func rule(_ name: String, _ key: String, _ value: JSONValue) -> JSONValue {
      .object([name: .object([key: value])])
    }
    switch (comparison, value) {
    case (_, .playlist(let id)):
      return rule(comparison == .is ? "inPlaylist" : "notInPlaylist", "id", .string(id))
    case (.atLeast, .number(let stars)):
      return rule(SmartRules.Comparison.greater.rawValue, field.rawValue, .int(stars - 1))
    case (.atMost, .number(let stars)):
      return rule(SmartRules.Comparison.less.rawValue, field.rawValue, .int(stars + 1))
    case (_, .text(let text)):
      return rule(
        comparison.rawValue, field.rawValue, .string(text.trimmingCharacters(in: .whitespaces)))
    case (_, .number(let number)):
      return rule(comparison.rawValue, field.rawValue, .int(number))
    case (_, .range(let lower, let upper)):
      return rule(comparison.rawValue, field.rawValue, .array([.int(lower), .int(upper)]))
    case (_, .flag(let flag)):
      return rule(comparison.rawValue, field.rawValue, .bool(flag))
    }
  }
}

// MARK: - In words

extension SmartRules {
  /// The rules in one line for a playlist's header; `playlistName` gives the
  /// name of a playlist a rule points at.
  func summary(playlistName: (String) -> String? = { _ in nil }) -> String {
    guard let tree else { return "Rules made in another app" }
    let rules = tree.match.summary(playlistName: playlistName, isOutermost: true)
    var parts = [rules.prefix(1).uppercased() + rules.dropFirst()]
    if let limit = tree.limit {
      parts.append(
        tree.order == .random
          ? "\(limit) random" : "\(counted(limit, "song")), \(tree.order.label.lowercased())")
    } else if tree.order != .album {
      parts.append(tree.order.label.lowercased())
    }
    return parts.joined(separator: " · ")
  }
}

extension SmartRules.Group {
  fileprivate func summary(playlistName: (String) -> String?, isOutermost: Bool) -> String {
    let text = nodes.map {
      switch $0 {
      case .rule(let rule): rule.summary(playlistName: playlistName)
      case .group(let group): group.summary(playlistName: playlistName, isOutermost: false)
      }
    }.joined(separator: matchesAll ? " and " : " or ")
    return isOutermost || nodes.count < 2 ? text : "(\(text))"
  }
}

extension SmartRules.Rule {
  /// The value as its row shows it.
  func valueText(playlistName: (String) -> String? = { _ in nil }) -> String {
    switch (field.kind, value) {
    case (_, .text(let text)): text
    case (.stars, .number(0)): "unrated"
    case (.stars, .number(let stars)): counted(stars, "star")
    case (.days, .number(let days)): counted(days, "day")
    case (_, .number(let number)): String(number)
    case (_, .range(let lower, let upper)): "\(lower) to \(upper)"
    case (_, .flag(let flag)): flag ? "yes" : "no"
    case (_, .playlist(let id)): playlistName(id) ?? "a playlist"
    }
  }

  fileprivate func summary(playlistName: (String) -> String?) -> String {
    switch (field, comparison, value) {
    case (.rating, .is, .number(5)): "boosted"
    case (.rating, .isNot, .number(1)): "not avoided"
    case (_, _, .flag(let flag)):
      flag ? field.label.lowercased() : "not \(field.label.lowercased())"
    case (.playlist, _, _):
      "\(comparison == .is ? "in" : "not in") \(valueText(playlistName: playlistName))"
    default:
      "\(field.label.lowercased()) \(comparison.label(for: field)) \(valueText(playlistName: playlistName))"
    }
  }
}
