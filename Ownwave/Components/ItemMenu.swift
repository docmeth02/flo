//
//  ItemMenu.swift
//  Ownwave
//

import SwiftUI

/// The shared item menu as a long-press context menu, and as the ••• button
/// rows and headers show.
struct ItemMenuItems: View {
  let target: MenuTarget
  /// Now Playing's song menu: Add Queue to Playlist beside Add to Playlist.
  var addsQueue = false
  /// A playlist the server no longer has: nothing to download or change.
  var isGone = false

  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var pins: PinStore
  @ObservedObject private var stars = StarStore.shared
  @ObservedObject private var watch = WatchLink.shared
  @ObservedObject private var ratings = RatingStore.shared
  @ObservedObject private var genres = LibraryGenres.shared
  @ObservedObject private var connectivity = ConnectivityMonitor.shared
  @Environment(\.openRoute) private var openRoute
  @Environment(\.shownItemId) private var shownItemId

  private var actions: MenuActions { MenuActions(player: app.player, pins: pins, stars: stars) }

  /// Changing a playlist, adding to one and making one need the server.
  private var isOffline: Bool { !connectivity.canReachServer }

  var body: some View {
    if let isPinned = actions.isPinned(target) {
      button(isPinned ? "Unpin" : "Pin to Top", isPinned ? "pin.slash" : "pin", .pin)
    }
    if target.canQueue {
      button("Play Next", "text.line.first.and.arrowtriangle.forward", .playNext)
      // A row of Up Next is queued already.
      if target.queueRow != nil {
        Button("Remove from Up Next", systemImage: "minus.circle") {
          let removed = actions.removeFromQueue(target)
          scene.showUndo(of: removed.map { [$0] } ?? [], in: app.player, "Removed from Up Next")
        }
      } else {
        button("Add to Queue", "text.line.last.and.arrowtriangle.forward", .addToQueue)
      }
    }
    if target.canLike {
      let liked = actions.isLiked(target)
      button(liked ? "Unlike" : "Like", liked ? "heart.slash" : "heart", .like)
    }
    Section {
      if case .song(let song, _, _, _) = target, target.offersAlbum(except: shownItemId) {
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
    if case .playlist(let playlist) = target, !isGone {
      Button("Download", systemImage: "arrow.down.circle") { scene.download(playlist) }
      if playlist.isOwned { playlistChanges(playlist) }
    }
    if case .album(let album) = target {
      Button("Download", systemImage: "arrow.down.circle") { scene.download(album) }
      if watch.isAppInstalled, !album.isPlaylist {
        Button("Send to Watch", systemImage: "applewatch") { watch.send(album) }
      }
    }
    Section {
      addToPlaylist
      newSmartPlaylist
    }
  }

  // MARK: - Playlists

  /// Edit Rules or Edit Playlist, Rename and Delete for a playlist of the
  /// user's.
  private func playlistChanges(_ playlist: Playlist) -> some View {
    Section {
      if playlist.hasEditableRules {
        Button("Edit Rules", systemImage: "slider.horizontal.3") { scene.editRules(of: playlist) }
      } else if playlist.hasEditableSongs {
        Button("Edit Playlist", systemImage: Glyph.playlist) { scene.editSongs(of: playlist) }
      }
      Button("Rename", systemImage: "pencil") { scene.renaming = playlist }
      Button("Delete", systemImage: "trash", role: .destructive) { scene.deleting = playlist }
    }
    .disabled(isOffline)
  }

  /// Add to Playlist for a song or an album, and in Now Playing for the
  /// queue.
  @ViewBuilder private var addToPlaylist: some View {
    switch target {
    case .song(let song, _, _, _):
      Button("Add to Playlist", systemImage: "text.badge.plus") {
        scene.addToPlaylist(SceneModel.PlaylistAddition(song: song))
      }
      .disabled(isOffline)
      if addsQueue {
        Button("Add Queue to Playlist", systemImage: "text.badge.plus") {
          scene.addQueueToPlaylist()
        }
        .disabled(isOffline)
      }
    // A downloaded playlist shown as an album is no album to add.
    case .album(let album) where !album.isPlaylist:
      Button("Add to Playlist", systemImage: "text.badge.plus") {
        scene.addToPlaylist(SceneModel.PlaylistAddition(album: album))
      }
      .disabled(isOffline)
    default:
      EmptyView()
    }
  }

  /// A new smart playlist that starts from the artist, or from a song's or
  /// an album's album, artist or genre.
  @ViewBuilder private var newSmartPlaylist: some View {
    let starts = smartStarts
    if case .artist(let artist) = target, Self.isKnown(artist.name) {
      Button("New Smart Playlist", systemImage: Glyph.smartPlaylist) {
        // A name the library only credits on songs is no album artist.
        scene.newSmartPlaylist(
          startingWith: SmartRules.Rule(
            artist.isAlbumArtist ? .albumArtist : .artist, .is, .text(artist.name)))
      }
      .disabled(isOffline)
    } else if !starts.isEmpty {
      Menu("New Smart Playlist", systemImage: Glyph.smartPlaylist) {
        ForEach(starts, id: \.title) { start in
          Button(start.title) { scene.newSmartPlaylist(startingWith: start.rule) }
        }
      }
      .disabled(isOffline)
    }
  }

  /// The rules a song's or an album's new smart playlist can start with.
  private var smartStarts: [(title: String, rule: SmartRules.Rule)] {
    let album: String
    let artist: (field: SmartRules.Field, name: String)
    let genre: String?
    switch target {
    case .song(let song, _, _, _):
      album = song.albumName
      artist = (.artist, song.artist)
      genre =
        ([song.genre] + (song.genres ?? [])).compactMap { $0 }.first(where: Self.isKnown)
        ?? genres.genre(of: song)
    // A downloaded playlist shown as an album has no album, artist or genre.
    case .album(let shown) where !shown.isPlaylist:
      album = shown.name
      artist = (.albumArtist, shown.albumArtist)
      genre = shown.genre
    default:
      return []
    }
    var starts: [(title: String, rule: SmartRules.Rule)] = []
    if Self.isKnown(album) {
      starts.append(("From This Album", SmartRules.Rule(.album, .is, .text(album))))
    }
    if Self.isKnown(artist.name) {
      starts.append(
        ("From \(artist.name)", SmartRules.Rule(artist.field, .is, .text(artist.name))))
    }
    if let genre, Self.isKnown(genre) {
      starts.append(("From Genre “\(genre)”", SmartRules.Rule(.genre, .is, .text(genre))))
    }
    return starts
  }

  /// A name a rule can match: not empty, and not a stand-in for a missing
  /// tag (the app's "Unknown Genre", Navidrome's "[Unknown Artist]").
  private static func isKnown(_ name: String) -> Bool {
    let name = name.trimmingCharacters(in: .whitespaces)
    return !name.isEmpty && !standIns.contains(name)
  }

  private static let standIns: Set<String> = [
    "Unknown Artist", "Unknown Album", "Unknown Genre", "[Unknown Artist]", "[Unknown Album]",
  ]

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

/// The genres of the cached song library by song id, for a song whose row
/// carries none (a download keeps no genre). Read when a menu first asks,
/// again when a menu asks after the library was synced, and dropped with
/// the account.
@MainActor private final class LibraryGenres: ObservableObject {
  static let shared = LibraryGenres()

  @Published private var genres: [String: String]?
  /// When the library the genres were read from was synced.
  private var syncedAt: Date?
  private var isLoading = false

  private init() {
    SessionEvents.onLogout { LibraryGenres.shared.forget() }
  }

  /// Nil until the library was read, and for a song it does not know.
  func genre(of song: Song) -> String? {
    if genres == nil || Self.librarySyncedAt != syncedAt { load() }
    return genres?[song.playbackID]
  }

  /// The date of the song library's stamp, which each sync writes.
  private static var librarySyncedAt: Date? {
    LibraryCacheManager.shared.modificationDate(forKey: .songsStamp)
  }

  private func load() {
    guard !isLoading else { return }
    isLoading = true
    let syncedAt = Self.librarySyncedAt
    let epoch = AuthService.shared.sessionEpoch
    Task {
      let index = await SmartPlaybackService.shared.libraryIndex(allowSync: false)
      let genres = index.songs.compactMapValues(\.genres.first)
      isLoading = false
      // Read before a logout: the previous account's songs.
      guard AuthService.shared.sessionEpoch == epoch else { return }
      // A library not synced yet is read again on the next ask, which a
      // published empty answer would start at once.
      guard !genres.isEmpty else { return }
      self.genres = genres
      self.syncedAt = syncedAt
    }
  }

  private func forget() {
    genres = nil
    syncedAt = nil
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
