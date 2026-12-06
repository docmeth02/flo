//
//  PlaylistSync+Debug.swift
//  Ownwave
//

#if DEBUG
  import Foundation

  extension PlaylistSync {
    // Simulator verification only. FLO_DEBUG_SMART_SYNC=download:<playlistId>
    // downloads the playlist as its Download does, update:<playlistId> brings
    // its download to the server's list as its Update does, daily runs the
    // daily check now whatever its last run and its setting, and state only
    // logs. Each logs its outcome and, every 10 s for a minute, the songs of
    // every downloaded playlist the server lists.
    func runDebugActions() {
      guard let action = ProcessInfo.processInfo.environment["FLO_DEBUG_SMART_SYNC"] else { return }
      let parts = action.split(separator: ":", maxSplits: 1).map(String.init)
      Task {
        try? await Task.sleep(for: .seconds(5))
        guard let playlists = try? await LibraryAPI.getPlaylists() else {
          return debugLog("smart sync: the server's playlists could not be read")
        }
        let named = parts.count > 1 ? playlists.first { $0.id == parts[1] } : nil
        switch (parts.first, named) {
        case ("download", let playlist?):
          let outcome = await CollectionDownload.start(playlist)
          debugLog("smart sync: download \(playlist.name): \(outcome)")
        case ("update", let playlist?):
          let outcome = await update(playlist)
          debugLog("smart sync: update \(playlist.name): \(outcome)")
        case ("daily", _):
          if let account = AuthService.shared.accountKey { await check(account) }
          debugLog("smart sync: daily check ran")
        default: break
        }
        for _ in 0..<7 {
          for playlist in playlists where DownloadStore.hasRecord(collectionId: playlist.id) {
            let here = DownloadStore.storedMediaFileIds(collectionId: playlist.id)
            debugLog(
              "smart sync: \(playlist.name) holds \(here.count) songs, pending=\(isPending(playlist.id)) "
                + "status=\(DownloadSession.shared.status(collectionId: playlist.id)) "
                + "ids=\(here.sorted().map { $0.prefix(6) }.joined(separator: ","))")
          }
          try? await Task.sleep(for: .seconds(10))
        }
      }
    }
  }
#endif
