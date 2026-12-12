import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class SmartRulesTests: XCTestCase {
  private typealias Rule = SmartRules.Rule
  private typealias Group = SmartRules.Group

  private func rules(_ json: String) throws -> SmartRules {
    try JSONDecoder().decode(SmartRules.self, from: Data(json.utf8))
  }

  /// Rules as Navidrome 0.64.2 stored and returned them.
  func testReadsTheServersRules() throws {
    let tree = try XCTUnwrap(
      rules(
        """
        {"all": [{"any": [{"is": {"artist": "BABYMETAL"}}, {"contains": {"genre": "metal"}}]},
          {"inTheRange": {"year": [2000, 2030]}}, {"isNot": {"rating": 1}}],
         "sort": "random", "limit": 20, "refreshDelay": "1d"}
        """
      ).tree)
    XCTAssertEqual(
      tree.match,
      Group([
        .group(
          Group(
            matchesAll: false,
            [
              .rule(Rule(.artist, .is, .text("BABYMETAL"))),
              .rule(Rule(.genre, .contains, .text("metal"))),
            ])),
        .rule(Rule(.year, .range, .range(2000, 2030))),
        .rule(.notAvoided),
      ]))
    XCTAssertEqual(tree.order, .random)
    XCTAssertEqual(tree.limit, 20)
  }

  /// What the editor does not know is neither shown as editable nor changed.
  func testKeepsRulesItDoesNotUnderstand() throws {
    for json in [
      #"{"all": [{"gt": {"bpm": 120}}]}"#,
      #"{"all": [{"is": {"artist": "A"}}], "limitPercent": 10}"#,
      #"{"all": [{"startsWith": {"title": "A"}}]}"#,
      #"{"all": [{"before": {"lastplayed": "2026-01-01"}}]}"#,
      #"{"all": [{"is": {"artist": "A"}}], "sort": "bpm"}"#,
      #"{"all": [{"gt": {"rating": 5}}]}"#,
      #"{"all": [{"is": {"artist": "A"}}], "sort": "random", "refreshDelay": "1h"}"#,
      #"{"all": [{"is": {"artist": "A"}}], "sort": "title", "refreshDelay": "1d"}"#,
      #"{"all": [{"is": {"artist": "A"}}], "any": [{"is": {"artist": "B"}}]}"#,
      #"{"all": [{"all": [{"all": [{"all": [{"is": {"artist": "A"}}]}]}]}]}"#,
      #""not rules at all""#,
    ] {
      let kept = try rules(json)
      XCTAssertNil(kept.tree, json)
      let again = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(kept))
      XCTAssertEqual(again, try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)), json)
    }
  }

  func testThreeLayersAreEditable() throws {
    let tree = try XCTUnwrap(
      rules(#"{"all": [{"any": [{"all": [{"is": {"playcount": 0}}]}]}]}"#).tree)
    XCTAssertEqual(tree.match.depth, 3)
  }

  /// Removing a group's last rule removes the group, and the group over it
  /// when that held nothing else: an empty one could not be saved.
  func testAGroupGoesWithItsLastRule() {
    let last = Rule(.genre, .is, .text("Metal"))
    let kept = Rule(.artist, .is, .text("A"))
    let inner = Group(matchesAll: true, [.rule(last)])
    let middle = Group(matchesAll: false, [.group(inner)])
    var tree = SmartRules.Tree(match: Group([.rule(kept), .group(middle)]))
    XCTAssertEqual(tree.match.depth, 3)
    tree.remove(last.id)
    XCTAssertEqual(tree.match, Group([.rule(kept)]))

    // A rule beside others leaves its group in place.
    let other = Rule(.year, .is, .number(1999))
    let pair = Group(matchesAll: false, [.rule(last), .rule(other)])
    tree = SmartRules.Tree(match: Group([.rule(kept), .group(pair)]))
    tree.remove(last.id)
    XCTAssertEqual(
      tree.match, Group([.rule(kept), .group(Group(matchesAll: false, [.rule(other)]))]))
    // A nested group goes as a whole, and an id nothing has changes nothing.
    tree.remove(pair.id)
    tree.remove(UUID())
    XCTAssertEqual(tree.match, Group([.rule(kept)]))
    // The outermost group stays, also without rules.
    tree.remove(kept.id)
    XCTAssertEqual(tree.match, Group())
  }

  /// A rule or group is found by its id at any depth and changed in place.
  func testEditsReachTheThirdLayer() {
    let deep = Rule(.playCount, .is, .number(0))
    let inner = Group(matchesAll: true, [.rule(deep)])
    let middle = Group(matchesAll: false, [.rule(Rule(.artist, .is, .text("A"))), .group(inner)])
    var tree = SmartRules.Tree(match: Group([.group(middle)]))
    XCTAssertEqual(tree.rule(deep.id), deep)
    XCTAssertNil(tree.rule(inner.id))

    tree.editRule(deep.id) { $0.value = .number(3) }
    XCTAssertEqual(tree.rule(deep.id)?.value, .number(3))
    tree.editGroup(inner.id) {
      $0.matchesAll = false
      $0.nodes.append(.rule(Rule(.year, .is, .number(2001))))
    }
    let expected = Group(
      matchesAll: false,
      [.rule(Rule(.playCount, .is, .number(3))), .rule(Rule(.year, .is, .number(2001)))])
    XCTAssertEqual(
      tree.match,
      Group([
        .group(
          Group(matchesAll: false, [.rule(Rule(.artist, .is, .text("A"))), .group(expected)]))
      ]))
    // A rule's id is no group's, and the other way round.
    let before = tree
    tree.editGroup(deep.id) { $0.nodes = [] }
    tree.editRule(inner.id) { $0.value = .number(9) }
    XCTAssertEqual(tree, before)
  }

  /// The outermost group is edited by its id like any other.
  func testTheOutermostGroupIsEditedByItsId() {
    var tree = SmartRules.Tree(startingWith: Rule(.artist, .is, .text("A")))
    tree.editGroup(tree.match.id) {
      $0.matchesAll = false
      $0.nodes.append(.rule(Rule(.genre, .is, .text("Metal"))))
    }
    XCTAssertEqual(
      tree.match,
      Group(
        matchesAll: false,
        [.rule(Rule(.artist, .is, .text("A"))), .rule(Rule(.genre, .is, .text("Metal")))]))
  }

  /// Every rule the editor can build reads back as itself after a save: one
  /// the reader refused would show its playlist as made in another app.
  func testEveryEditorRuleReadsBackAsItself() throws {
    for field in SmartRules.Field.allCases {
      for comparison in field.comparisons {
        let values: [SmartRules.Value] =
          switch (field.kind, comparison) {
          case (.text, _): [.text("x")]
          case (.number, .range): [.range(2, 5)]
          case (.number, _): [.number(3)]
          case (.stars, _): [.number(0), .number(5)]
          case (.flag, _): [.flag(true), .flag(false)]
          case (.days, _): [.number(30)]
          case (.playlist, _): [.playlist("p1")]
          }
        for value in values {
          let tree = SmartRules.Tree(startingWith: Rule(field, comparison, value))
          XCTAssertTrue(tree.isComplete, "\(field) \(comparison) \(value)")
          let saved = try JSONDecoder().decode(
            SmartRules.self, from: JSONEncoder().encode(SmartRules(tree)))
          XCTAssertEqual(saved.tree, tree, "\(field) \(comparison) \(value)")
        }
      }
    }
  }

  /// The server has no "at least": 4 stars and up is "more than 3".
  func testStarsBecomeTheServersComparisons() throws {
    let tree = SmartRules.Tree(
      match: Group([
        .rule(Rule(.rating, .atLeast, .number(4))), .rule(Rule(.albumRating, .atMost, .number(2))),
        .rule(.boosted),
      ]))
    let sent = SmartRules(tree)
    XCTAssertEqual(
      sent.raw,
      try rules(
        """
        {"all": [{"gt": {"rating": 3}}, {"lt": {"albumrating": 3}}, {"is": {"rating": 5}}],
         "sort": "albumartist,album,discnumber,tracknumber"}
        """
      ).raw)
    XCTAssertEqual(sent.tree, tree)
  }

  /// A random pick holds for a day; any other order follows each change.
  func testOnlyARandomOrderWaitsToRefresh() throws {
    var tree = SmartRules.Tree(startingWith: Rule(.albumArtist, .is, .text("BABYMETAL")))
    tree.order = .random
    tree.limit = 25
    guard case .object(let random) = SmartRules(tree).raw else { return XCTFail() }
    XCTAssertEqual(random["refreshDelay"], .string("1d"))
    XCTAssertEqual(random["limit"], .int(25))

    tree.order = .mostPlayed
    guard case .object(let fixed) = SmartRules(tree).raw else { return XCTFail() }
    XCTAssertNil(fixed["refreshDelay"])
    XCTAssertEqual(fixed["sort"], .string("-playcount,title"))
  }

  func testReadsOrdersAsOtherClientsWriteThem() throws {
    func order(_ rest: String) throws -> SmartRules.Order? {
      try rules(#"{"all": [{"is": {"loved": true}}]\#(rest)}"#).tree?.order
    }
    XCTAssertEqual(try order(""), .title)
    XCTAssertEqual(try order(#", "sort": "playCount", "order": "desc""#), .mostPlayed)
    XCTAssertEqual(try order(#", "sort": "-lastplayed""#), .recentlyPlayed)
    XCTAssertEqual(try order(#", "sort": "+title", "order": "asc""#), .title)
    XCTAssertEqual(try order(#", "sort": "random", "order": "desc""#), .random)
    XCTAssertEqual(
      try order(#", "sort": "albumartist, album, discnumber, tracknumber""#), .album)
    XCTAssertNil(try order(#", "sort": "playcount""#))
    XCTAssertNil(try order(#", "sort": "title", "order": "desc""#))
  }

  func testReadsFieldNamesInAnyCaseAndPlaylists() throws {
    let tree = try XCTUnwrap(
      rules(
        """
        {"any": [{"notInTheLast": {"lastPlayed": 30}}, {"inPlaylist": {"id": "p1"}},
          {"notInPlaylist": {"id": "p2"}}, {"isNot": {"albumLoved": true}}]}
        """
      ).tree)
    XCTAssertEqual(
      tree.match,
      Group(
        matchesAll: false,
        [
          .rule(Rule(.lastPlayed, .notInTheLast, .number(30))),
          .rule(Rule(.playlist, .is, .playlist("p1"))),
          .rule(Rule(.playlist, .isNot, .playlist("p2"))),
          .rule(Rule(.albumLiked, .is, .flag(false))),
        ]))
  }

  func testOnlyCompleteRulesCanBeSaved() {
    func isComplete(_ nodes: [SmartRules.Node], limit: Int? = nil) -> Bool {
      SmartRules.Tree(match: Group(nodes), limit: limit).isComplete
    }
    let artist = SmartRules.Node.rule(Rule(.artist, .is, .text("A")))
    XCTAssertTrue(isComplete([artist]))
    XCTAssertTrue(isComplete([artist], limit: 25))
    XCTAssertFalse(isComplete([]))
    XCTAssertFalse(isComplete([artist, .group(Group())]))
    XCTAssertFalse(isComplete([.rule(Rule(.artist))]))
    XCTAssertFalse(isComplete([.rule(Rule(.artist, .contains, .text("  ")))]))
    XCTAssertFalse(isComplete([.rule(Rule(.rating, .is, .number(6)))]))
    XCTAssertFalse(isComplete([.rule(Rule(.lastPlayed, .inTheLast, .number(0)))]))
    XCTAssertFalse(isComplete([.rule(Rule(.year, .range, .range(2020, 2010)))]))
    XCTAssertFalse(isComplete([.rule(Rule(.playlist))]))
    XCTAssertFalse(isComplete([artist], limit: 0))
  }

  func testAChangedFieldKeepsWhatStillFits() {
    var rule = Rule(.artist, .contains, .text("baby"))
    rule.setField(.album)
    XCTAssertEqual(rule, Rule(.album, .contains, .text("baby")))
    rule.setField(.rating)
    XCTAssertEqual(rule, Rule(.rating, .is, .number(4)))
    rule.setField(.playCount)
    XCTAssertEqual(rule, Rule(.playCount, .is, .number(0)))
    rule.setComparison(.range)
    XCTAssertEqual(rule.value, .range(0, 0))
    rule.setComparison(.greater)
    XCTAssertEqual(rule.value, .number(0))
  }

  func testSaysTheRulesInOneLine() throws {
    let smart = try rules(
      """
      {"all": [{"is": {"albumartist": "BABYMETAL"}}, {"gt": {"rating": 3}},
        {"any": [{"notInTheLast": {"lastplayed": 30}}, {"is": {"playcount": 0}}]},
        {"inPlaylist": {"id": "p1"}}],
       "sort": "random", "limit": 25}
      """)
    XCTAssertEqual(
      smart.summary { $0 == "p1" ? "Workout" : nil },
      "Album artist is BABYMETAL and rating at least 4 stars and "
        + "(last played not in the last 30 days or play count is 0) and in Workout · 25 random")
    XCTAssertEqual(
      try rules(#"{"all": [{"is": {"loved": true}}, {"is": {"rating": 5}}]}"#).summary(),
      "Liked and boosted · title")
    XCTAssertEqual(
      try rules(#"{"all": [{"gt": {"bpm": 1}}]}"#).summary(), "Rules made in another app")
  }

  func testPlaylistsDecodeWithAndWithoutRules() throws {
    let lists = try JSONDecoder().decode(
      [Playlist].self,
      from: Data(
        """
        [{"id": "a", "name": "Plain", "comment": "", "ownerName": "me", "songCount": 3},
         {"id": "b", "name": "Smart", "comment": "", "ownerName": "me", "ownerId": "u1",
          "sync": false, "rules": {"all": [{"is": {"loved": true}}]}},
         {"id": "c", "name": "Odd", "comment": "", "ownerName": "me", "ownerId": "u2",
          "sync": true, "rules": [1, 2]},
         {"id": "d", "name": "Null", "comment": "", "ownerName": "me", "rules": null}]
        """.utf8))
    XCTAssertEqual(lists.map(\.isSmart), [false, true, true, false])
    XCTAssertNotNil(lists[1].rules?.tree)
    XCTAssertNil(lists[2].rules?.tree)
    XCTAssertTrue(lists[2].isImported)

    XCTAssertTrue(lists[1].isOwned(by: "u1"))
    XCTAssertFalse(lists[1].isOwned(by: "u2"))
    // An owner the server did not name is nobody's, also while signed out.
    XCTAssertFalse(lists[0].isOwned(by: nil))
    XCTAssertFalse(lists[0].isOwned(by: ""))
    XCTAssertEqual(lists[1].markedSummary, "Smart playlist")
    XCTAssertEqual(lists[0].markedSummary, lists[0].summary)

    // A list cached with rules reads back the same.
    let cached = try JSONDecoder().decode([Playlist].self, from: JSONEncoder().encode(lists))
    XCTAssertEqual(cached, lists)
  }
}

@MainActor final class PlaylistSyncTests: XCTestCase {
  /// The engine around the sync, as a test sets it.
  private final class World {
    var account: String? = "server|me"
    var reachable = true
    var enabled = true
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var playing: String?
    /// The stored queue cannot be read and no player holds one.
    var queueUnread = false
    var lists: Result<[Playlist], Error> = .success([])
    /// The server's songs per playlist; a playlist missing here fails.
    var server: [String: [String]] = [:]
    /// Runs while the server is asked, as something happening meanwhile.
    var whileAsking: () -> Void = {}
    var stored: [String: Set<String>] = [:]
    var downloads: Set<String> = []
    /// The songs still on their way, per playlist.
    var arriving: [String: Set<String>] = [:]
    var queued: [[String]] = []
    /// Lists whose missing songs were queued without a target.
    var added: [[String]] = []
    var removals: [(keeping: Set<String>, order: [String])] = []
    var removalFails = false

    struct Failure: Error {}

    var environment: PlaylistSync.Environment {
      PlaylistSync.Environment(
        account: { self.account },
        canReachServer: { self.reachable },
        isEnabled: { self.enabled },
        isInFront: { true },
        playlists: { try self.lists.get() },
        songs: { id in
          self.whileAsking()
          guard let ids = self.server[id] else { throw Failure() }
          return ids.map { Song.fixture("row-\($0)", mediaFileId: $0) }
        },
        hasDownload: { self.downloads.contains($0) },
        isArriving: { !(self.arriving[$0] ?? []).isEmpty },
        stored: { self.stored[$0] ?? [] },
        queue: { playlist, songs in
          // The downloads of other songs are cancelled.
          self.arriving[playlist.id] = self.missing(songs, of: playlist.id)
          self.queued.append(songs.map(\.mediaFileId))
        },
        add: { playlist, songs in
          self.arriving[playlist.id, default: []].formUnion(self.missing(songs, of: playlist.id))
          self.added.append(songs.map(\.mediaFileId))
        },
        remove: { id, keeping, order in
          if self.removalFails { throw Failure() }
          self.removals.append((keeping, order))
          self.stored[id]?.formIntersection(keeping)
          // With nothing to keep the whole download goes.
          if keeping.isEmpty { self.downloads.remove(id) }
        },
        playing: {
          if self.queueUnread { throw Failure() }
          return self.playing
        },
        now: { self.now },
        settleDelay: .zero)
    }

    /// Only a song that is not here downloads.
    private func missing(_ songs: [Song], of id: String) -> Set<String> {
      Set(songs.map(\.mediaFileId)).subtracting(stored[id] ?? [])
    }
  }

  private let world = World()
  private var folder: URL!

  override func setUp() async throws {
    folder = try makeTemporaryFolder()
  }

  private var playlist: Playlist {
    var playlist = Playlist(id: "p", name: "Smart")
    playlist.rules = try? JSONDecoder().decode(
      SmartRules.self, from: Data(#"{"all": [{"is": {"loved": true}}]}"#.utf8))
    return playlist
  }

  private var stateFile: JSONFile<PlaylistSync.State> {
    JSONFile(
      fileURL: folder.appendingPathComponent("playlist-sync.json"), label: "test",
      empty: PlaylistSync.State())
  }

  /// A sync over the test's file, as a launch makes it.
  private func makeSync() -> PlaylistSync {
    PlaylistSync(store: stateFile, environment: world.environment)
  }

  private func download(_ ids: String...) {
    world.downloads.insert("p")
    world.stored["p"] = Set(ids)
  }

  /// Songs of the playlist finished downloading.
  private func land(_ ids: String...) {
    world.stored["p", default: []].formUnion(ids)
    world.arriving["p"]?.subtract(ids)
  }

  /// Waits, two seconds at most, for work started in a task of its own.
  private func until(
    _ done: () -> Bool, file: StaticString = #filePath, line: UInt = #line
  ) async {
    for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(done(), "timed out", file: file, line: line)
  }

  func testCountsWhatDiffers() {
    let drift = PlaylistSync.Drift(server: ["a", "b", "b", "c"], here: ["b", "x", "y"])
    XCTAssertEqual(drift.new, 2)
    XCTAssertEqual(drift.gone, 2)
    XCTAssertTrue(PlaylistSync.Drift(server: ["a", "a"], here: ["a"]).isEmpty)
  }

  func testSaysWhatAnUpdateWouldChange() {
    typealias Drift = PlaylistSync.Drift
    let both = Drift(server: ["a", "b", "c"], here: ["c", "x", "y"])
    XCTAssertEqual(both.text(isSmart: true), "2 new · 2 no longer match")
    XCTAssertEqual(both.text(isSmart: false), "2 new · 2 removed")
    XCTAssertEqual(
      Drift(server: ["a"], here: ["a", "x"]).text(isSmart: true), "1 no longer matches")
    XCTAssertEqual(Drift(server: ["a"], here: ["a", "x"]).text(isSmart: false), "1 removed")
    XCTAssertEqual(Drift(server: ["a", "b"], here: ["a"]).text(isSmart: false), "1 new")
    XCTAssertEqual(Drift(server: [], here: ["a", "b"]).text(isSmart: false), "All songs removed")
  }

  /// What a playlist's screen says of its download.
  func testTellsAScreenWhenAnUpdateIsOffered() async {
    let sync = makeSync()
    let listed = ["a", "b"].map { Song.fixture("row-\($0)", mediaFileId: $0) }
    func notice(
      smart: Bool = true, listed: [Song]?, here: Set<String> = ["a", "x"],
      _ status: DownloadSession.Status = .idle
    ) -> PlaylistSync.Notice? {
      sync.notice(for: "p", isSmart: smart, listed: listed, here: here, status: status)
    }
    let differs = PlaylistSync.Notice.differs(.init(server: ["a", "b"], here: ["a", "x"]))
    XCTAssertEqual(notice(listed: listed), differs)
    // A song that failed for good: Update asks again.
    XCTAssertEqual(notice(listed: listed, .failed), differs)

    XCTAssertEqual(notice(smart: false, listed: listed), differs)
    XCTAssertNil(notice(listed: listed, here: []))
    XCTAssertNil(notice(listed: listed, here: ["a", "b"]))
    // Not asked yet, and rules that match nothing, which an update leaves
    // alone. A playlist of picked songs without any was emptied.
    XCTAssertNil(notice(listed: nil))
    XCTAssertNil(notice(listed: []))
    XCTAssertEqual(
      notice(smart: false, listed: []), .differs(.init(server: [], here: ["a", "x"])))
    // A first download is no update.
    XCTAssertNil(notice(listed: listed, .downloading(percent: 10)))

    download("a", "x")
    world.server["p"] = ["a", "b"]
    await sync.update(playlist)
    XCTAssertEqual(notice(listed: listed, .downloading(percent: 0)), .updating)
    XCTAssertEqual(notice(listed: listed), .updating)
    XCTAssertEqual(notice(listed: listed, .failed), differs)
  }

  /// The songs that left go only once every new one is on the device.
  func testRemovesOnlyAfterEverythingArrived() async {
    download("a", "b")
    world.server["p"] = ["b", "c", "d", "c"]
    let sync = makeSync()

    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .started)
    XCTAssertEqual(world.queued, [["b", "c", "d", "c"]])
    XCTAssertTrue(sync.isPending("p"))

    land("c")
    sync.settle("p")
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertTrue(sync.isPending("p"))

    land("d")
    sync.settle("p")
    XCTAssertEqual(world.removals.map(\.keeping), [["b", "c", "d"]])
    // The order keeps a song where the list names it again.
    XCTAssertEqual(world.removals.map(\.order), [["b", "c", "d", "c"]])
    XCTAssertEqual(world.stored["p"], ["b", "c", "d"])
    XCTAssertFalse(sync.isPending("p"))
  }

  func testAnUpdateWithNothingMissingRemovesAtOnce() async {
    download("a", "b", "c")
    world.server["p"] = ["c", "a"]
    let sync = makeSync()
    let removed = await sync.update(playlist)
    XCTAssertEqual(removed, .updated)
    XCTAssertEqual(world.stored["p"], ["a", "c"])
    XCTAssertEqual(world.removals.map(\.order), [["c", "a"]])

    let same = await sync.update(playlist)
    XCTAssertEqual(same, .upToDate)
    XCTAssertFalse(sync.isPending("p"))
  }

  /// A server that cannot be asked, or lists nothing, leaves the download.
  func testKeepsTheDownloadWithoutAList() async {
    download("a", "b")
    let sync = makeSync()

    let failed = await sync.update(playlist)
    XCTAssertEqual(failed, .unavailable)
    world.server["p"] = []
    let empty = await sync.update(playlist)
    XCTAssertEqual(empty, .empty)
    world.reachable = false
    world.server["p"] = ["c"]
    let offline = await sync.update(playlist)
    XCTAssertEqual(offline, .unavailable)

    sync.settleAll()
    XCTAssertTrue(world.queued.isEmpty)
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertEqual(world.stored["p"], ["a", "b"])
  }

  /// A song that never arrives keeps the songs it was to replace, and the
  /// update ends once nothing more is coming.
  func testAFailedSongKeepsTheOldOnes() async {
    download("a")
    world.server["p"] = ["b", "c"]
    let sync = makeSync()
    await sync.update(playlist)
    land("b")
    sync.settleAll()
    XCTAssertTrue(sync.isPending("p"))

    // The other song failed for good.
    world.arriving = [:]
    sync.settleAll()
    XCTAssertFalse(sync.isPending("p"))
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertEqual(world.stored["p"], ["a", "b"])
  }

  /// A list that came back empty also ends an earlier update, whose target
  /// would otherwise remove songs once its last one arrived.
  func testAnEmptyListEndsAnEarlierUpdate() async {
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    await sync.update(playlist)
    world.server["p"] = []
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .empty)

    land("b")
    sync.settleAll()
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertEqual(world.stored["p"], ["a", "b"])
  }

  /// Only a downloaded playlist is brought to the server's list, of either
  /// kind.
  func testFollowsEveryDownloadedPlaylist() async {
    world.server["p"] = ["b"]
    let sync = makeSync()
    let undownloaded = await sync.update(playlist)
    XCTAssertEqual(undownloaded, .superseded)
    XCTAssertTrue(world.queued.isEmpty)

    download("a")
    let picked = await sync.update(Playlist(id: "p", name: "Picked"))
    XCTAssertEqual(picked, .started)
    XCTAssertEqual(world.queued, [["b"]])
  }

  /// A playlist of picked songs without any was emptied by its owner: an
  /// update they asked for takes its download, the daily run does not.
  func testAnEmptiedPlaylistLosesItsDownloadOnlyWhenAsked() async {
    let picked = Playlist(id: "p", name: "Picked")
    download("a", "b")
    world.server["p"] = []
    let sync = makeSync()

    let automatic = await sync.update(picked, by: .daily)
    XCTAssertEqual(automatic, .empty)
    let download = await sync.update(picked, by: .download)
    XCTAssertEqual(download, .empty)
    XCTAssertTrue(world.removals.isEmpty)

    let asked = await sync.update(picked)
    XCTAssertEqual(asked, .updated)
    XCTAssertEqual(world.removals.map(\.keeping), [[]])
    XCTAssertFalse(world.downloads.contains("p"))
    XCTAssertFalse(sync.isPending("p"))
  }

  /// The song playing keeps its file when its playlist was emptied, and a
  /// song of another collection is no reason to keep anything.
  func testAnEmptiedPlaylistKeepsOnlyItsPlayingSong() async {
    let picked = Playlist(id: "p", name: "Picked")
    download("a", "b")
    world.server["p"] = []
    world.playing = "elsewhere"
    let sync = makeSync()
    await sync.update(picked)
    XCTAssertEqual(world.removals.map(\.keeping), [[]])

    download("a", "b")
    world.playing = "a"
    await sync.update(picked)
    XCTAssertEqual(world.removals.last?.keeping, ["a"])
    XCTAssertEqual(world.stored["p"], ["a"])

    world.playing = nil
    sync.playbackMoved()
    XCTAssertEqual(world.removals.last?.keeping, [])
    XCTAssertFalse(world.downloads.contains("p"))
    XCTAssertFalse(sync.isPending("p"))
  }

  func testARelaunchFinishesTheUpdate() async {
    download("a")
    world.server["p"] = ["b"]
    await makeSync().update(playlist)
    land("b")

    let relaunched = makeSync()
    XCTAssertTrue(relaunched.isPending("p"))
    relaunched.settleAll()
    XCTAssertEqual(world.stored["p"], ["b"])
    XCTAssertFalse(makeSync().isPending("p"))
  }

  /// The state file as build 59 wrote it, and as build 57 did before a run
  /// kept when it was last tried. A file that no longer reads blocks every
  /// update and removal.
  func testStateFilesOfEarlierBuildsStillRead() throws {
    let file = stateFile
    var account = PlaylistSync.State.Account(
      enrolled: ["p", "q"], checkedAt: Date(timeIntervalSinceReferenceDate: 812_000_000),
      triedAt: Date(timeIntervalSinceReferenceDate: 812_003_600),
      targets: ["p": ["m1", "m2", "m1"]])

    try Data(
      #"""
      {"accounts":{"server|me":{"checkedAt":812000000,"enrolled":["p","q"],
        "targets":{"p":["m1","m2","m1"]},"triedAt":812003600}}}
      """#.utf8
    ).write(to: file.fileURL)
    XCTAssertEqual(try file.read(), PlaylistSync.State(accounts: ["server|me": account]))
    XCTAssertTrue(makeSync().isPending("p"))

    try Data(
      #"""
      {"accounts":{"server|me":{"checkedAt":812000000,"enrolled":["p","q"],
        "targets":{"p":["m1","m2","m1"]}}}}
      """#.utf8
    ).write(to: file.fileURL)
    account.triedAt = nil
    XCTAssertEqual(try file.read(), PlaylistSync.State(accounts: ["server|me": account]))
    XCTAssertTrue(makeSync().isPending("p"))
  }

  /// A target that could not be kept on disk would be lost by a relaunch,
  /// with its new songs already on their way.
  func testStartsNothingWhenTheTargetCannotBeKept() async throws {
    download("a")
    world.server["p"] = ["b"]
    // A folder that can be read but not written to.
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    addTeardownBlock { [folder] in
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: folder!.path)
    }
    let sync = makeSync()

    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .notSaved)
    XCTAssertTrue(world.queued.isEmpty)
    XCTAssertFalse(sync.isPending("p"))
  }

  /// A state file that cannot be read, as at a launch before the device was
  /// first unlocked, starts and removes nothing and is left as it is; once
  /// it reads, the sync goes on.
  func testAnUnreadableStateStartsAndRemovesNothing() async throws {
    let file = stateFile
    try Data("not json".utf8).write(to: file.fileURL)
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()

    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .unavailable)
    sync.enrol("p")
    sync.settleAll()
    sync.stop("p")
    sync.forgetRemoved()
    sync.dropTargets()
    XCTAssertTrue(world.queued.isEmpty)
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertEqual(try Data(contentsOf: file.fileURL), Data("not json".utf8))

    try FileManager.default.removeItem(at: file.fileURL)
    let later = await sync.update(playlist)
    XCTAssertEqual(later, .started)
    XCTAssertEqual(world.queued, [["b"]])
  }

  /// A download removed, alone or with all the others, ends its update and
  /// its place in the daily run; a playlist still downloaded keeps both.
  func testARemovedDownloadIsFollowedNoLonger() async throws {
    var other = Playlist(id: "z", name: "Other")
    other.rules = playlist.rules
    world.downloads = ["p", "z"]
    world.stored = ["p": ["a"], "z": ["a"]]
    world.server = ["p": ["b"], "z": ["y"]]
    let sync = makeSync()
    await sync.update(playlist)
    await sync.update(other)

    world.downloads = ["z"]
    sync.forgetRemoved()
    XCTAssertFalse(sync.isPending("p"))
    XCTAssertTrue(sync.isPending("z"))
    let account = try XCTUnwrap(stateFile.read().accounts["server|me"])
    XCTAssertEqual(account.enrolled, ["z"])
    XCTAssertEqual(account.targets, ["z": ["y"]])
  }

  /// A logout cancelled every download, so no update can still finish: each
  /// ends, an answer on its way does nothing, and the playlists stay in the
  /// daily run.
  func testALogoutEndsEveryUpdate() async throws {
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    await sync.update(playlist)
    XCTAssertTrue(sync.isPending("p"))

    sync.dropTargets()
    XCTAssertFalse(sync.isPending("p"))
    land("b")
    sync.settleAll()
    XCTAssertTrue(world.removals.isEmpty)
    let account = try XCTUnwrap(stateFile.read().accounts["server|me"])
    XCTAssertEqual(account.enrolled, ["p"])
    XCTAssertEqual(account.targets, [:])

    world.whileAsking = { sync.dropTargets() }
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .superseded)
    XCTAssertEqual(world.queued.count, 1)
  }

  /// Remove Download while the server is asked: nothing is queued again.
  func testAnUpdateWhoseDownloadWasRemovedDoesNothing() async {
    download("a")
    world.server["p"] = ["b"]
    world.whileAsking = { self.world.downloads = [] }
    let outcome = await makeSync().update(playlist)
    XCTAssertEqual(outcome, .superseded)
    XCTAssertTrue(world.queued.isEmpty)
  }

  func testCancelEndsTheUpdate() async {
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    await sync.update(playlist)
    sync.stop("p")
    land("b")
    sync.settleAll()
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertFalse(makeSync().isPending("p"))
  }

  /// The answer for the account that asked does nothing for the next one.
  func testAnAnswerAfterALogoutDoesNothing() async {
    download("a")
    world.server["p"] = ["b"]
    world.whileAsking = { self.world.account = "server|other" }
    let sync = makeSync()
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .superseded)
    XCTAssertTrue(world.queued.isEmpty)
  }

  func testAnUpdateStoppedWhileAskingDoesNothing() async {
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    world.whileAsking = { sync.stop("p") }
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .superseded)
    XCTAssertTrue(world.queued.isEmpty)
  }

  /// Downloads are the device's: one account's list must not prune them
  /// while another is signed in.
  func testOneAccountsUpdateWaitsForThatAccount() async {
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    await sync.update(playlist)
    land("b")

    world.account = "server|other"
    sync.settleAll()
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertFalse(sync.isPending("p"))

    world.account = "server|me"
    sync.settleAll()
    XCTAssertEqual(world.stored["p"], ["b"])
  }

  func testTheSongPlayingStays() async {
    download("a", "x")
    world.server["p"] = ["b"]
    world.playing = "x"
    let sync = makeSync()
    await sync.update(playlist)
    land("b")
    sync.settleAll()
    XCTAssertEqual(world.stored["p"], ["b", "x"])
    XCTAssertEqual(world.removals.map(\.order), [["b"]])
    // While that song plays on, a return to the app has nothing to redo.
    sync.settleAll()
    XCTAssertEqual(world.removals.count, 1)
    // Done as far as a screen shows; its file goes once it no longer plays.
    XCTAssertFalse(sync.isPending("p"))
    let listed = [Song.fixture("row-b", mediaFileId: "b")]
    XCTAssertNil(
      sync.notice(for: "p", isSmart: true, listed: listed, here: ["b", "x"], status: .idle))
    let again = await sync.update(playlist)
    XCTAssertEqual(again, .upToDate)
    // A new song meanwhile is an update like any other.
    world.server["p"] = ["b", "c"]
    let more = await sync.update(playlist)
    XCTAssertEqual(more, .started)
    XCTAssertTrue(sync.isPending("p"))
    land("c")
    sync.settle("p")
    XCTAssertFalse(sync.isPending("p"))
    world.playing = nil
    sync.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b", "c"])
    XCTAssertFalse(sync.isPending("p"))
  }

  /// An update that has everything but the file of the song in the player.
  private func heldUpdate() async -> PlaylistSync {
    download("b", "x")
    world.server["p"] = ["b"]
    world.playing = "x"
    let sync = makeSync()
    await sync.update(playlist)
    return sync
  }

  func testAHeldFileGoesWhenAnotherSongTakesThePlayer() async {
    let sync = await heldUpdate()
    XCTAssertEqual(world.stored["p"], ["b", "x"])
    XCTAssertFalse(sync.isPending("p"))

    world.playing = "b"
    sync.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b"])
    // The update is over: a launch finds nothing left of it.
    let removals = world.removals.count
    makeSync().settleAll()
    XCTAssertEqual(world.removals.count, removals)
  }

  /// The song of a queue restored at launch waits in the player: Play starts
  /// it from its file, so the file stays although nothing plays.
  func testARestoredQueuesSongKeepsItsFile() async {
    let sync = await heldUpdate()
    // Returns to the app, with the queue still paused on that song.
    sync.settleAll()
    sync.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b", "x"])
    XCTAssertFalse(sync.isPending("p"))
    let listed = [Song.fixture("row-b", mediaFileId: "b")]
    XCTAssertNil(
      sync.notice(for: "p", isSmart: true, listed: listed, here: ["b", "x"], status: .idle))
  }

  /// What waits for the song is kept on disk, so the next launch holds the
  /// file again for as long as its restored queue is on that song.
  func testARelaunchKeepsTheFileItsQueueStillPointsAt() async {
    _ = await heldUpdate()

    let relaunched = makeSync()
    relaunched.settleAll()
    XCTAssertEqual(world.stored["p"], ["b", "x"])
    XCTAssertFalse(relaunched.isPending("p"))
    // And the launch after that one.
    makeSync().settleAll()
    XCTAssertEqual(world.stored["p"], ["b", "x"])

    world.playing = "elsewhere"
    relaunched.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b"])
    XCTAssertFalse(makeSync().isPending("p"))
  }

  /// A station is no song of any download.
  func testAStationInThePlayerHoldsNothing() async {
    let sync = await heldUpdate()
    world.playing = nil
    sync.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b"])
    XCTAssertFalse(sync.isPending("p"))
  }

  /// A logout ends the update with the download as it is, before its
  /// cleared queue could let the file go: the playlist's next update does.
  func testALogoutLeavesAHeldFileToTheNextUpdate() async {
    let sync = await heldUpdate()
    sync.dropTargets()
    world.playing = nil
    sync.playbackMoved()
    XCTAssertEqual(world.stored["p"], ["b", "x"])
    XCTAssertFalse(sync.isPending("p"))

    let listed = [Song.fixture("row-b", mediaFileId: "b")]
    XCTAssertEqual(
      sync.notice(for: "p", isSmart: true, listed: listed, here: ["b", "x"], status: .idle),
      .differs(PlaylistSync.Drift(server: ["b"], here: ["b", "x"])))
    let next = await sync.update(playlist)
    XCTAssertEqual(next, .updated)
    XCTAssertEqual(world.stored["p"], ["b"])
  }

  /// A launch without a player that cannot read its stored queue does not
  /// know which file is in use.
  func testNothingGoesWhileTheQueueCannotBeRead() async {
    download("a", "b")
    world.server["p"] = ["b"]
    world.queueUnread = true
    let sync = makeSync()
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .started)
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertTrue(sync.isPending("p"))
    makeSync().settleAll()
    XCTAssertEqual(world.stored["p"], ["a", "b"])

    world.queueUnread = false
    sync.settleAll()
    XCTAssertEqual(world.stored["p"], ["b"])
    XCTAssertFalse(sync.isPending("p"))
  }

  func testARemovalThatFailedIsTriedAgain() async {
    download("a", "b")
    world.server["p"] = ["b"]
    world.removalFails = true
    let sync = makeSync()
    let outcome = await sync.update(playlist)
    XCTAssertEqual(outcome, .started)
    XCTAssertEqual(world.stored["p"], ["a", "b"])

    world.removalFails = false
    makeSync().settleAll()
    XCTAssertEqual(world.stored["p"], ["b"])
  }

  /// Once a day, for the playlists this account downloaded, and only those
  /// the server still lists.
  func testTheDailyRunFollowsEnrolledPlaylists() async {
    world.lists = .success([playlist, Playlist(id: "other", name: "Other")])
    world.downloads = ["p", "gone", "other"]
    world.stored = ["p": ["a"], "gone": ["a"], "other": ["a"]]
    world.server = ["p": ["b"], "gone": ["b"], "other": ["b"]]
    let sync = makeSync()
    for id in ["p", "gone"] { sync.enrol(id) }

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued, [["b"]])

    // Not again within the day, then again after it.
    world.server["p"] = ["c"]
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued.count, 1)
    world.now += PlaylistSync.checkInterval
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued.last, ["c"])
  }

  /// The daily run follows a playlist of picked songs as well, and leaves
  /// one that lists nothing alone.
  func testTheDailyRunFollowsPickedSongsButNeverEmpties() async {
    let picked = Playlist(id: "picked", name: "Picked")
    let emptied = Playlist(id: "emptied", name: "Emptied")
    world.lists = .success([picked, emptied])
    world.downloads = ["picked", "emptied"]
    world.stored = ["picked": ["a"], "emptied": ["a"]]
    world.server = ["picked": ["b"], "emptied": []]
    let sync = makeSync()
    for id in ["picked", "emptied"] { sync.enrol(id) }

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued, [["b"]])
    XCTAssertTrue(world.removals.isEmpty)
    XCTAssertEqual(world.stored["emptied"], ["a"])
  }

  func testTheDailyRunWaitsForItsSettingAndTheServer() async {
    world.lists = .success([playlist])
    download("a")
    world.server["p"] = ["b"]
    let sync = makeSync()
    sync.enrol("p")

    world.enabled = false
    sync.checkIfDue()
    await until { !sync.isChecking }
    world.enabled = true
    world.reachable = false
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertTrue(world.queued.isEmpty)

    // A list that could not be read does not use up the day, only the hour.
    world.reachable = true
    world.lists = .failure(World.Failure())
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertTrue(world.queued.isEmpty)
    world.lists = .success([playlist])
    world.now += PlaylistSync.retryInterval
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued, [["b"]])
  }

  /// A playlist whose songs could not be asked for holds no other back and
  /// leaves the run due, an hour later at the earliest.
  func testTheDailyRunComesBackAfterAFailedPlaylist() async {
    var other = Playlist(id: "z", name: "Other")
    other.rules = playlist.rules
    world.lists = .success([playlist, other])
    world.downloads = ["p", "z"]
    world.stored = ["p": ["a"], "z": ["a"]]
    world.server["z"] = ["y"]
    let sync = makeSync()
    sync.enrol("p")
    sync.enrol("z")

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued, [["y"]])

    world.server["p"] = ["b"]
    world.now += PlaylistSync.retryInterval
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(Set(world.queued), [["y"], ["b"]])
  }

  /// A run that did not get every answer asks the server again only after
  /// an hour, however often the app comes back to the front meanwhile.
  func testTheDailyRunWaitsAnHourAfterAFailedRun() async {
    world.lists = .success([playlist])
    download("a")
    var asks = 0
    world.whileAsking = { asks += 1 }
    let sync = makeSync()
    sync.enrol("p")

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(asks, 1)
    world.now += PlaylistSync.retryInterval - 1
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(asks, 1)

    world.now += 1
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(asks, 2)
  }

  /// Of a list that lost much of the download the daily run takes only the
  /// new songs, says so in the log, and the day counts; its Update, which
  /// the screen then offers, takes that list.
  func testTheDailyRunOnlyAddsFromAListThatShrank() async {
    world.lists = .success([playlist])
    download("a", "b", "c", "d", "e", "f")
    world.server["p"] = ["a", "b", "x"]
    var asks = 0
    world.whileAsking = { asks += 1 }
    let sync = makeSync()
    sync.enrol("p")

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(asks, 1)
    XCTAssertEqual(world.added, [["a", "b", "x"]])
    XCTAssertTrue(world.queued.isEmpty)
    XCTAssertFalse(sync.isPending("p"))
    await until {
      RequestLog.shared.entries.contains { $0.text.contains("Smart lists 3 songs, 6 here") }
    }

    // Nothing goes when the new song is here; the screen offers the rest.
    land("x")
    sync.settleAll()
    XCTAssertTrue(world.removals.isEmpty)
    let here: Set<String> = ["a", "b", "c", "d", "e", "f", "x"]
    let listed = ["a", "b", "x"].map { Song.fixture("row-\($0)", mediaFileId: $0) }
    XCTAssertEqual(
      sync.notice(for: "p", isSmart: true, listed: listed, here: here, status: .idle),
      .differs(.init(server: ["a", "b", "x"], here: here)))

    // Answered for the day.
    world.now += PlaylistSync.retryInterval
    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(asks, 1)

    let asked = await sync.update(playlist)
    XCTAssertEqual(asked, .updated)
    XCTAssertEqual(world.removals.map(\.keeping), [["a", "b", "x"]])
    XCTAssertEqual(world.stored["p"], ["a", "b", "x"])
  }

  /// An Update under way goes on through a daily list that lost much of the
  /// download, and removes only what its own list left out.
  func testAShrunkDailyListLeavesAnUpdateUnderWay() async {
    download("a", "b", "c", "d")
    world.server["p"] = ["a", "b", "c", "d", "e"]
    let sync = makeSync()
    await sync.update(playlist)
    XCTAssertTrue(sync.isPending("p"))

    world.server["p"] = ["a", "f"]
    let daily = await sync.update(playlist, by: .daily)
    XCTAssertEqual(daily, .kept)
    XCTAssertEqual(world.added, [["a", "f"]])
    XCTAssertTrue(sync.isPending("p"))

    land("e", "f")
    sync.settle("p")
    XCTAssertEqual(world.removals.map(\.keeping), [["a", "b", "c", "d", "e"]])
    XCTAssertEqual(world.removals.map(\.order), [["a", "b", "c", "d", "e"]])
    XCTAssertFalse(sync.isPending("p"))
  }

  /// A day's random pick has as many songs, other ones: the daily run takes
  /// it.
  func testTheDailyRunTakesANewPickOfTheSameLength() async {
    world.lists = .success([playlist])
    download("a", "b", "c", "d")
    world.server["p"] = ["e", "f", "g", "h"]
    let sync = makeSync()
    sync.enrol("p")

    sync.checkIfDue()
    await until { !sync.isChecking }
    XCTAssertEqual(world.queued, [["e", "f", "g", "h"]])
    XCTAssertTrue(sync.isPending("p"))
  }
}
