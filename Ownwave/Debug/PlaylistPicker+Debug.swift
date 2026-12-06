//
//  PlaylistPicker+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_SCREEN=smarteditor with
  // FLO_DEBUG_SMART=picker|picker-song|picker-new|picker-nowplaying opens
  // Add to Playlist: for the sample album, for the sample song, with the
  // name prompt, or over Now Playing for the queue (with
  // FLO_DEBUG_PLAY_SOMETHING=1). picker:<playlistId> and
  // picker-song:<playlistId> pick that playlist a second later, so the
  // duplicate question or the add shows.
  // FLO_DEBUG_PLAYLIST_ADD=<playlistId>:<songId>[,…] adds those songs from
  // the cached library to a playlist named "zz …", without the picker.
  private enum DebugPicker {
    static let albumId = "7fXbF1TPBdT3prOT6yWu0z"
    static let songId = "1ZIukiS7QIovNdSUoe2XuZ"

    static var value: String { ProcessInfo.processInfo.environment["FLO_DEBUG_SMART"] ?? "" }

    /// What the picker opens on, and the playlist it then picks.
    static var parts: (kind: String, playlistId: String?) {
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      return (parts.first ?? "", parts.count == 2 ? parts[1] : nil)
    }

    static func cachedSongs(_ ids: [String]) async -> [Song] {
      let library = await SmartPlaybackService.shared.loadCachedLibrary().songs
      return ids.compactMap { id in library.first { $0.playbackID == id } }
    }
  }

  @MainActor private enum DebugPickerRuns {
    static var pickerHooks = false
    static var add = false
  }

  extension AppTabs {
    func runDebugPicker() async {
      let value = DebugPicker.value
      switch DebugPicker.parts.kind {
      case "picker-song":
        guard let song = await DebugPicker.cachedSongs([DebugPicker.songId]).first else {
          return debugLog("picker hook: sample song not cached")
        }
        scene.addToPlaylist(SceneModel.PlaylistAddition(song: song))
      case "picker-nowplaying":
        for _ in 0..<30 where app.player.nowPlaying == nil {
          try? await Task.sleep(for: .seconds(0.5))
        }
        scene.showNowPlaying()
        try? await Task.sleep(for: .seconds(1.5))
        scene.addQueueToPlaylist()
      default:
        let listed: [Album] = await albums.loadedOrCached(albums.albums, .albums)
        guard let album = listed.first(where: { $0.id == DebugPicker.albumId }) else {
          return debugLog("picker hook: sample album not listed")
        }
        scene.addToPlaylist(SceneModel.PlaylistAddition(album: album))
      }
      debugLog("picker hook: \(value)")
    }

    func runDebugPlaylistAdd() async {
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_PLAYLIST_ADD"],
        !DebugPickerRuns.add
      else { return }
      DebugPickerRuns.add = true
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      await albums.refresh(.playlists)
      guard parts.count == 2,
        let playlist = albums.playlists.first(where: { $0.id == parts[0] }),
        playlist.name.hasPrefix("zz ")
      else { return debugLog("playlist add hook: no zz playlist \(value)") }
      let ids = parts[1].split(separator: ",").map(String.init)
      let songs = await DebugPicker.cachedSongs(ids)
      guard songs.count == ids.count else {
        return debugLog("playlist add hook: \(ids.count - songs.count) songs not cached")
      }
      do {
        try await albums.add(songs, to: playlist)
        debugLog("playlist add hook: added \(songs.count) to \(playlist.name)")
      } catch {
        debugLog("playlist add hook: failed \(error)")
      }
    }
  }

  extension PlaylistPicker {
    func runDebugHooks() async {
      // Once: a sheet presented again would ask again.
      guard !DebugPickerRuns.pickerHooks else { return }
      DebugPickerRuns.pickerHooks = true
      let (kind, id) = DebugPicker.parts
      try? await Task.sleep(for: .seconds(1))
      if kind == "picker-new" {
        asksName = true
      } else if let id {
        guard let playlist = AppModel.shared.albums.playlists.first(where: { $0.id == id }) else {
          return debugLog("picker hook: no playlist \(id)")
        }
        pick(playlist)
      }
    }
  }
#endif
