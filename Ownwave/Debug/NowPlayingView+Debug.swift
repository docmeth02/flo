//
//  NowPlayingView+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_UPNEXT=1 shows the queue shortly
  // after Now Playing opens, for screenshots: the pager turns to Up Next, the
  // panel under the player opens. FLO_DEBUG_PLAYER_SIZE=<width>x<height> lays
  // Now Playing out at that size, scaled to fit, with an iPad's status bar
  // and home indicator, so the landscape arrangement can be shot on a
  // portrait simulator: the window canvas hook does not reach a full-screen
  // cover. FLO_DEBUG_SHOWN_RATING=<0-5> draws the stars and their label at
  // that rating whatever the song's is, for screenshots of each label
  // without rating anything on the account.
  extension NowPlayingView {
    static let debugShownRating = ProcessInfo.processInfo.environment["FLO_DEBUG_SHOWN_RATING"]
      .flatMap(Int.init)
      .map { min(max($0, 0), 5) }

    func runDebugUpNext(_ show: () -> Void) async {
      guard ProcessInfo.processInfo.environment["FLO_DEBUG_UPNEXT"] == "1" else { return }
      try? await Task.sleep(for: .seconds(2))
      show()
      debugLog("up next hook")
    }
  }

  // FLO_DEBUG_UPNEXT_ACTION=clear runs Up Next's Clear, and
  // next|remove|album|artist:<index> the row menu's Play Next, Remove from Up
  // Next, Go to Album or Go to Artist on the row at that index of the play
  // order, as their buttons do, four seconds after the list first shows. The
  // play order and the stored order are logged before and after.
  extension UpNextList {
    static func runDebugAction(
      app: AppModel, scene: SceneModel, openRoute: EnvironmentAction<Route>
    ) async {
      guard let value = ProcessInfo.processInfo.environment["FLO_DEBUG_UPNEXT_ACTION"],
        !DebugUpNextAction.hasRun
      else { return }
      DebugUpNextAction.hasRun = true
      try? await Task.sleep(for: .seconds(4))
      let player = app.player
      player.logQueue("before \(value)")
      let action = value.prefix { $0 != ":" }
      let index = value.split(separator: ":").dropFirst().first.flatMap { Int($0) }
      let target = index.flatMap { player.queue.indices.contains($0) ? player.queue[$0] : nil }
        .map(MenuTarget.queued)
      let actions = MenuActions(player: player, pins: .shared, stars: .shared)
      switch (action, target) {
      case ("clear", _): scene.clearUpNext(of: player)
      case ("next", let target?):
        let text = await actions.perform(.playNext, on: target)
        debugLog("up next action hook: says \(text ?? "nothing")")
        if let text { scene.show(text) }
      case ("remove", let target?):
        let removed = actions.removeFromQueue(target)
        debugLog("up next action hook: removed \(removed?.song.title ?? "nothing")")
        scene.showUndo(of: removed.map { [$0] } ?? [], in: player, "Removed from Up Next")
      case ("album", .song(let song, _, _, _)?):
        let album = await app.albums.album(
          id: song.albumId, name: song.albumName, artist: song.artist)
        debugLog("up next action hook: opens album \(album.name)")
        openRoute(.album(album))
      case ("artist", let target?):
        let artist = await target.artistToOpen()
        debugLog("up next action hook: opens artist \(artist?.name ?? "none")")
        if let artist { openRoute(.artist(artist)) }
      default: debugLog("up next action hook: nothing for \(value)")
      }
      player.logQueue("after \(value)")
    }
  }

  /// Once per launch: the list is built again when the arrangement changes.
  @MainActor private enum DebugUpNextAction {
    static var hasRun = false
  }

  extension View {
    func debugPlayerSize() -> some View {
      debugScaled(sizeIn: "FLO_DEBUG_PLAYER_SIZE") {
        $0
          .safeAreaPadding(.top, 24)
          .safeAreaPadding(.bottom, 20)
          .frame(width: $1.width, height: $1.height)
          .clipped()
      }
    }
  }
#endif
