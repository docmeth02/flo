//
//  PlaybackService.swift
//  Ownwave
//

import CoreData
import Foundation

class PlaybackService {
  static let shared = PlaybackService()

  private let injectedContext: NSManagedObjectContext?
  // Resolved per call: the shared store may only open after this exists.
  private var context: NSManagedObjectContext {
    injectedContext ?? CoreDataManager.shared.viewContext
  }

  /// `context` is for tests; the app uses the shared view context.
  init(context: NSManagedObjectContext? = nil) {
    injectedContext = context
  }

  /// The queue in play order, empty when it cannot be read.
  func getQueue() -> [QueueEntity] {
    (try? fetchQueue()) ?? []
  }

  /// The queue in play order. `store(order:)` numbers every row it saves.
  func fetchQueue() throws -> [QueueEntity] {
    let request = QueueEntity.fetchRequest()
    request.sortDescriptors = [NSSortDescriptor(key: "position", ascending: true)]
    return try context.fetch(request)
  }

  func clearQueue() {
    store(order: [])
  }

  /// A new, unsaved queue row for `song`; `context` names the collection it
  /// came from, which the journal reads as the song's origin.
  func makeEntry(song: Song, context name: String, isFromPlaylist: Bool) -> QueueEntity {
    let entity = QueueEntity(context: context)
    entity.id = song.playbackID
    entity.albumId = song.albumId
    entity.albumName = song.albumName.isEmpty ? name : song.albumName
    entity.contextName = name
    entity.artistName = song.artist
    entity.bitRate = Int16(clamping: song.bitRate)
    entity.sampleRate = Int32(clamping: song.sampleRate)
    entity.songName = song.title
    entity.suffix = song.suffix
    entity.isFromPlaylist = isFromPlaylist
    entity.duration = song.duration
    entity.explicitStatus = song.explicitStatus.rawValue
    return entity
  }

  /// Numbers `order` as the stored queue, deletes the rows that are no longer
  /// in it and saves once. On failure every unsaved change is rolled back
  /// and false returned, so the stored queue stays as it was.
  @discardableResult
  func store(order: [QueueEntity]) -> Bool {
    let kept = Set(order.map(\.objectID))
    getQueue().filter { !kept.contains($0.objectID) }.forEach(context.delete)
    for (index, entity) in order.enumerated() where entity.position != Int32(index) {
      entity.position = Int32(index)
    }

    do {
      try context.save()
      return true
    } catch {
      context.rollback()
      RequestLog.shared.trace("queue not saved: \(error.localizedDescription)")
      return false
    }
  }

  /// Replaces the stored queue in one save, so a failure keeps the old queue.
  /// Returns the new queue, or nothing if it could not be stored.
  func addToQueue<T: Playable>(item: T) -> [QueueEntity] {
    let entries = item.songs.map {
      makeEntry(song: $0, context: item.name, isFromPlaylist: item.isPlaylist)
    }
    return store(order: entries) ? entries : []
  }
}
