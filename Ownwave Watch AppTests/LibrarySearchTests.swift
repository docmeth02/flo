import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class LibrarySearchTests: XCTestCase {
  private func artist(_ id: String, _ name: String) throws -> Artist {
    try JSONDecoder().decode(Artist.self, from: Data(#"{"id":"\#(id)","name":"\#(name)"}"#.utf8))
  }

  private func album(_ id: String, _ name: String, by artist: String) -> Album {
    Album(id: id, name: name, albumArtist: artist)
  }

  private func song(_ id: String, _ title: String, by artist: String, on album: String) -> Song {
    Song.fixture(
      id, title: title, artist: artist, album: "al-\(album)", albumName: album, mediaFileId: id)
  }

  private func search(
    _ query: String, artists: [Artist] = [], albums: [Album] = [], playlists: [Playlist] = [],
    songs: [Song] = []
  ) -> LibrarySearch.Results? {
    LibrarySearch.search(
      query, artists: artists, albums: albums, playlists: playlists, songs: songs,
      limits: .watch)
  }

  func testIgnoresCaseAndAccents() throws {
    let artists = [try artist("1", "Björk"), try artist("2", "Sigur Rós")]
    XCTAssertEqual(search("bjork", artists: artists)?.artists.map(\.id), ["1"])
    XCTAssertEqual(search("ROS", artists: artists)?.artists.map(\.id), ["2"])
    XCTAssertEqual(search("  Björk ", artists: artists)?.artists.map(\.id), ["1"])
  }

  func testMatchesTheDocumentedFields() {
    let albums = [album("a1", "Homogenic", by: "Björk"), album("a2", "Takk", by: "Sigur Rós")]
    XCTAssertEqual(search("sigur", albums: albums)?.albums.map(\.id), ["a2"])
    let songs = [
      song("s1", "Jóga", by: "Björk", on: "Homogenic"),
      song("s2", "Hoppípolla", by: "Sigur Rós", on: "Takk"),
    ]
    XCTAssertEqual(search("joga", songs: songs)?.songs.map(\.id), ["s1"])
    XCTAssertEqual(search("sigur", songs: songs)?.songs.map(\.id), ["s2"])
    XCTAssertEqual(search("homogenic", songs: songs)?.songs.map(\.id), ["s1"])
    XCTAssertEqual(search("nothing like this", albums: albums, songs: songs)?.isEmpty, true)
  }

  func testNamesStartingWithTheQueryComeFirst() {
    let songs = [
      song("s1", "Glove", by: "A", on: "B"),
      song("s2", "Track", by: "A", on: "Love"),
      song("s3", "Lovesong", by: "A", on: "B"),
    ]
    XCTAssertEqual(search("love", songs: songs)?.songs.map(\.id), ["s3", "s1", "s2"])
  }

  func testResultsAreCapped() throws {
    let artists = try (0..<20).map { try artist("ar\($0)", "Band \($0)") }
    let albums = (0..<20).map { album("al\($0)", "Record \($0)", by: "Band") }
    let songs = (0..<40).map { song("s\($0)", "Tune \($0)", by: "Band", on: "Record") }
    let results = search("band", artists: artists, albums: albums, songs: songs)
    XCTAssertEqual(results?.artists.count, LibrarySearch.Limits.watch.artists)
    XCTAssertEqual(results?.albums.count, LibrarySearch.Limits.watch.albums)
    XCTAssertEqual(results?.songs.count, LibrarySearch.Limits.watch.songs)
    // Within a rank the list's order is kept.
    XCTAssertEqual(results?.songs.first?.id, "s0")
  }

  /// Playlists match by name like the other groups: those starting with the
  /// query first, then the others in the list's order, up to the limit.
  func testPlaylistsMatchByNamePrefixFirstUpToTheLimit() {
    let lists = [
      Playlist(id: "p1", name: "Slow Run", comment: "morning"),
      Playlist(id: "p2", name: "Morning Run"),
      Playlist(id: "p3", name: "Running Late"),
      Playlist(id: "p4", name: "Évening"),
    ]
    XCTAssertEqual(search("run", playlists: lists)?.playlists.map(\.id), ["p3", "p1", "p2"])
    XCTAssertEqual(search("evening", playlists: lists)?.playlists.map(\.id), ["p4"])
    // The name alone is searched.
    XCTAssertEqual(search("morning", playlists: lists)?.playlists.map(\.id), ["p2"])

    let many = (0..<30).map { Playlist(id: "p\($0)", name: "Mix \($0)") }
    let capped = search("mix", playlists: many)?.playlists
    XCTAssertEqual(capped?.count, LibrarySearch.Limits.watch.playlists)
    XCTAssertEqual(capped?.first?.id, "p0")
    let phone = LibrarySearch.search(
      "mix", artists: [], albums: [], playlists: many, songs: [], limits: .phone)
    XCTAssertEqual(phone?.playlists.count, LibrarySearch.Limits.phone.playlists)
  }

  /// A search that finds only a playlist is not empty, and has no top
  /// result: that is an artist, an album or a song.
  func testAPlaylistAloneIsAResultButNeverTheTopOne() throws {
    let results = try XCTUnwrap(search("road", playlists: [Playlist(id: "p", name: "Road")]))
    XCTAssertFalse(results.isEmpty)
    XCTAssertNil(LibrarySearch.topResult("road", in: results) { _ in false })
    XCTAssertEqual(search("nothing", playlists: [Playlist(id: "p", name: "Road")])?.isEmpty, true)
  }

  func testABlankQuerySearchesNothing() throws {
    let artists = [try artist("1", "Björk")]
    XCTAssertNil(search("", artists: artists))
    XCTAssertNil(search("   ", artists: artists))
  }
}
