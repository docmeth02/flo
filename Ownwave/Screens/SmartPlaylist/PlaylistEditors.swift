//
//  PlaylistEditors.swift
//  Ownwave
//

import SwiftUI

/// The editor a window's sheet shows for what is edited there: a playlist's
/// rules or its picked songs.
struct PlaylistEditors: View {
  let editing: SceneModel.PlaylistEditing
  /// Shows a playlist just created.
  let opened: (Playlist) -> Void

  var body: some View {
    switch editing {
    case .newSmart, .rules:
      if let draft = SmartPlaylistEditor.Draft(editing) {
        SmartPlaylistEditor(draft, editing: editing, opened: opened)
      }
    case .newList:
      PlaylistEditor(nil, editing: editing, opened: opened)
    case .songs(let playlist, let adding):
      PlaylistEditor(playlist, editing: editing, opensSearch: adding, opened: opened)
    }
  }
}
