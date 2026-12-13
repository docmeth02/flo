import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class WatchLinkTests: XCTestCase {
  func testPayloadsSurviveTheTrip() {
    let message = Link.Message.signIn(
      Link.SignIn(server: "https://music.lan", user: "u", password: "p", accountKey: "music.lan|id")
    )
    XCTAssertEqual(Link.decode(Link.Message.self, from: Link.encode(message)), message)

    let reply = Link.Reply.otherAccount(user: "v", host: "music.lan")
    XCTAssertEqual(Link.decode(Link.Reply.self, from: Link.encode(reply)), reply)
    XCTAssertEqual(
      Link.otherAccountMessage(user: "v", host: "music.lan"),
      "The watch is signed in as v on music.lan. Log out there first.")
    XCTAssertEqual(
      Link.otherAccountMessage(user: "", host: "music.lan"),
      "The watch is signed in to another account. Log out there first.")

    var state = Link.WatchState()
    state.account = .init(user: "u", host: "music.lan", key: "music.lan|id")
    state.collections = [.init(id: "a1", name: "Album", songs: 9, kbps: 192)]
    state.incoming = ["a2": 3]
    XCTAssertEqual(Link.decode(Link.WatchState.self, from: Link.encode(state)), state)

    var song = Song(
      id: "s1", title: "Title", albumId: "a1", albumName: "Album", artist: "Artist",
      trackNumber: 2, discNumber: 1, bitRate: 900, sampleRate: 44100, suffix: "flac",
      duration: 201, mediaFileId: "m1")
    song.artistId = "ar1"
    var album = Album()
    album.id = "a1"
    album.name = "Album"
    album.albumArtist = "Artist"
    let info = Link.FileInfo(
      kind: .song, accountKey: "music.lan|id", collectionId: "a1", songCount: 9, album: album,
      song: song, suffix: "mp3", kbps: 192)
    let decoded = Link.decode(Link.FileInfo.self, from: Link.encode(info))
    XCTAssertEqual(decoded, info)
    XCTAssertEqual(decoded?.song?.mediaFileId, "m1")
    XCTAssertEqual(decoded?.song?.artistId, "ar1")
  }

  /// Anything else in a dictionary reads as nothing rather than as a default.
  func testForeignDictionariesDecodeToNothing() {
    XCTAssertNil(Link.decode(Link.PhoneState.self, from: [:]))
    XCTAssertNil(Link.decode(Link.PhoneState.self, from: ["payload": "text"]))
    XCTAssertNil(Link.decode(Link.PhoneState.self, from: ["payload": Data("{}".utf8)]))
    let phone = Link.PhoneState(
      share: true, streamingBitRate: "160", downloadBitRate: "0", keepPlaying: false,
      downloadOverCellular: true,
      sending: ["a1": 9])
    XCTAssertEqual(Link.decode(Link.PhoneState.self, from: Link.encode(phone)), phone)
    XCTAssertNil(Link.decode(Link.FileInfo.self, from: Link.encode(phone)))
  }

  /// The keys a payload travels with, and those of the object or the first
  /// list entry at `path` in it.
  private func keys(of value: some Encodable, at path: String...) throws -> Set<String> {
    let data = try XCTUnwrap(Link.encode(value)["payload"] as? Data)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    for key in path {
      let inner = object[key]
      object = try XCTUnwrap(inner as? [String: Any] ?? (inner as? [[String: Any]])?.first)
    }
    return Set(object.keys)
  }

  /// The other device may run another build: a key renamed here reads there
  /// as a field left out, or fails the whole payload.
  func testLinkStatesKeepTheirKeys() throws {
    let phone = Link.PhoneState(
      share: true, streamingBitRate: "160", downloadBitRate: "0", keepPlaying: false,
      downloadOverCellular: true, mixVariety: "balanced", showMixReasons: true, handoff: true,
      syncQueue: false, syncSmartPlaylists: true, normalizeVolume: true, volumeBoost: 3,
      sending: ["a1": 9])
    XCTAssertEqual(
      try keys(of: phone),
      [
        "share", "streamingBitRate", "downloadBitRate", "keepPlaying", "downloadOverCellular",
        "mixVariety", "showMixReasons", "handoff", "syncQueue", "syncSmartPlaylists",
        "normalizeVolume", "volumeBoost", "sending",
      ])

    var watch = Link.WatchState()
    watch.account = .init(user: "u", host: "music.lan", key: "music.lan|id")
    watch.collections = [.init(id: "a1", name: "Album", songs: 9, kbps: 192, downloading: 3)]
    watch.handoff = true
    XCTAssertEqual(
      try keys(of: watch),
      [
        "account", "downloadBitRate", "collections", "incoming", "musicBytes", "freeBytes",
        "handoff",
      ])
    XCTAssertEqual(try keys(of: watch, at: "account"), ["user", "host", "key"])
    XCTAssertEqual(
      try keys(of: watch, at: "collections"), ["id", "name", "songs", "kbps", "downloading"])

    let info = Link.FileInfo(
      kind: .song, accountKey: "music.lan|id", collectionId: "a1", songCount: 9,
      album: Album(id: "a1", name: "Album"), song: .fixture("s1"), suffix: "mp3", kbps: 192)
    XCTAssertEqual(
      try keys(of: info),
      ["kind", "accountKey", "collectionId", "songCount", "album", "song", "suffix", "kbps"])
  }

  /// A phone of an older build leaves out every field added since the link's
  /// first one, and the watch reads each as not said.
  func testAnOlderPhoneLeavesEveryNewerFieldOut() throws {
    let older = #"""
      {"share":true,"streamingBitRate":"192","downloadBitRate":"0","keepPlaying":true,
      "sending":{"a1":3}}
      """#
    let phone = try XCTUnwrap(
      Link.decode(Link.PhoneState.self, from: ["payload": Data(older.utf8)]))
    XCTAssertEqual(
      phone,
      Link.PhoneState(
        share: true, streamingBitRate: "192", downloadBitRate: "0", keepPlaying: true,
        sending: ["a1": 3]))
    XCTAssertNil(phone.downloadOverCellular)
    XCTAssertNil(phone.mixVariety)
    XCTAssertNil(phone.showMixReasons)
    XCTAssertNil(phone.handoff)
    XCTAssertNil(phone.syncQueue)
    XCTAssertNil(phone.syncSmartPlaylists)
    XCTAssertNil(phone.normalizeVolume)
    XCTAssertNil(phone.volumeBoost)

    var newer = phone
    newer.showMixReasons = false
    newer.normalizeVolume = true
    newer.volumeBoost = 6
    XCTAssertEqual(Link.decode(Link.PhoneState.self, from: Link.encode(newer)), newer)
  }

  /// A watch of an older build says nothing of handoffs or of its own
  /// downloads; signed out it names no account, and an album whose songs
  /// came at different bitrates names none.
  func testAnOlderWatchLeavesEveryNewerFieldOut() throws {
    let older = #"""
      {"account":{"user":"u","host":"music.lan","key":"music.lan|id"},"downloadBitRate":"192",
      "collections":[{"id":"a1","name":"Album","songs":9,"kbps":192},
        {"id":"a2","name":"Mixed","songs":2}],
      "incoming":{"a3":3},"musicBytes":1000,"freeBytes":2000}
      """#
    let watch = try XCTUnwrap(
      Link.decode(Link.WatchState.self, from: ["payload": Data(older.utf8)]))
    var expected = Link.WatchState()
    expected.account = .init(user: "u", host: "music.lan", key: "music.lan|id")
    expected.collections = [
      .init(id: "a1", name: "Album", songs: 9, kbps: 192),
      .init(id: "a2", name: "Mixed", songs: 2, kbps: nil),
    ]
    expected.incoming = ["a3": 3]
    expected.musicBytes = 1000
    expected.freeBytes = 2000
    XCTAssertEqual(watch, expected)
    XCTAssertNil(watch.handoff)
    XCTAssertEqual(watch.collections.map(\.downloading), [nil, nil])

    let signedOut = #"""
      {"downloadBitRate":"192","collections":[],"incoming":{},"musicBytes":0,"freeBytes":0}
      """#
    XCTAssertEqual(
      Link.decode(Link.WatchState.self, from: ["payload": Data(signedOut.utf8)]),
      Link.WatchState())
  }

  /// A cover from a phone of an older build: no song, and an album from
  /// before albums said when they were added or stood in for playlists.
  func testAnOlderPhonesFileStillReads() throws {
    let older = #"""
      {"kind":"cover","accountKey":"music.lan|id","collectionId":"a1","songCount":9,
      "album":{"id":"a1","name":"Album","albumArtist":"Artist","artist":"Artist","artistId":"",
        "albumArtistId":"","songs":[],"genre":"","minYear":0,"explicitStatus":"",
        "starred":false},
      "suffix":"png","kbps":0}
      """#
    let info = try XCTUnwrap(Link.decode(Link.FileInfo.self, from: ["payload": Data(older.utf8)]))
    XCTAssertEqual(
      info,
      Link.FileInfo(
        kind: .cover, accountKey: "music.lan|id", collectionId: "a1", songCount: 9,
        album: Album(id: "a1", name: "Album", albumArtist: "Artist", artist: "Artist"),
        song: nil, suffix: "png", kbps: 0))
  }

  /// A send's songs count once downloaded and once transferred, a transfer
  /// by its share sent, and the send is over when neither is left.
  func testASendsProgressCountsDownloadsAndTransfers() throws {
    XCTAssertEqual(Link.sendProgress(songs: 4, downloading: 4, unsent: []), 0)
    // Two downloaded and handed over, one of them half sent.
    XCTAssertEqual(
      try XCTUnwrap(Link.sendProgress(songs: 4, downloading: 2, unsent: [1, 0.5])), 0.3125,
      accuracy: 0.0001)
    // Three delivered, the last on its way.
    XCTAssertEqual(
      try XCTUnwrap(Link.sendProgress(songs: 4, downloading: 0, unsent: [0.25])), 0.96875,
      accuracy: 0.0001)
    // A transfer that just finished may still be listed.
    XCTAssertEqual(Link.sendProgress(songs: 4, downloading: 0, unsent: [0]), 1)
    XCTAssertNil(Link.sendProgress(songs: 4, downloading: 0, unsent: []))
  }

  /// An album is on the watch only with as many songs as it has: a partly
  /// arrived one may be sent again.
  func testAnAlbumIsOnTheWatchOnlyWithAllItsSongs() {
    var state = Link.WatchState()
    state.collections = [.init(id: "a1", name: "Album", songs: 9, kbps: 192)]
    XCTAssertTrue(state.holds("a1", songs: 9))
    XCTAssertTrue(state.holds("a1", songs: 8))
    XCTAssertFalse(state.holds("a1", songs: 10))
    XCTAssertFalse(state.holds("a2", songs: 1))
  }

  /// The watch expects what the phone sends less what is here, and nothing
  /// more of an album that has all its songs or more.
  func testIncomingIsWhatThePhoneSendsLessWhatIsHere() {
    let here = ["a1": 3, "a2": 9, "a3": 12]
    let incoming = Link.incoming(sending: ["a1": 9, "a2": 9, "a3": 9, "a4": 5]) { here[$0] ?? 0 }
    XCTAssertEqual(incoming, ["a1": 6, "a4": 5])
    XCTAssertEqual(Link.incoming(sending: [:]) { _ in 0 }, [:])
  }

  /// A signed-out watch signs in with the phone's request; a signed-in one
  /// keeps its login and tells the phone whether that is its account.
  func testASignedInWatchKeepsItsLogin() {
    let request = Link.SignIn(
      server: "https://music.lan", user: "u", password: "p", accountKey: "music.lan|id")
    let other = Link.WatchState.Account(user: "v", host: "music.lan", key: "music.lan|other")
    func answer(isLoggedIn: Bool, key: String?) -> Link.SignInAnswer {
      Link.signInAnswer(to: request, isLoggedIn: isLoggedIn, accountKey: key, account: other)
    }
    XCTAssertEqual(answer(isLoggedIn: false, key: nil), .signIn)
    XCTAssertEqual(answer(isLoggedIn: true, key: "music.lan|id"), .finished(error: nil))
    XCTAssertEqual(
      answer(isLoggedIn: true, key: "music.lan|other"),
      .finished(error: "The watch is signed in as v on music.lan. Log out there first."))
    // A login the Keychain would not read has no account to compare.
    XCTAssertEqual(
      answer(isLoggedIn: true, key: nil),
      .finished(error: "The watch cannot read its login right now. Try again later."))
    // The account's name is asked for only to name another account.
    var asked = 0
    func account() -> Link.WatchState.Account? {
      asked += 1
      return nil
    }
    _ = Link.signInAnswer(
      to: request, isLoggedIn: true, accountKey: "music.lan|id", account: account())
    XCTAssertEqual(asked, 0)
    XCTAssertEqual(
      Link.signInAnswer(
        to: request, isLoggedIn: true, accountKey: "music.lan|x", account: account()),
      .finished(error: "The watch is signed in to another account. Log out there first."))
    XCTAssertEqual(asked, 1)
  }
}
