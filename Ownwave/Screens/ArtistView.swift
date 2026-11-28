//
//  ArtistView.swift
//  Ownwave
//

import SwiftUI

struct ArtistView: View {
  let artist: Artist

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  @State private var topSongs: [Song] = []
  @State private var shades: CoverShades?
  @StateObject private var radio = ArtistRadio()

  /// The screen takes its backdrop and tint from the artist's first album.
  private var albums: [Album] { albumViewModel.albums(byArtist: artist.id) }

  private var tint: Color { shades?.tint ?? palette.accent }

  private var isWide: Bool { PageLayout.isWide(width) }

  private var meta: String {
    let albumCount = albums.isEmpty ? artist.albumCount : albums.count
    var parts: [String] = []
    // An artist opened from an album the artist list lacks has no count yet.
    if albumCount > 0 { parts.append(counted(albumCount, "album")) }
    if !topSongs.isEmpty { parts.append(counted(topSongs.count, "top song")) }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 22) {
        if isWide {
          // The actions at the name's foot, the songs beside the albums.
          HStack(alignment: .bottom, spacing: 24) {
            title
            buttons.fixedSize()
          }
          .padding(.top, 18)
          if !topSongs.isEmpty, !albums.isEmpty {
            Columns(ratio: 1.15, spacing: 28) {
              topSongsSection
            } trailing: {
              albumsSection(columns: width < Self.threeColumnWidth ? 2 : 3)
            }
          } else {
            if !topSongs.isEmpty { topSongsSection }
            if !albums.isEmpty { albumsSection() }
          }
        } else {
          title.padding(.top, 36)
          buttons
          if !topSongs.isEmpty { topSongsSection }
          if !albums.isEmpty { albumsSection(columns: 2) }
        }
      }
      .pageMargins()
      .padding(.bottom, 24)
      .background(alignment: .top) {
        if let albumId = albums.first?.id {
          BlurredBackdrop(albumId: albumId, height: 300, opacity: 0.6)
        }
      }
    }
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { albumViewModel.fetchAlbumsByArtist(id: artist.id) }
    .task(id: artist.id) { await loadTopSongs() }
    .coverShades($shades, albumId: albums.first?.id ?? "")
    .environment(\.shownItemId, artist.id)
    .artistRadio(radio)
  }

  private var title: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(artist.name)
        .font(isWide ? Self.wideName : .pageTitle)
        .tracking(-0.02 * (isWide ? 56 : 34))
        // At the wide size a long name shrinks before it fills the screen.
        .lineLimit(isWide ? 2 : nil)
        .minimumScaleFactor(isWide ? 0.5 : 1)
        .foregroundStyle(tint)
      Text(meta)
        .font(.rowSubtitle)
        .foregroundStyle(palette.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 4)
  }

  private static let wideName = Font.brand(56, relativeTo: .largeTitle)

  /// A row across the screen, or in a wide column two buttons at the
  /// name's side.
  private var buttons: some View {
    HStack(spacing: 10) {
      Button {
        radio.start(artist, in: scene)
      } label: {
        // The label keeps its width while the radio loads.
        Label("Artist Radio", systemImage: Glyph.radio)
          .foregroundStyle(palette.accent)
          .opacity(radio.isLoading ? 0 : 1)
          .overlay { if radio.isLoading { ProgressView() } }
          .padding(.horizontal, isWide ? 20 : 0)
      }
      // Top songs online, else the artist's songs on the device, as Siri plays
      // an artist.
      Button {
        Task { await scene.playArtist(id: artist.id, name: artist.name) }
      } label: {
        Label("Top Songs", systemImage: Glyph.playlist)
          .foregroundStyle(palette.accent)
          .padding(.horizontal, isWide ? 20 : 0)
      }
    }
    .buttonStyle(PlatterButtonStyle(height: isWide ? 44 : 50))
    .disabled(player.isGeneratingMix)
  }

  private var topSongsSection: some View {
    VStack(spacing: 10) {
      SectionTitle("Top Songs")
      Platter {
        ForEach(Array(topSongs.enumerated()), id: \.element.id) { index, song in
          let menu = MenuTarget.song(song, context: artist.name, isFromPlaylist: false)
          SongRow(song: song, menu: menu, subtitle: song.albumName, artSize: 40) {
            scene.play(
              SongCollection.artist(id: artist.id, name: artist.name, songs: topSongs),
              startingAt: index)
          } trailing: {
            ItemMenuButton(target: menu)
          }
        }
      }
    }
  }

  /// Below this the column beside Top Songs holds two albums to a row.
  private static let threeColumnWidth: CGFloat = 780

  /// Albums `columns` to a row, or without a count as many as fit.
  private func albumsSection(columns: Int? = nil) -> some View {
    VStack(spacing: 10) {
      SectionTitle("Albums")
      LazyVGrid(
        columns: columns.map { Array(repeating: GridItem(.flexible(), spacing: 14), count: $0) }
          ?? [GridItem(.adaptive(minimum: AlbumGrid.minimumTile), spacing: 14)],
        spacing: 14
      ) {
        ForEach(albums) { album in
          AlbumTile(album: album, subtitle: album.minYear > 0 ? String(album.minYear) : "")
        }
      }
    }
  }

  /// The five the design lists; Top Songs plays the server's full list.
  /// Once per screen: it reappears after every pushed album.
  private func loadTopSongs() async {
    guard topSongs.isEmpty else { return }
    topSongs = (try? await RadioService.shared.getTopSongs(artistId: artist.id, count: 5)) ?? []
  }
}

/// Artist Radio started from a screen. It ends with the screen, so a late
/// answer never replaces a queue edited meanwhile, and `.artistRadio(_:)`
/// says why nothing played.
@MainActor final class ArtistRadio: ObservableObject {
  /// Which button spins: the player's `isGeneratingMix` is also set while Top
  /// Songs or Play Something builds.
  @Published private(set) var isLoading = false
  /// The artist whose radio played nothing, and why.
  @Published fileprivate var miss: (name: String, message: String)?
  private var task: Task<Void, Never>?

  func start(_ artist: Artist, in scene: SceneModel) {
    task?.cancel()
    task = Task {
      isLoading = true
      let outcome = await scene.playArtistRadio(artist)
      // A newer start or the screen's end owns the state now.
      guard !Task.isCancelled else { return }
      miss = outcome.message.map { (artist.name, $0) }
      isLoading = false
    }
  }

  fileprivate func cancel() {
    task?.cancel()
    isLoading = false
  }
}

extension View {
  /// Ends the screen's Artist Radio with it and shows why one played nothing.
  func artistRadio(_ radio: ArtistRadio) -> some View {
    modifier(ArtistRadioAlert(radio: radio))
  }
}

private struct ArtistRadioAlert: ViewModifier {
  @ObservedObject var radio: ArtistRadio

  func body(content: Content) -> some View {
    content
      .onDisappear { radio.cancel() }
      .alert(
        radio.miss?.name ?? "",
        isPresented: Binding(get: { radio.miss != nil }, set: { if !$0 { radio.miss = nil } })
      ) {
        Button("OK") {}
      } message: {
        Text(radio.miss?.message ?? "")
      }
  }
}
