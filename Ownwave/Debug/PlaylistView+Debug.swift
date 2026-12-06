//
//  PlaylistView+Debug.swift
//  Ownwave
//

#if DEBUG
  import Foundation

  extension PlaylistView {
    /// FLO_DEBUG_SMART_DRIFT=<new>:<gone>: the download as if it lacked the
    /// first <new> songs listed and held <gone> songs that left.
    static func debugDownload(of songs: [Song]) -> Set<String>? {
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_SMART_DRIFT"] else {
        return nil
      }
      let counts = value.split(separator: ":").compactMap { Int($0) }
      guard counts.count == 2 else { return nil }
      return Set(songs.dropFirst(counts[0]).map(\.mediaFileId))
        .union((0..<counts[1]).map { "gone-\($0)" })
    }

    private static var hasRunAction = false

    /// FLO_DEBUG_SMART_ACTION=download|update: taps Download or Update once,
    /// when the songs of the first playlist screen are loaded.
    @MainActor static func runDebugAction(scene: SceneModel, playlist: Playlist) {
      guard !hasRunAction else { return }
      hasRunAction = true
      switch ProcessInfo.processInfo.environment["FLO_DEBUG_SMART_ACTION"] {
      case "download": scene.download(playlist)
      case "update": Task { await scene.update(playlist) }
      default: break
      }
    }
  }
#endif
