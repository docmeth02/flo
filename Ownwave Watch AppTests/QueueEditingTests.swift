import CoreData
import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

final class QueueEditingTests: XCTestCase {
  private var service: PlaybackService!

  override func setUpWithError() throws {
    let container = CoreDataManager.inMemoryContainer()
    service = PlaybackService(context: container.viewContext)
  }

  private func entries(_ ids: String...) -> [QueueEntity] {
    ids.map {
      service.makeEntry(
        song: Song.fixture($0, album: "album"),
        context: "Album", isFromPlaylist: false)
    }
  }

  private func assertStored(_ ids: [String], file: StaticString = #filePath, line: UInt = #line) {
    let stored = service.getQueue()
    XCTAssertEqual(stored.map(\.id), ids, file: file, line: line)
    XCTAssertEqual(stored.map(\.position), Array(0..<Int32(ids.count)), file: file, line: line)
  }

  func testEditsKeepTheStoredOrder() {
    var order = entries("a", "b", "c")
    XCTAssertTrue(service.store(order: order))
    assertStored(["a", "b", "c"])

    // Play Next after "a", then Add to Queue.
    order.insert(contentsOf: entries("x", "y"), at: 1)
    XCTAssertTrue(service.store(order: order))
    assertStored(["a", "x", "y", "b", "c"])
    order.append(contentsOf: entries("z"))
    XCTAssertTrue(service.store(order: order))
    assertStored(["a", "x", "y", "b", "c", "z"])

    // A removed row is deleted, not just left out.
    let removed = order.remove(at: 3)
    XCTAssertTrue(service.store(order: order))
    assertStored(["a", "x", "y", "c", "z"])
    XCTAssertTrue(removed.isDeleted || removed.managedObjectContext == nil)

    // Moved next: the same rows, renumbered.
    order.insert(order.remove(at: 4), at: 1)
    XCTAssertTrue(service.store(order: order))
    assertStored(["a", "z", "x", "y", "c"])
  }

  /// Now Playing names the album beside the artist only where the source
  /// above does not: not for a queue played from that album, not for a song
  /// without an album, which the queue files under its source, and not for
  /// a station.
  func testARowNamesItsAlbumOnlyWhereItsSourceDoesNot() {
    func shownAlbum(_ song: Song, from context: String) -> String? {
      service.makeEntry(song: song, context: context, isFromPlaylist: false).shownAlbum
    }
    let song = Song.fixture("a", albumName: "Album")
    XCTAssertEqual(shownAlbum(song, from: "Liked Songs"), "Album")
    XCTAssertEqual(shownAlbum(song, from: SongCollection.Name.smartShuffle), "Album")
    XCTAssertNil(shownAlbum(song, from: "Album"))
    XCTAssertNil(shownAlbum(.fixture("b", albumName: ""), from: "Liked Songs"))
    XCTAssertNil(shownAlbum(.fixture("d", albumName: "[Unknown Album]"), from: "Liked Songs"))

    let station = Radio(id: "r", name: "Station", streamUrl: "https://radio.example/stream")
      .toPlayable()
    XCTAssertNil(shownAlbum(station.songs[0], from: station.name))
    var tagged = entries("c")[0]
    tagged.albumName = nil
    XCTAssertNil(tagged.shownAlbum)
    tagged = service.makeEntry(song: station.songs[0], context: "Other", isFromPlaylist: false)
    tagged.albumName = "Album"
    XCTAssertNil(tagged.shownAlbum)
  }

  /// Undo rebuilds a removed row from its values; it must be the same song.
  func testUndoSnapshotRebuildsTheRow() {
    let original = entries("b")[0]
    original.isFromPlaylist = true
    let song = Song(from: original)
    let rebuilt = service.makeEntry(
      song: song, context: original.contextName ?? "", isFromPlaylist: original.isFromPlaylist)

    for key in original.entity.attributesByName.keys where key != "position" {
      XCTAssertEqual(
        original.value(forKey: key) as? NSObject, rebuilt.value(forKey: key) as? NSObject, key)
    }
  }
}
