//
//  PlayerViewModel+QueueEditing.swift
//  Ownwave
//

import Foundation

/// A queue row taken out by the user, kept as values so Undo can put it back
/// after its entity is gone.
struct RemovedQueueEntry {
  let song: Song
  let context: String
  let isFromPlaylist: Bool
  /// Index in the play order the row had.
  let index: Int
  /// Index in the stored order the row had; differs from `index` while shuffling.
  let storedIndex: Int
  /// The queue the row was in, by the player's count of new queues: Undo
  /// puts it back into that queue only.
  let queue: Int
}

/// The play order and the stored order of the queue, and the edits the user
/// makes to them. Every edit changes the play order and, while shuffling, the
/// stored order the same way; unshuffled, the stored order is the play order
/// and `stored` is left alone. Rows are matched by identity, and the current
/// row is never removed or moved.
struct QueueOrders<Row: AnyObject> {
  private(set) var played: [Row]
  private(set) var stored: [Row]
  /// Where the current row is in the play order.
  private(set) var currentIndex: Int
  let isShuffling: Bool
  private let current: Row

  /// `currentIndex` must be a valid index of `played`.
  init(played: [Row], stored: [Row], currentIndex: Int, isShuffling: Bool) {
    self.played = played
    self.stored = stored
    self.currentIndex = currentIndex
    self.isShuffling = isShuffling
    current = played[currentIndex]
  }

  /// The order that is saved: the stored order while shuffling.
  var toStore: [Row] { isShuffling ? stored : played }

  /// Play Next.
  mutating func insertAfterCurrent(_ rows: [Row]) {
    let current = current
    edit { Self.insert(rows, after: current, in: &$0) }
  }

  /// Add to Queue.
  mutating func append(_ rows: [Row]) {
    edit { $0.append(contentsOf: rows) }
  }

  mutating func remove(_ rows: [Row]) {
    let removed = Set(rows.map(ObjectIdentifier.init))
    edit { $0.removeAll { removed.contains(ObjectIdentifier($0)) } }
  }

  mutating func moveNext(_ row: Row) {
    let current = current
    edit { order in
      order.removeAll { $0 === row }
      Self.insert([row], after: current, in: &order)
    }
  }

  /// Up Next's drag: puts `row` at `index` of the play order, never at or
  /// before the current row, and in the stored order right after the row it
  /// now follows.
  mutating func move(_ row: Row, to index: Int) {
    guard row !== current, let from = played.firstIndex(where: { $0 === row }) else { return }
    played.remove(at: from)
    let target = min(max(index, currentIndex + 1), played.count)
    played.insert(row, at: target)
    if isShuffling {
      let anchor = played[target - 1]
      stored.removeAll { $0 === row }
      Self.insert([row], after: anchor, in: &stored)
    }
    updateCurrentIndex()
  }

  /// Undo of a removal: puts each row back at its `index` in the play
  /// order, but never before the current row, where it would not play
  /// again, and at its `storedIndex` in the stored order; at the end where
  /// the order got shorter. Rows taken out together go back in the order of
  /// their places, so each lands where it was, and those whose places are
  /// gone follow one another as they did.
  mutating func reinsert(_ rows: [(row: Row, index: Int, storedIndex: Int)]) {
    var next = currentIndex + 1
    for entry in rows.sorted(by: { $0.index < $1.index }) {
      let index = min(max(entry.index, next), played.count)
      played.insert(entry.row, at: index)
      next = index + 1
    }
    if isShuffling {
      for entry in rows.sorted(by: { $0.storedIndex < $1.storedIndex }) {
        stored.insert(entry.row, at: min(entry.storedIndex, stored.count))
      }
    }
    updateCurrentIndex()
  }

  private mutating func edit(_ change: (inout [Row]) -> Void) {
    change(&played)
    if isShuffling { change(&stored) }
    updateCurrentIndex()
  }

  private mutating func updateCurrentIndex() {
    currentIndex = played.firstIndex { $0 === current } ?? currentIndex
  }

  private static func insert(_ rows: [Row], after current: Row, in order: inout [Row]) {
    order.insert(contentsOf: rows, at: (order.firstIndex { $0 === current } ?? order.count - 1) + 1)
  }
}

/// Play Next, Add to Queue, remove, Clear and Undo. Every edit goes through
/// `QueueOrders` on the play order (`queue`) and the stored order
/// (`unshuffledQueue`), saves in one go and publishes both only when that
/// worked.
extension PlayerViewModel {
  /// Puts `songs` right after the current song. Starts them instead when
  /// nothing plays or a live radio does. Returns whether the queue changed.
  @discardableResult
  func playNext(_ songs: [Song], context: String, isFromPlaylist: Bool = false) -> Bool {
    enqueue(songs, context: context, isFromPlaylist: isFromPlaylist) { $0.insertAfterCurrent($1) }
  }

  /// Puts `songs` at the end of the queue. Starts them instead when nothing
  /// plays or a live radio does. Returns whether the queue changed.
  @discardableResult
  func appendToQueue(_ songs: [Song], context: String, isFromPlaylist: Bool = false) -> Bool {
    enqueue(songs, context: context, isFromPlaylist: isFromPlaylist) { $0.append($1) }
  }

  /// Takes the row at `index` (play order) out of the queue. Nil for the
  /// current song, an index out of range, or a failed save.
  func removeFromQueue(at index: Int) -> RemovedQueueEntry? {
    guard isEditable, queue.indices.contains(index), index != activeQueueIdx else { return nil }
    return remove(at: [index]).first
  }

  /// Clear in Up Next: takes every row after the current song out of the
  /// queue. The song and the rows played before it stay, so Previous still
  /// works, and at the song's end the queue has run out like any other.
  /// Empty for a station, with nothing up next and for a failed save.
  func clearUpNext() -> [RemovedQueueEntry] {
    guard isEditable else { return [] }
    return remove(at: Array(activeQueueIdx + 1..<queue.count))
  }

  /// Takes the rows at `indices` (play order, none of them the current
  /// song's) out in one save; empty when that failed.
  private func remove(at indices: [Int]) -> [RemovedQueueEntry] {
    guard !indices.isEmpty else { return [] }
    let rows = indices.map { queue[$0] }
    // Read before the save deletes the entities.
    let removed = zip(indices, rows).map { index, entity in
      RemovedQueueEntry(
        song: Song(from: entity), context: entity.contextName ?? "",
        isFromPlaylist: entity.isFromPlaylist, index: index,
        storedIndex: unshuffledQueue.firstIndex { $0 === entity } ?? index,
        queue: queueReplacements)
    }
    return editQueue { $0.remove(rows) } ? removed : []
  }

  /// Puts removed rows back where they were, or at the end where the queue
  /// changed so much that their places are gone. Only into the queue they
  /// were taken from: once another was started they stay out. Rows taken
  /// from a shuffled order that shuffle has left since go by their places
  /// in the stored order, which plays now.
  @discardableResult
  func undoRemove(_ entries: [RemovedQueueEntry]) -> Bool {
    guard isEditable, !entries.isEmpty,
      entries.allSatisfy({ $0.queue == queueReplacements })
    else { return false }
    let store = environment.queueStore()
    let rows = entries.map { entry in
      (
        row: store.makeEntry(
          song: entry.song, context: entry.context, isFromPlaylist: entry.isFromPlaylist),
        index: isShuffling ? entry.index : entry.storedIndex, storedIndex: entry.storedIndex
      )
    }
    return editQueue { $0.reinsert(rows) }
  }

  /// Moves the row at `index` (play order) right after the current song.
  @discardableResult
  func moveToNext(at index: Int) -> Bool {
    guard isEditable, queue.indices.contains(index), index != activeQueueIdx else { return false }
    let entity = queue[index]
    return editQueue { $0.moveNext(entity) }
  }

  /// Moves the row at `from` (play order) to `to`, both after the current
  /// song, as Up Next's drag handles do.
  @discardableResult
  func moveInQueue(from: Int, to: Int) -> Bool {
    guard isEditable, queue.indices.contains(from), from > activeQueueIdx,
      to > activeQueueIdx, to < queue.count, from != to
    else { return false }
    let entity = queue[from]
    return editQueue { $0.move(entity, to: to) }
  }

  // A live radio's queue is the station alone.
  private var isEditable: Bool { nowPlaying != nil && !isLiveRadio }

  /// Songs queued after the queue ran out play right away, rather than after
  /// the ended song plays again. Always true: the queue did change.
  private func playOnIfEnded() -> Bool {
    if isFinished { nextSong() }
    return true
  }

  /// Adds `songs` to the queue by `edit`, or starts them when the queue is
  /// not editable.
  private func enqueue(
    _ songs: [Song], context: String, isFromPlaylist: Bool,
    edit: (inout QueueOrders<QueueEntity>, [QueueEntity]) -> Void
  ) -> Bool {
    guard !songs.isEmpty else { return false }
    guard isEditable else {
      let item = SongCollection(
        id: context, name: context, songs: songs, isPlaylist: isFromPlaylist)
      return playItem(item: item)
    }
    let entries = songs.map {
      environment.queueStore().makeEntry(song: $0, context: context, isFromPlaylist: isFromPlaylist)
    }
    return editQueue { edit(&$0, entries) } && playOnIfEnded()
  }

  /// Applies `edit` to copies of both orders, stores the order that is saved
  /// and only then publishes both. A failed save rolls back and leaves
  /// everything as it was.
  private func editQueue(_ edit: (inout QueueOrders<QueueEntity>) -> Void) -> Bool {
    var orders = QueueOrders(
      played: queue, stored: unshuffledQueue, currentIndex: activeQueueIdx,
      isShuffling: isShuffling)
    edit(&orders)
    guard environment.queueStore().store(order: orders.toStore) else { return false }

    unshuffledQueue = orders.stored
    queue = orders.played
    activeQueueIdx = orders.currentIndex
    persistActiveIndex()
    persistShuffleOrder()
    precacheUpcoming()
    queueEvents.send(.changed)
    return true
  }
}
