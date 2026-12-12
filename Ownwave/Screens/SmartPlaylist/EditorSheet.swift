//
//  EditorSheet.swift
//  Ownwave
//

import SwiftUI

/// A playlist editor's sheet: its own stack, the title, Cancel, which asks
/// before it drops a changed draft, and Save, with a spinner while saving
/// and off while `saveHint` says why; a failed save keeps the sheet and
/// says so. A changed or saving draft cannot be swiped away.
struct EditorSheet<Route: Hashable, Form: View, Destination: View>: View {
  let editing: SceneModel.PlaylistEditing
  let title: String
  @Binding var path: [Route]
  let isChanged: Bool
  /// Why Save is off; nil when it is on.
  let saveHint: String?
  /// Sends the draft and closes the sheet.
  let save: () async throws -> Void
  @ViewBuilder var form: Form
  @ViewBuilder var destination: (Route) -> Destination

  @EnvironmentObject private var scene: SceneModel
  @Environment(\.palette) private var palette
  @State private var isSaving = false
  @State private var confirmsDiscard = false

  var body: some View {
    NavigationStack(path: $path) {
      form
        // What Save sent is the draft: it must not change under way.
        .disabled(isSaving)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .containerBackground(palette.background, for: .navigation)
        .navigationDestination(for: Route.self, destination: destination)
    }
    // A changed draft goes only through Cancel, which asks first.
    .interactiveDismissDisabled(isChanged || isSaving)
    .toastOverlay(scene.toast, bottom: 16)
  }

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    ToolbarItem(placement: .cancellationAction) {
      Button("Cancel") {
        if isChanged { confirmsDiscard = true } else { scene.closeEditor(editing) }
      }
      .disabled(isSaving)
      .confirmationDialog("Discard your changes?", isPresented: $confirmsDiscard) {
        Button("Discard Changes", role: .destructive) { scene.closeEditor(editing) }
        Button("Keep Editing", role: .cancel) {}
      }
    }
    ToolbarItem(placement: .confirmationAction) {
      if isSaving {
        ProgressView()
      } else {
        Button("Save") { Task { await saving() } }.disabled(saveHint != nil)
      }
    }
  }

  private func saving() async {
    guard !isSaving else { return }
    isSaving = true
    defer { isSaving = false }
    do {
      try await save()
    } catch {
      scene.showFailure("Could not save the playlist", for: error)
    }
  }
}

/// The line under an editor's form that says why Save is off.
struct SaveHint: View {
  let text: String

  /// Both editors save only a named playlist.
  static let needsName = "Name the playlist to save."

  @Environment(\.palette) private var palette

  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.footnote)
      .foregroundStyle(palette.secondary)
      .frame(maxWidth: .infinity)
  }
}

extension SceneModel {
  /// Closes an editor's sheet unless something else replaced it meanwhile;
  /// false when it did.
  @discardableResult
  func closeEditor(_ editing: PlaylistEditing) -> Bool {
    guard self.editing?.id == editing.id else { return false }
    self.editing = nil
    return true
  }

  /// Closes Add to Playlist's sheet unless something else replaced it
  /// meanwhile.
  func closeAddition(_ addition: PlaylistAddition) {
    if adding?.id == addition.id { adding = nil }
  }
}

extension String {
  /// A typed name or query without the spaces and line breaks around it.
  var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
