//
//  PlaylistPrompts.swift
//  Ownwave
//

import SwiftUI

extension View {
  /// The window's rename field and delete confirmation for the playlist its
  /// scene names, so they outlive the menu that asked for them, and the
  /// question which kind the sidebar's new playlist is.
  func playlistPrompts() -> some View { modifier(PlaylistPrompts()) }
}

private struct PlaylistPrompts: ViewModifier {
  @EnvironmentObject private var scene: SceneModel
  @State private var name = ""
  /// The name in the confirmation's title, kept while it closes.
  @State private var deletedName = ""

  func body(content: Content) -> some View {
    let deleteTitle = "Delete “\(deletedName)”?"
    content
      .alert("New Playlist", isPresented: $scene.asksPlaylistKind) {
        NewPlaylistButtons()
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Pick the songs yourself, or let rules pick them.")
      }
      .alert("Rename Playlist", isPresented: shows(\.renaming), presenting: scene.renaming) {
        asked in
        TextField("Name", text: $name)
        Button("Cancel", role: .cancel) {}
        Button("Save") { rename(asked) }
      }
      .alert(deleteTitle, isPresented: shows(\.deleting), presenting: scene.deleting) { asked in
        Button("Delete", role: .destructive) { Task { await scene.delete(asked) } }
        Button("Cancel", role: .cancel) {}
      } message: { _ in
        Text(
          "It is removed from your server for all your devices. Its download on this "
            + "\(AppPlatform.deviceName) goes too.")
      }
      .onChange(of: scene.renaming, initial: true) { _, playlist in
        if let playlist { name = playlist.name }
      }
      .onChange(of: scene.deleting, initial: true) { _, playlist in
        if let playlist { deletedName = playlist.name }
      }
  }

  private func shows(_ asked: ReferenceWritableKeyPath<SceneModel, Playlist?>) -> Binding<Bool> {
    Binding {
      scene[keyPath: asked] != nil
    } set: {
      if !$0 { scene[keyPath: asked] = nil }
    }
  }

  /// A blank or unchanged name changes nothing.
  private func rename(_ playlist: Playlist) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, name != playlist.name else { return }
    Task { await scene.rename(playlist, to: name) }
  }
}
