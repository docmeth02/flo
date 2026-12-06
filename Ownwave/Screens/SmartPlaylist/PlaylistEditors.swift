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
    if let draft = SmartPlaylistEditor.Draft(editing) {
      SmartPlaylistEditor(draft, editing: editing, opened: opened)
    }
  }
}
