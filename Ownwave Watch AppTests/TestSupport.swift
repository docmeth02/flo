import XCTest

#if canImport(Ownwave_Watch_App)
  @testable import Ownwave_Watch_App
#endif

extension XCTestCase {
  /// A fresh defaults suite, removed when the test ends.
  func makeDefaults() -> UserDefaults {
    let name = "\(type(of: self)).\(UUID().uuidString)"
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
    return UserDefaults(suiteName: name)!
  }

  /// A folder of the test's own, removed when the test ends.
  func makeTemporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  /// `store`, a plain one unless given, on a memory container of its own.
  func makeMemoryStore<Store: CoreDataManager>(_ store: Store = CoreDataManager()) -> Store {
    store.persistentContainer = CoreDataManager.inMemoryContainer()
    return store
  }

  /// Lets an answer's hop to the main actor run; yielding elsewhere would not.
  @MainActor func settle() async {
    for _ in 0..<5 { await Task.yield() }
  }

  /// Waits until `holds`, for work that leaves the main actor on its way (a
  /// file written on its own queue) or takes more turns on a busy machine
  /// than `settle()` yields. Gives up after `limit`, so the assertion after
  /// it still reports.
  @MainActor func settle(limit: Duration = .seconds(10), until holds: () -> Bool) async {
    let deadline = ContinuousClock.now + limit
    while !holds(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(1))
    }
  }
}

/// A server call that waits until the test answers it; `record` keeps the
/// answer. On the main actor, where the tests read what was recorded.
@MainActor func answeredByTest(
  _ record: (@escaping (Result<Void, Error>) -> Void) -> Void
) async throws {
  try await withCheckedThrowingContinuation { continuation in
    record { continuation.resume(with: $0) }
  }
}

extension Song {
  /// A 200 s MP3 at 320 kbps, track 1 of disc 1; a test sets what it looks at.
  static func fixture(
    _ id: String, title: String? = nil, artist: String = "Artist", album: String = "al",
    albumName: String = "Album", disc: Int = 1, track: Int = 1, mediaFileId: String = ""
  ) -> Song {
    Song(
      id: id, title: title ?? "Song \(id)", albumId: album, albumName: albumName, artist: artist,
      trackNumber: track, discNumber: disc, bitRate: 320, sampleRate: 44100, suffix: "mp3",
      duration: 200, mediaFileId: mediaFileId)
  }
}
