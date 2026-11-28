//
//  ItemMenu.swift
//  Ownwave
//

import SwiftUI

/// The shared item menu as a long-press context menu, and as the ••• button
/// rows and headers show.
struct ItemMenuItems: View {
  let target: MenuTarget

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var pins: PinStore
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var watch = WatchLink.shared
  @ObservedObject private var ratings = RatingStore.shared
  @Environment(\.openRoute) private var openRoute
  @Environment(\.shownItemId) private var shownItemId

  private var actions: MenuActions { MenuActions(player: app.player, pins: pins, stars: stars) }

  var body: some View {
    if let isPinned = actions.isPinned(target) {
      button(isPinned ? "Unpin" : "Pin to Top", isPinned ? "pin.slash" : "pin", .pin)
    }
    if target.canQueue {
      button("Play Next", "text.line.first.and.arrowtriangle.forward", .playNext)
      button("Add to Queue", "text.line.last.and.arrowtriangle.forward", .addToQueue)
    }
    if target.canLike {
      let liked = actions.isLiked(target)
      button(liked ? "Unlike" : "Like", liked ? "heart.slash" : "heart", .like)
    }
    Section {
      if case .song(let song, _, _) = target, target.offersAlbum(except: shownItemId) {
        Button("Go to Album", systemImage: Glyph.album) {
          Task {
            let album = await app.albums.album(
              id: song.albumId, name: song.albumName, artist: song.artist)
            openRoute(.album(album))
          }
        }
      }
      if target.offersArtist(except: shownItemId) {
        Button("Go to Artist", systemImage: Glyph.artist) {
          Task {
            guard let artist = await target.artistToOpen() else {
              return scene.show(MenuActions.artistNotFound)
            }
            openRoute(.artist(artist))
          }
        }
      }
      if target.canRate {
        button(
          actions.ratingTitle(.boost, on: target), actions.ratingSymbol(.boost, on: target), .boost)
        button(
          actions.ratingTitle(.avoid, on: target), actions.ratingSymbol(.avoid, on: target), .avoid)
      }
    }
    if case .playlist(let playlist) = target {
      Button("Download", systemImage: "arrow.down.circle") { scene.download(playlist) }
    }
    if case .album(let album) = target {
      Button("Download", systemImage: "arrow.down.circle") { scene.download(album) }
      if watch.isAppInstalled, !album.isPlaylist {
        Button("Send to Watch", systemImage: "applewatch") { watch.send(album) }
      }
    }
  }

  private func button(_ title: String, _ systemImage: String, _ action: MenuActions.Action)
    -> some View
  {
    Button(title, systemImage: systemImage) {
      Task {
        if let text = await actions.perform(action, on: target) { scene.show(text) }
      }
    }
  }
}

/// The ••• button that opens the item menu.
struct ItemMenuButton: View {
  let target: MenuTarget

  @Environment(\.palette) private var palette

  var body: some View {
    Menu {
      ItemMenuItems(target: target)
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(palette.secondary)
        .frame(width: 36, height: 36)
        .contentShape(Rectangle())
    }
  }
}

extension View {
  /// The item menu on a long press.
  func itemMenu(_ target: MenuTarget) -> some View {
    contextMenu { ItemMenuItems(target: target) }
  }

  /// The toast, `bottom` points above the safe area's bottom edge.
  func toastOverlay(_ toast: SceneModel.Toast?, bottom: CGFloat) -> some View {
    overlay(alignment: .bottom) {
      if let toast {
        ToastView(toast: toast)
          .padding(.bottom, bottom)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .animation(.snappy, value: toast)
  }
}

/// The toast at the bottom, with Undo when the action can be taken back.
struct ToastView: View {
  let toast: SceneModel.Toast

  @EnvironmentObject private var scene: SceneModel
  @Environment(\.palette) private var palette

  var body: some View {
    HStack(spacing: 12) {
      Text(toast.text)
        .font(.rowSubtitle.weight(.medium))
        .foregroundStyle(palette.text)
        .lineLimit(2)
      Spacer(minLength: 0)
      if let undo = toast.undo {
        Button("Undo") {
          scene.dismissToast()
          undo()
        }
        .font(.rowSubtitle.weight(.semibold))
        .foregroundStyle(palette.accent)
      }
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 8)
    .frame(minHeight: 50)
    .frame(maxWidth: Self.maxWidth)
    .glassEffect(.regular, in: Capsule())
    .padding(.horizontal, 16)
  }

  /// On an iPad a toast stays a line's length, not the window's.
  private static let maxWidth: CGFloat = 520
}
