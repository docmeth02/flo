//
//  PlaylistEditor+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_SCREEN=smarteditor with
  // FLO_DEBUG_SMART=newlist|songs:<id>|addsongs[:<query>] opens the editor
  // on a new playlist of picked songs, on a playlist's songs, or on a new
  // one with Add Songs pushed and the query typed. FLO_DEBUG_SMART_SEARCH=
  // <query> pushes Add Songs with that query on any of them, and
  // FLO_DEBUG_SMART_ADD=song|album[,…] then taps its first song or album,
  // one after another.
  // FLO_DEBUG_SMART_SAVE=<zz name> saves under that name: a new playlist
  // with the first three songs of "zz Chill", an edited "zz " playlist with
  // its songs reversed. Except on newlist and a bare addsongs, the keyboard
  // is put away.
  extension PlaylistEditor {
    func runDebugHooks() async {
      // Once: the sheet's root appears again when the song picker pops.
      guard !DebugPlaylistEditor.hasRun else { return }
      DebugPlaylistEditor.hasRun = true
      let env = ProcessInfo.processInfo.environment
      let kind = env["FLO_DEBUG_SMART"] ?? "newlist"
      if kind.hasPrefix("addsongs") || env["FLO_DEBUG_SMART_SEARCH"] != nil {
        path = [.addSongs]
      }
      // New and the empty Add Songs keep the keyboard their field raised.
      if kind != "newlist", kind != "addsongs" {
        try? await Task.sleep(for: .seconds(1))
        UIApplication.shared.sendAction(
          #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      }
      guard let saveAs = env["FLO_DEBUG_SMART_SAVE"], saveAs.hasPrefix("zz ") else { return }
      try? await Task.sleep(for: .seconds(2))
      if let playlist {
        guard playlist.name.hasPrefix("zz ") else {
          return debugLog("playlist editor hook: not a zz playlist")
        }
        for _ in 0..<20 where loadedIds == nil { try? await Task.sleep(for: .milliseconds(500)) }
        entries.reverse()
      } else {
        let chill = (try? await LibraryAPI.getSongsByPlaylist(id: DebugPlaylistEditor.chill)) ?? []
        entries = chill.prefix(3).map { Entry(song: $0) }
      }
      name = saveAs
      debugLog("playlist editor hook: saving \(entries.map(\.song.title))")
      do {
        try await save()
        debugLog("playlist editor hook: saved \(saveAs)")
      } catch {
        debugLog("playlist editor hook: failed to save \(saveAs): \(error)")
      }
    }
  }

  extension SongPicker {
    func runDebugHooks() async {
      let env = ProcessInfo.processInfo.environment
      let value = env["FLO_DEBUG_SMART"] ?? ""
      let typed =
        value.hasPrefix("addsongs:")
        ? String(value.dropFirst("addsongs:".count)) : env["FLO_DEBUG_SMART_SEARCH"]
      guard query.isEmpty, let typed else { return }
      query = typed
      guard let taps = env["FLO_DEBUG_SMART_ADD"] else { return }
      for _ in 0..<20 where found == nil { try? await Task.sleep(for: .milliseconds(500)) }
      for tap in taps.split(separator: ",") {
        try? await Task.sleep(for: .seconds(1.5))
        if tap == "album", let album = found?.albums.first {
          offer(album)
        } else if tap == "song", let song = found?.songs.first {
          offer([song])
        }
        debugLog("song picker hook: tapped the first \(tap)")
      }
    }
  }

  @MainActor private enum DebugPlaylistEditor {
    static var hasRun = false
    /// "zz Chill" on the test account.
    static let chill = "6S1GFtgHvRMz3b7Uq86n0i"
  }
#endif
