import Alamofire
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

/// Creating and changing playlists of picked songs.
final class PlaylistEditingTests: XCTestCase {
  private func body(_ form: some Encodable) throws -> String {
    let request = try URLEncodedFormParameterEncoder.inOrder.encode(
      form, into: URLRequest(url: "https://music.lan/rest/x", method: .post))
    return String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self)
  }

  /// The songs go in their order, one as often as it is named.
  func testANewPlaylistSendsItsSongsInOrder() throws {
    XCTAssertEqual(
      try body(PlaylistForm.Create(name: "Work out", songId: ["b", "a", "b"])),
      "name=Work%20out&songId=b&songId=a&songId=b")
    XCTAssertEqual(try body(PlaylistForm.Create(name: "Empty", songId: [])), "name=Empty")
  }

  /// One request renames, takes the old rows out and puts the draft in; what
  /// is not given is not sent, so adding songs changes nothing else.
  func testAChangeSendsOnlyWhatChanges() throws {
    typealias Change = PlaylistForm.Change
    XCTAssertEqual(
      try body(
        Change(playlistId: "p", name: "New", songIndexToRemove: [0, 1], songIdToAdd: ["b", "a"])),
      "playlistId=p&name=New&songIndexToRemove=0&songIndexToRemove=1&songIdToAdd=b&songIdToAdd=a")
    XCTAssertEqual(
      try body(Change(playlistId: "p", name: nil, songIndexToRemove: [], songIdToAdd: ["a"])),
      "playlistId=p&songIdToAdd=a")
    XCTAssertEqual(
      try body(Change(playlistId: "p", name: "Only", songIndexToRemove: [], songIdToAdd: [])),
      "playlistId=p&name=Only")
  }

  /// A downloaded playlist plays a song as often as it lists it.
  func testADownloadKeepsASongItHoldsTwice() {
    let rows = ["a", "b", "x"].map { Song.fixture("pl:p:\($0)", mediaFileId: $0) }
    XCTAssertEqual(
      DownloadStore.ordered(rows, by: ["b", "a", "b", "gone"]).map(\.mediaFileId),
      ["b", "a", "b", "x"])
  }

  /// The file of those orders as build 59 wrote it.
  func testTheRepeatsFileOfBuild59StillReads() throws {
    let url = try makeTemporaryFolder().appendingPathComponent("playlist-repeats.json")
    try Data(#"{"p":["m1","m2","m1"]}"#.utf8).write(to: url)
    let file = JSONFile(fileURL: url, label: "test", empty: DownloadStore.repeats.empty)
    XCTAssertEqual(try file.read(), ["p": ["m1", "m2", "m1"]])
  }

  /// A list the server gave without songs is empty whatever was counted
  /// before.
  func testAnEmptyListSaysNoCount() {
    var playlist = Playlist(id: "p", name: "Picked")
    playlist.songCount = 3
    playlist.duration = 600
    XCTAssertEqual(playlist.meta(loaded: []), "Playlist · 3 songs · 10 min")
    XCTAssertEqual(playlist.meta(loaded: [], isListed: true), "Playlist")
  }

  /// A save whose list could not be read again still reloads the playlist's
  /// screen, and makes up no date for it; a list read again shows the change
  /// by the server's date alone.
  func testASaveWithAnUnreadListChangesTheStampNotTheDate() {
    var saved = Playlist(id: "p", name: "Picked")
    saved.updatedAt = "2026-12-01T10:00:00Z"
    let before = saved.songsStamp(revision: 0)
    let unread = AlbumViewModel.songsRevision(0, saved: saved, listed: saved)
    XCTAssertNotEqual(saved.songsStamp(revision: unread), before)
    XCTAssertEqual(saved.songsStamp(revision: unread).updatedAt, saved.updatedAt)

    var listed = saved
    listed.updatedAt = "2026-12-01T10:05:00Z"
    XCTAssertEqual(AlbumViewModel.songsRevision(0, saved: saved, listed: listed), 0)
    XCTAssertNotEqual(listed.songsStamp(revision: 0), before)

    // A smart playlist's songs follow its rules alone.
    var smart = saved
    smart.rules = SmartRules(SmartRules.Tree())
    XCTAssertEqual(smart.songsStamp(revision: 1), smart.songsStamp(revision: 0))
  }

  /// A refresh keeps the songs on screen until the server's list is here,
  /// and what is shown when the server gave none.
  @MainActor func testARefreshKeepsWhatIsShown() async {
    let loader = CollectionSongs()
    let first = [Song.fixture("a")]
    await loader.load {
      AsyncStream {
        $0.yield(([], false))
        $0.yield((first, true))
        $0.finish()
      }
    }
    XCTAssertEqual(loader.songs, first)

    loader.refresh()
    var shown: [[Song]] = []
    let watching = loader.$songs.dropFirst().sink { shown.append($0) }
    let second = [Song.fixture("a"), Song.fixture("b")]
    await loader.load {
      AsyncStream {
        $0.yield(([], false))
        $0.yield((second, true))
        $0.finish()
      }
    }
    XCTAssertEqual(shown, [second])
    XCTAssertTrue(loader.isListed)

    loader.refresh()
    await loader.load {
      AsyncStream {
        $0.yield(([], false))
        $0.finish()
      }
    }
    XCTAssertEqual(loader.songs, second)
    watching.cancel()
  }

  /// A load a newer one took over from shows nothing more and leaves the
  /// newer one's state alone.
  @MainActor func testALoadTakenOverChangesNothing() async {
    let loader = CollectionSongs()
    var older: AsyncStream<CollectionSongs.List>.Continuation!
    let slow = AsyncStream<CollectionSongs.List> { older = $0 }
    let first = Task { await loader.load { slow } }
    // The older load is under way once the device's songs show.
    let device = [Song.fixture("device")]
    older.yield((device, false))
    for _ in 0..<1000 where loader.songs != device { await Task.yield() }
    XCTAssertEqual(loader.songs, device)

    loader.refresh()
    let newer = [Song.fixture("new")]
    await loader.load {
      AsyncStream {
        $0.yield(([], false))
        $0.yield((newer, true))
        $0.finish()
      }
    }
    older.yield(([Song.fixture("old")], true))
    older.finish()
    await first.value
    XCTAssertEqual(loader.songs, newer)
    XCTAssertTrue(loader.isListed)
    XCTAssertFalse(loader.isLoading)
  }

  /// A screen tells songs on their way from a collection that is neither
  /// on the device nor could be asked for, and from an empty one.
  @MainActor func testTellsLoadingFromUnavailable() async {
    let loader = CollectionSongs()
    // The screen's first frame, before its task runs.
    XCTAssertTrue(loader.isLoading)
    XCTAssertFalse(loader.isUnavailable)
    var device: AsyncStream<CollectionSongs.List>.Continuation!
    let lists = AsyncStream<CollectionSongs.List> { device = $0 }
    let loading = Task { await loader.load { lists } }
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(loader.isLoading)
    // None on the device, and the server did not answer.
    device.yield(([], false))
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(loader.isLoading)
    device.finish()
    await loading.value
    XCTAssertFalse(loader.isLoading)
    XCTAssertTrue(loader.isUnavailable)

    loader.reload()
    XCTAssertTrue(loader.isLoading)
    XCTAssertFalse(loader.isUnavailable)
    // The server lists none: empty, not unavailable.
    await loader.load {
      AsyncStream {
        $0.yield(([], false))
        $0.yield(([], true))
        $0.finish()
      }
    }
    XCTAssertFalse(loader.isLoading)
    XCTAssertFalse(loader.isUnavailable)

    // The device's songs without the server's list.
    loader.reload()
    await loader.load {
      AsyncStream {
        $0.yield(([Song.fixture("a")], false))
        $0.finish()
      }
    }
    XCTAssertFalse(loader.isUnavailable)
    XCTAssertFalse(loader.isListed)
  }

  /// After a removed download the device has no songs left: the screen
  /// reads as loading until the server's list is here.
  @MainActor func testARemovedDownloadLoadsUntilTheServerAnswers() async {
    let loader = CollectionSongs()
    await loader.load {
      AsyncStream {
        $0.yield(([Song.fixture("a")], false))
        $0.finish()
      }
    }
    XCTAssertFalse(loader.isLoading)

    loader.reload()
    var server: AsyncStream<CollectionSongs.List>.Continuation!
    let lists = AsyncStream<CollectionSongs.List> { server = $0 }
    let loading = Task { await loader.load { lists } }
    server.yield(([], false))
    for _ in 0..<10 { await Task.yield() }
    XCTAssertTrue(loader.songs.isEmpty)
    XCTAssertTrue(loader.isLoading)
    server.yield(([Song.fixture("a")], true))
    server.finish()
    await loading.value
    XCTAssertFalse(loader.isLoading)
    XCTAssertTrue(loader.isListed)
  }

  /// A load cut short, by its screen leaving or the reload that follows it,
  /// says nothing about the songs and leaves loading to the next load.
  @MainActor func testACancelledLoadIsNotUnavailable() async {
    let loader = CollectionSongs()
    var server: AsyncStream<CollectionSongs.List>.Continuation!
    let never = AsyncStream<CollectionSongs.List> { server = $0 }
    let loading = Task { await loader.load { never } }
    for _ in 0..<10 { await Task.yield() }
    loading.cancel()
    await loading.value
    XCTAssertTrue(loader.isLoading)
    XCTAssertFalse(loader.isUnavailable)
    server.finish()
  }

  /// One song the playlist holds already is asked about by its name, and
  /// goes in again only on Add Anyway.
  func testASongAlreadyInThePlaylistIsAskedAbout() throws {
    let held = [Song.fixture("a"), Song.fixture("b")]
    XCTAssertNil(DuplicateQuestion(adding: [Song.fixture("c")], to: held))
    let question = try XCTUnwrap(
      DuplicateQuestion(adding: [Song.fixture("a", title: "Alpha")], to: held, named: "Mix"))
    XCTAssertEqual(question.title, "Already in “Mix”")
    XCTAssertEqual(question.message, "“Alpha” is already in this playlist.")
    XCTAssertEqual(question.choices.map(\.label), ["Add Anyway"])
    XCTAssertEqual(question.choices[0].songs.map(\.id), ["a"])
  }

  /// Songs that are all in the playlist can only go in again as a whole.
  func testSongsAllInThePlaylistGoInAgainOrNotAtAll() throws {
    let held = [Song.fixture("a"), Song.fixture("b"), Song.fixture("c")]
    let question = try XCTUnwrap(
      DuplicateQuestion(adding: [Song.fixture("b"), Song.fixture("a")], to: held))
    XCTAssertEqual(question.title, "Already in this playlist")
    XCTAssertEqual(question.message, "All 2 songs are already in this playlist.")
    XCTAssertEqual(question.choices.map(\.label), ["Add All 2"])
    XCTAssertEqual(question.choices[0].songs.map(\.id), ["b", "a"])
  }

  /// Of songs partly in the playlist the new ones can go in alone, in their
  /// order and as often as they were picked: a song that only repeats among
  /// the new ones is no duplicate of the playlist's.
  func testSomeSongsInThePlaylistOfferTheNewOnesAlone() throws {
    let held = [Song.fixture("a")]
    let adding = ["n", "a", "m", "n"].map { Song.fixture($0) }
    let question = try XCTUnwrap(DuplicateQuestion(adding: adding, to: held))
    XCTAssertEqual(question.message, "1 of these 4 songs is already in this playlist.")
    XCTAssertEqual(question.choices.map(\.label), ["Add 3 New Songs", "Add All 4"])
    XCTAssertEqual(question.choices[0].songs.map(\.id), ["n", "m", "n"])
    XCTAssertEqual(question.choices[1].songs.map(\.id), ["n", "a", "m", "n"])
    // A song the playlist knows by its media file is the same song.
    XCTAssertNotNil(
      DuplicateQuestion(
        adding: [Song.fixture("x", mediaFileId: "m1")],
        to: [Song.fixture("y", mediaFileId: "m1")]))
    XCTAssertNil(DuplicateQuestion(adding: [Song.fixture("n"), Song.fixture("n")], to: held))
  }

  /// A Save takes out every row the playlist may hold, also songs added
  /// elsewhere since it was read: the songs known or drafted, whichever is
  /// more, and the margin.
  func testASaveRemovesMoreRowsThanThePlaylistHolds() {
    XCTAssertEqual(AlbumViewModel.rowsToRemove(known: 12, draft: 3), 512)
    XCTAssertEqual(AlbumViewModel.rowsToRemove(known: 3, draft: 12), 512)
    XCTAssertEqual(AlbumViewModel.rowsToRemove(known: 0, draft: 0), AlbumViewModel.replaceMargin)
  }

  /// Only its owner edits a playlist here, and none that a file brings: the
  /// songs of one of picked songs, the rules of a smart one the editor
  /// understands.
  func testOnlyTheOwnerEditsAPlaylistThatIsNoFile() throws {
    var picked = Playlist(id: "p", name: "Picked")
    picked.ownerId = "u1"
    XCTAssertTrue(picked.hasEditableSongs(by: "u1"))
    XCTAssertFalse(picked.hasEditableRules(by: "u1"))
    XCTAssertFalse(picked.hasEditableSongs(by: "u2"))
    XCTAssertFalse(picked.hasEditableSongs(by: nil))

    let rules = SmartRules(
      SmartRules.Tree(startingWith: SmartRules.Rule(.artist, .is, .text("A"))))
    var smart = picked
    smart.rules = rules
    XCTAssertTrue(smart.hasEditableRules(by: "u1"))
    XCTAssertFalse(smart.hasEditableSongs(by: "u1"))
    XCTAssertFalse(smart.hasEditableRules(by: "u2"))
    // Rules made in another app are kept, not edited.
    smart.rules = try JSONDecoder().decode(
      SmartRules.self, from: Data(#"{"all": [{"gt": {"bpm": 1}}]}"#.utf8))
    XCTAssertFalse(smart.hasEditableRules(by: "u1"))

    picked.isImported = true
    XCTAssertFalse(picked.hasEditableSongs(by: "u1"))
    smart.rules = rules
    smart.isImported = true
    XCTAssertFalse(smart.hasEditableRules(by: "u1"))
  }
}
