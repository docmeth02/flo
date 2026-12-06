//
//  CoverArtCacheManager.swift
//  Ownwave
//

import Foundation

class CoverArtCacheManager {
  static let shared = CoverArtCacheManager()

  private let fileManager = FileManager.default
  private let cacheDirectory = URL.cacheDirectory(named: "CoverArtCache")
  private var downloads: [String: Task<String?, Never>] = [:]
  // Bumped by `clearCache()`; a download started before it is not kept.
  private var generation = 0
  private let syncQueue = DispatchQueue(label: "flo.coverartcache")

  private init() {}

  func cachedFilePath(albumId: String) -> String? {
    let file = fileURL(albumId: albumId)
    guard fileManager.fileExists(atPath: file.path) else { return nil }
    return file.path
  }

  /// Local path of the album's cover, downloading it first when needed; nil
  /// when that failed. Concurrent callers for the same album share one
  /// download. `artId` names another cover kept under `albumId`, such as a
  /// playlist's "pl-" mosaic.
  func coverPath(albumId: String, artId: String? = nil) async -> String? {
    guard !albumId.isEmpty else { return nil }
    if let cached = cachedFilePath(albumId: albumId) { return cached }
    // While the server is known to be away a download could only time out,
    // holding a connection the probe and the outbox need; before the first
    // verdict the server counts as reachable.
    guard await MainActor.run(body: { ConnectivityMonitor.shared.canReachServer }) else {
      return nil
    }

    let download = syncQueue.sync { () -> Task<String?, Never>? in
      if cachedFilePath(albumId: albumId) != nil { return nil }
      if let running = downloads[albumId] { return running }
      let task = Task { [generation] in
        await self.download(
          albumId: albumId, artId: artId ?? Album.coverArtId(for: albumId), generation: generation)
      }
      downloads[albumId] = task
      return task
    }
    guard let download else { return cachedFilePath(albumId: albumId) }
    return await download.value
  }

  private func download(albumId: String, artId: String, generation: Int) async -> String? {
    let params: [String: Any] = ["id": artId, "size": AppPlatform.coverArtSize]
    if let tempFile = try? await APIManager.shared.subsonicDownload(
      endpoint: API.SubsonicEndpoint.coverArt, parameters: params)
    {
      // On the queue a logout's clear runs on, so a download it outlived
      // never moves the previous account's cover in.
      syncQueue.sync {
        guard generation == self.generation else {
          try? FileManager.default.removeItem(at: tempFile)
          return
        }
        _ = try? LocalFileManager.shared.moveFile(
          source: tempFile, target: fileURL(albumId: albumId))
      }
    }
    // A logout cancelled it, and a newer download may hold its place.
    if !Task.isCancelled { syncQueue.sync { downloads[albumId] = nil } }
    return cachedFilePath(albumId: albumId)
  }

  /// Drops the cached cover kept under `albumId`, as when a playlist's
  /// songs changed and its mosaic with them; the next ask fetches it.
  func forget(albumId: String) {
    syncQueue.sync {
      downloads.removeValue(forKey: albumId)?.cancel()
      try? fileManager.removeItem(at: fileURL(albumId: albumId))
    }
  }

  func clearCache() {
    syncQueue.sync {
      generation += 1
      downloads.values.forEach { $0.cancel() }
      downloads.removeAll()
      try? fileManager.removeItem(at: cacheDirectory)
      try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
  }

  private func fileURL(albumId: String) -> URL {
    cacheDirectory.appendingPathComponent("\(albumId).img")
  }
}
