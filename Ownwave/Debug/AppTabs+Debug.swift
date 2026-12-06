//
//  AppTabs+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_SCREEN=home|library|taste|search|
  // settings|server|watch|watchalbums|recent|album|artist|topsongs|playlist|
  // nowplaying|smarteditor opens that screen once the library answered
  // (album, artist, an artist's top songs and playlist: the first of each, or
  // the one named by FLO_DEBUG_SCREEN_ID), for screenshots; =toast shows a
  // long toast with Undo. smarteditor with FLO_DEBUG_SMART=picker… opens Add
  // to Playlist instead (PlaylistPicker+Debug.swift).
  extension AppTabs {
    // FLO_DEBUG_INTENT=1 runs the Play Something intent three seconds after
    // launch, FLO_DEBUG_INTENT=artist:<name> the Play Artist intent for the
    // artist Siri would resolve that name to; both log what Siri would get.
    func runDebugIntent() async {
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_INTENT"] else { return }
      try? await Task.sleep(for: .seconds(3))
      do {
        if value.hasPrefix("artist:") {
          let name = String(value.dropFirst("artist:".count))
          guard let artist = try await ArtistAppEntity.defaultQuery.entities(matching: name).first
          else { return debugLog("intent hook: no cached artist matches \(name)") }
          let intent = PlayArtistIntent()
          intent.artist = artist
          _ = try await intent.perform()
        } else {
          _ = try await PlaySomethingIntent().perform()
        }
        debugLog(
          "intent hook: played \(AppModel.shared.player.nowPlaying?.songName ?? "-"), "
            + "now playing shown \(scene.isNowPlayingPresented)")
      } catch let failure as PlayFailure {
        debugLog("intent hook: says \(String(localized: failure.localizedStringResource))")
      } catch {
        debugLog("intent hook: failed \(error)")
      }
    }

    // FLO_DEBUG_MENU_ACTION=album|artist|boost|avoid runs that item menu row
    // on the song playing (with FLO_DEBUG_PLAY_SOMETHING) or else the first
    // cached song, six seconds after launch, and logs the toast or the push.
    func runDebugMenuAction() async {
      // Once per launch: a sign-in again rebuilds the tabs and would toggle a
      // rating back.
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_MENU_ACTION"],
        !DebugMenuAction.hasRun
      else { return }
      DebugMenuAction.hasRun = true
      try? await Task.sleep(for: .seconds(6))
      let library = await SmartPlaybackService.shared.loadCachedLibrary().songs
      let playing = app.player.nowPlayingId.flatMap { id in
        library.first { $0.playbackID == id }
      }
      guard let song = playing ?? library.first else {
        return debugLog("menu action hook: no song")
      }
      let target = MenuTarget.song(song, context: "", isFromPlaylist: false)
      let actions = MenuActions(player: app.player, pins: PinStore.shared, stars: StarStore.shared)
      switch value {
      case "album":
        let album = await albums.album(
          id: song.albumId, name: song.albumName, artist: song.artist)
        debugLog("menu action hook: opens album \(album.name)")
        push(.album(album))
      case "artist":
        let artist = await target.artistToOpen()
        debugLog("menu action hook: opens artist \(artist?.name ?? "none")")
        if let artist { push(.artist(artist)) }
      case "boost", "avoid":
        let action: MenuActions.Action = value == "boost" ? .boost : .avoid
        debugLog("menu action hook: \(actions.ratingTitle(action, on: target)) \(song.title)")
        let toast = await actions.perform(action, on: target)
        debugLog("menu action hook: says \(toast ?? "nothing")")
        if let toast { scene.show(toast) }
      default: break
      }
    }

    // FLO_DEBUG_LIBRARY=albums|artists|playlists|radios|liked|downloads opens
    // that list with FLO_DEBUG_SCREEN=library: the chip, or in a regular width
    // window its sidebar tab, which FLO_DEBUG_SCREEN=playlist selects there
    // too; FLO_DEBUG_LIBRARY_SWITCH=<list> then switches to another as that
    // list's chip does there. Settings opens as the gear opens it.
    func runDebugScreen() async {
      let env = ProcessInfo.processInfo.environment
      guard let screen = env["FLO_DEBUG_SCREEN"] else { return }
      let id = env["FLO_DEBUG_SCREEN_ID"]
      // A size class change meanwhile starts the hook over.
      guard (try? await Task.sleep(for: .seconds(2))) != nil else { return }
      func pick<T: Identifiable>(_ items: [T]) -> T? where T.ID == String {
        id.flatMap { id in items.first { $0.id == id } } ?? items.first
      }
      func pushOnHome(_ route: Route) { paths[.home, default: []].append(route) }
      switch screen {
      case "library":
        openLibrary(env["FLO_DEBUG_LIBRARY"].flatMap(LibraryChip.init) ?? libraryChip)
        if isRegular, let next = env["FLO_DEBUG_LIBRARY_SWITCH"].flatMap(LibraryChip.init) {
          try? await Task.sleep(for: .seconds(2))
          select(.section(next))
        }
      case "taste": tab = .taste
      case "search": tab = .search
      case "settings": openSettings()
      case "server": pushOnHome(.server(version: nil, username: ServerAccount.username))
      case "recent": pushOnHome(.recent)
      case "watchalbums": pushOnHome(.watchAlbums)
      case "watch":
        // FLO_DEBUG_WATCH=demo takes its albums from the list a second later.
        albums.albums = await albums.loadedOrCached(albums.albums, .albums)
        pushOnHome(.watch)
      case "album":
        let listed: [Album] = (try? await LibraryAPI.getAlbum()) ?? []
        if let album = pick(listed) { pushOnHome(.album(album)) }
      case "artist", "topsongs":
        let artists: [Artist] = (try? await LibraryAPI.getArtists()) ?? []
        if let artist = pick(artists) {
          pushOnHome(screen == "artist" ? .artist(artist) : .topSongs(artist))
        }
      case "playlist":
        let playlists: [Playlist] = (try? await LibraryAPI.getPlaylists()) ?? []
        guard let playlist = pick(playlists) else { break }
        if isRegular, albums.playlists.contains(where: { $0.id == playlist.id }) {
          tab = .playlist(playlist.id)
        } else {
          pushOnHome(.playlist(playlist))
        }
      case "nowplaying": scene.showNowPlaying()
      case "smarteditor":
        if env["FLO_DEBUG_SMART", default: ""].hasPrefix("picker") {
          await runDebugPicker()
        } else {
          await runDebugSmartEditor()
        }
      case "toast":
        scene.show(
          "Skip undone on this \(AppPlatform.deviceName) · Rondo of Nightmare (Live at Wembley)"
        ) {}
      default: break
      }
      debugLog("screen hook: \(screen)")
    }
  }

  @MainActor private enum DebugMenuAction {
    static var hasRun = false
  }
#endif
