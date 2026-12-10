//
//  PlaybackJournal.swift
//  Ownwave
//

import CoreData
import Foundation

/// How a song came to play. A skip says more about a song the app picked
/// than about one the user did.
enum PlaybackOrigin: String {
  case smartShuffle, keepPlaying, album, playlist, starred, cached

  /// A mix or its Keep Playing continuation picked the song.
  var isMix: Bool { self == .smartShuffle || self == .keepPlaying }
}

/// The journal's recent events of the logged-in account.
struct JournalSnapshot: Sendable {
  /// playbackID → latest heard or skip time, as far back as the longest
  /// rest a mix gives a song (`PlaybackJournal.heardWindow`).
  var lastHeardAt: [String: Date] = [:]
  /// playbackID → latest heard time without the skips, as far back as
  /// `lastHeardAt`: the last listen a mix's reason names.
  var lastPlayedAt: [String: Date] = [:]
  /// playbackID → latest heard time without the skips, last 48 h: what was
  /// played, for Recently Played.
  var playedAt: [String: Date] = [:]
  /// playbackID → skips in the last 14 d, without those taken back.
  var skips: [String: [SkipEvent]] = [:]

  struct SkipEvent: Sendable {
    let at: Date
    let weight: Double
    let artistKey: String
  }
}

/// This device's own record of what it played, one HistoryEntity row per
/// heard or skipped song and account. The server's play log knows nothing of skips
/// and hears of offline plays late; the journal covers both for cooldowns
/// and skip penalties. Writes happen on the main thread.
final class PlaybackJournal {
  static let shared = PlaybackJournal()

  /// A skip after at most this much listening is early.
  static let earlySkipSeconds: Double = 10

  private static let retention: TimeInterval = 30 * 86400
  /// A heard or skipped song rests in mixes as long as the longest cooldown
  /// a mix variety gives it.
  static let heardWindow: TimeInterval =
    MixRanker.Variety.allCases.map { MixRanker.Config(variety: $0).cooldownHours }.max()! * 3600
  private static let playedWindow: TimeInterval = 48 * 3600
  static let skipWindow: TimeInterval = 14 * 86400
  /// The origin of a skip taken back: it still rests the song, but weighs
  /// nothing and is listed nowhere.
  private static let forgiven = "forgiven"

  private let store: CoreDataManager
  private let accountKey: () -> String?

  /// The parameters are for tests; the app uses the shared store and
  /// AuthService.
  init(
    store: CoreDataManager = .shared,
    accountKey: @escaping () -> String? = { AuthService.shared.accountKey }
  ) {
    self.store = store
    self.accountKey = accountKey
    NotificationCenter.default.addObserver(forName: .didLogout, object: nil, queue: nil) {
      [weak self] _ in
      self?.forgetLoggedOutAccounts()
    }
  }

  /// The song qualified as a play.
  func recordHeard(_ item: QueueEntity, origin: PlaybackOrigin, listenedSeconds: Double) {
    record(item, origin: origin, listenedSeconds: listenedSeconds, skipped: false)
  }

  /// The user moved on from the song early. Rows keep the listened time, from
  /// which the snapshot tells early skips apart again.
  func recordSkip(_ item: QueueEntity, origin: PlaybackOrigin, listenedSeconds: Double) {
    record(item, origin: origin, listenedSeconds: listenedSeconds, skipped: true)
  }

  func snapshot() async -> JournalSnapshot {
    guard let key = accountKey() else { return JournalSnapshot() }
    let now = Date()
    let since = now.addingTimeInterval(-max(Self.heardWindow, Self.skipWindow))

    return await store.performBackground { context in
      var snapshot = JournalSnapshot()
      let request = NSFetchRequest<HistoryEntity>(entityName: "HistoryEntity")
      request.predicate = NSPredicate(
        format: "accountKey == %@ AND timestamp >= %@", key, since as NSDate)

      for row in (try? context.fetch(request)) ?? [] {
        guard let id = row.songId, !id.isEmpty, let at = row.timestamp else { continue }
        let age = now.timeIntervalSince(at)
        if age <= Self.heardWindow {
          snapshot.lastHeardAt[id] = max(snapshot.lastHeardAt[id] ?? at, at)
          if !row.skipped { snapshot.lastPlayedAt[id] = max(snapshot.lastPlayedAt[id] ?? at, at) }
        }
        if !row.skipped, age <= Self.playedWindow {
          snapshot.playedAt[id] = max(snapshot.playedAt[id] ?? at, at)
        }
        if row.skipped, row.origin != Self.forgiven {
          snapshot.skips[id, default: []].append(
            JournalSnapshot.SkipEvent(
              at: at, weight: Self.skipWeight(origin: row.origin, listened: row.listenedSeconds),
              artistKey: ArtistIdentity.key(name: row.artistName, mbid: nil) ?? ""))
        }
      }
      return snapshot
    }
  }

  /// A song skipped in the last 14 days, the window its skips weigh in.
  struct SkippedSong: Sendable, Equatable {
    let songId: String
    let title: String
    let artist: String
    let albumId: String
    var count: Int
    let latest: Date
  }

  /// The songs skipped in the skip window, latest skip first.
  func recentSkips() async -> [SkippedSong] {
    guard let key = accountKey() else { return [] }
    let since = Date().addingTimeInterval(-Self.skipWindow)

    return await store.performBackground { context in
      let request = NSFetchRequest<HistoryEntity>(entityName: "HistoryEntity")
      request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
        NSPredicate(format: "accountKey == %@ AND timestamp >= %@", key, since as NSDate),
        Self.standingSkips,
      ])
      request.sortDescriptors = [NSSortDescriptor(key: "timestamp", ascending: false)]
      var songs: [String: SkippedSong] = [:]
      var order: [String] = []
      for row in (try? context.fetch(request)) ?? [] {
        guard let id = row.songId, !id.isEmpty, let at = row.timestamp else { continue }
        if songs[id] != nil {
          songs[id]?.count += 1
        } else {
          order.append(id)
          songs[id] = SkippedSong(
            songId: id, title: row.trackName ?? "", artist: row.artistName ?? "",
            albumId: row.albumId ?? "", count: 1, latest: at)
        }
      }
      return order.compactMap { songs[$0] }
    }
  }

  /// A skip taken back, with the origin `restoreSkips` gives it again.
  struct ForgivenSkip: Sendable {
    let row: NSManagedObjectID
    let origin: String?
  }

  /// Skip rows not taken back.
  private static let standingSkips = NSPredicate(
    format: "skipped == YES AND (origin == nil OR origin != %@)", forgiven)

  /// Takes back the song's skips: they still rest the song, but lose their
  /// penalty and leave the skip list; a skip was never a play, so Recently
  /// Played still leaves them out. Returns them for `restoreSkips`, none when
  /// the change could not be saved.
  @MainActor func forgetSkips(songId: String) -> [ForgivenSkip] {
    guard let key = accountKey() else { return [] }
    let request = NSFetchRequest<HistoryEntity>(entityName: "HistoryEntity")
    request.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
      NSPredicate(format: "accountKey == %@ AND songId == %@", key, songId), Self.standingSkips,
    ])
    let rows = (try? store.viewContext.fetch(request)) ?? []
    let skips = rows.map { ForgivenSkip(row: $0.objectID, origin: $0.origin) }
    rows.forEach { $0.origin = Self.forgiven }
    guard store.saveRecord() else { return [] }
    return skips
  }

  @MainActor func restoreSkips(_ skips: [ForgivenSkip]) {
    let context = store.viewContext
    for skip in skips {
      (try? context.existingObject(with: skip.row) as? HistoryEntity)?.origin = skip.origin
    }
    store.saveRecord()
  }

  /// Drops rows older than 30 days.
  func pruneOld() {
    guard !store.isUsingVolatileStore else { return }
    let cutoff = Date().addingTimeInterval(-Self.retention)
    Task {
      let removed = await store.performBackground { context in
        context.batchDelete(
          "HistoryEntity", NSPredicate(format: "timestamp < %@", cutoff as NSDate))
      }
      debugLog("journal: pruned \(removed ?? 0) rows")
    }
  }

  // MARK: - Private

  private func record(
    _ item: QueueEntity, origin: PlaybackOrigin, listenedSeconds: Double, skipped: Bool
  ) {
    guard let key = accountKey(), let id = item.id, !id.isEmpty else { return }

    let row = HistoryEntity(context: store.viewContext)
    row.accountKey = key
    row.songId = id
    row.trackName = item.songName
    row.artistName = item.artistName
    row.albumId = item.albumId
    row.origin = origin.rawValue
    row.listenedSeconds = listenedSeconds
    row.skipped = skipped
    row.timestamp = Date()
    store.saveRecord()

    let early = listenedSeconds <= Self.earlySkipSeconds
    debugLog(
      "journal: \(skipped ? (early ? "early skip" : "skip") : "heard") \(id) "
        + "origin=\(origin.rawValue) listened=\(String(format: "%.1f", listenedSeconds))s")
  }

  /// The local journal belongs to the account that wrote it.
  private func forgetLoggedOutAccounts() {
    guard !store.isUsingVolatileStore else { return }
    let current = accountKey()
    Task {
      _ = await store.performBackground { context in
        context.batchDelete(
          "HistoryEntity",
          current.map { NSPredicate(format: "accountKey != %@", $0) } ?? NSPredicate(value: true))
      }
      debugLog("journal: forgot logged out accounts")
    }
  }

  /// 1.5 for an early skip of a song the app picked, 1 for a later one, 0.75
  /// for a song the user picked.
  static func skipWeight(origin: String?, listened: Double) -> Double {
    switch origin.flatMap(PlaybackOrigin.init(rawValue:)) {
    case .smartShuffle, .keepPlaying: return listened <= earlySkipSeconds ? 1.5 : 1.0
    default: return 0.75
    }
  }
}

extension QueueEntity {
  /// Where the queued song came from, told by the queue's name; the queue
  /// keeps no origin of its own.
  var playbackOrigin: PlaybackOrigin {
    switch contextName {
    case SongCollection.Name.smartShuffle: return .smartShuffle
    case SongCollection.Name.keepPlaying: return .keepPlaying
    case SongCollection.Name.liked: return .starred
    case SongCollection.Name.cached: return .cached
    default: return isFromPlaylist ? .playlist : .album
    }
  }
}
