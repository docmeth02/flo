//
//  SmartPlaylistEditor+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only. FLO_DEBUG_SCREEN=smarteditor with
  // FLO_DEBUG_SMART=new|artist|nested|fields|value|edit:<id>|rename:<id>|
  // delete:<id> opens the editor on a new playlist (artist: with one album
  // artist rule; nested: a three-layer draft; fields and value: that draft
  // with the field or value picker pushed), on a playlist's rules, or the
  // rename or delete prompt. FLO_DEBUG_SMART_SAVE=<name> saves a new draft
  // under that name two seconds after the sheet opened. Except on new, the
  // keyboard the name field raised is put away. The playlist editor's own
  // values (newlist, songs:<id>, addsongs) are described in
  // PlaylistEditor+Debug.swift.
  extension AppTabs {
    func runDebugSmartEditor() async {
      let value = ProcessInfo.processInfo.environment["FLO_DEBUG_SMART"] ?? "new"
      let parts = value.split(separator: ":", maxSplits: 1).map(String.init)
      switch parts[0] {
      case "artist":
        scene.newSmartPlaylist(startingWith: SmartRules.Rule(.albumArtist, .is, .text("BABYMETAL")))
      case "newlist", "addsongs":
        scene.newPlaylist()
      case "edit", "songs", "rename", "delete":
        await albums.refresh(.playlists)
        guard parts.count == 2, let playlist = albums.playlists.first(where: { $0.id == parts[1] })
        else { return debugLog("smart editor hook: no playlist \(value)") }
        switch parts[0] {
        case "edit": scene.editRules(of: playlist)
        case "songs": scene.editSongs(of: playlist)
        case "rename": scene.renaming = playlist
        default: scene.deleting = playlist
        }
      default:
        scene.newSmartPlaylist()
      }
      debugLog("smart editor hook: \(value)")
    }
  }

  extension SmartPlaylistEditor {
    func runDebugHooks() async {
      // Once: the sheet's root appears again when a picker pops.
      guard !DebugSmartEditor.hasRun, editing.id == "new" else { return }
      DebugSmartEditor.hasRun = true
      let env = ProcessInfo.processInfo.environment
      let kind = env["FLO_DEBUG_SMART"] ?? "new"
      if ["nested", "fields", "value"].contains(kind) {
        tree = DebugSmartEditor.nested
        let first = tree.match.nodes.first?.id
        if let first, kind == "fields" { path = [.field(first)] }
        if let first, kind == "value" { path = [.value(first)] }
      }
      if kind != "new" {
        // The rules in view rather than the keyboard the name field raised.
        try? await Task.sleep(for: .seconds(1))
        UIApplication.shared.sendAction(
          #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
      }
      guard let saveAs = env["FLO_DEBUG_SMART_SAVE"], saveAs.hasPrefix("zz ") else { return }
      try? await Task.sleep(for: .seconds(2))
      name = saveAs
      do {
        try await save()
        debugLog("smart editor hook: saved \(saveAs)")
      } catch {
        debugLog("smart editor hook: failed to save \(saveAs): \(error)")
      }
    }
  }

  @MainActor private enum DebugSmartEditor {
    static var hasRun = false

    /// The design's three layers, with a long value in the innermost.
    static var nested: SmartRules.Tree {
      typealias Rule = SmartRules.Rule
      let innermost = SmartRules.Group(
        matchesAll: true,
        [
          .rule(Rule(.playCount, .is, .number(0))),
          .rule(Rule(.dateAdded, .inTheLast, .number(365))),
          .rule(Rule(.album, .notContains, .text("Live at Wembley Arena (Deluxe Edition)"))),
        ])
      let middle = SmartRules.Group(
        matchesAll: false,
        [.rule(Rule(.lastPlayed, .notInTheLast, .number(30))), .group(innermost)])
      return SmartRules.Tree(
        match: SmartRules.Group(
          matchesAll: true,
          [
            .rule(Rule(.albumArtist, .is, .text("BABYMETAL"))),
            .rule(Rule(.rating, .atLeast, .number(4))),
            .group(middle),
          ]),
        order: .random, limit: 25)
    }
  }
#endif
