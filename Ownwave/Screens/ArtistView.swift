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
  /// Play or Shuffle while its songs are found; ends with the screen, so a
  /// late answer never replaces a queue edited meanwhile.
  @State private var start: Task<Void, Never>?
  @StateObject private var radio = ArtistRadio()

  /// The screen takes its backdrop and tint from the artist's first album.
  private var albums: [Album] { albumViewModel.albums(byArtist: artist.id) }

  private var tint: Color { shades?.tint ?? palette.accent }

  private var isWide: Bool { PageLayout.isWide(width) }

  /// The artist as the library lists it: one opened from an album or a song
  /// has no picture flag of its own.
  private var listed: Artist { albumViewModel.artists.first { $0.id == artist.id } ?? artist }

  /// The albums; the top songs shown are a cut of the server's list, not a
  /// count of the artist's.
  private var meta: String {
    let albumCount = albums.isEmpty ? artist.albumCount : albums.count
    // An artist opened from an album the artist list lacks has no count yet.
    return albumCount > 0 ? counted(albumCount, "album") : ""
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 22) {
        header.padding(.top, isWide ? 18 : 36)
        buttons
        if !topSongs.isEmpty { topSongsSection }
        if !albums.isEmpty { albumsSection }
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
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          ItemMenuItems(target: .artist(listed))
        } label: {
          Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
      }
    }
    .onAppear { albumViewModel.fetchAlbumsByArtist(id: artist.id) }
    .task(id: artist.id) { await loadTopSongs() }
    .coverShades($shades, albumId: albums.first?.id ?? "")
    .environment(\.shownItemId, artist.id)
    .onDisappear { start?.cancel() }
    .artistRadio(radio)
  }

  /// The name, beside the artist's picture when the server has one.
  private var header: some View {
    HStack(spacing: isWide ? 20 : 16) {
      let listed = listed
      if listed.hasImage {
        let side: CGFloat = isWide ? 96 : 72
        ArtistArt(artist: listed).frame(width: side, height: side)
      }
      title
    }
    .padding(.horizontal, 4)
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
  }

  private static let wideName = Font.brand(56, relativeTo: .largeTitle)

  /// Play and Shuffle as an album's, and Artist Radio where the album has
  /// its pin.
  private var buttons: some View {
    PlayShuffle(tint: shades?.tint) {
      // Top songs online, else the artist's songs on the device, as Siri
      // plays an artist.
      start?.cancel()
      start = Task { await scene.playArtist(id: artist.id, name: artist.name) }
    } shuffle: {
      start?.cancel()
      start = Task { await scene.shuffleArtist(id: artist.id, name: artist.name) }
    } trailing: { size in
      Button {
        radio.start(artist, in: scene)
      } label: {
        // The glyph keeps the button's size while the radio loads.
        Image(systemName: Glyph.radio)
          .opacity(radio.isLoading ? 0 : 1)
          .overlay { if radio.isLoading { ProgressView() } }
      }
      .buttonStyle(CircleButtonStyle(size: size, foreground: palette.accent))
      .accessibilityLabel("Artist Radio")
    }
    .disabled(player.isGeneratingMix)
  }

  /// How many top songs the screen shows; See all lists more.
  private static let topSongCount = 6

  private var topSongsSection: some View {
    VStack(spacing: 10) {
      HStack(alignment: .firstTextBaseline) {
        SectionTitle("Top Songs")
        // Fewer than asked for are all there are.
        if topSongs.count >= Self.topSongCount {
          NavigationLink("See all", value: Route.topSongs(artist))
            .seeAllStyle()
            .padding(.horizontal, 4)
        }
      }
      Platter(flows: true) {
        ForEach(Array(topSongs.enumerated()), id: \.element.id) { index, _ in
          TopSongRow(artist: artist, songs: topSongs, index: index)
        }
      }
    }
  }

  private var albumsSection: some View {
    VStack(spacing: 10) {
      SectionTitle("Albums")
      AlbumGrid(albums: albums) { $0.minYear > 0 ? String($0.minYear) : "" }
    }
  }

  /// Once per screen: it reappears after every pushed album.
  private func loadTopSongs() async {
    guard topSongs.isEmpty else { return }
    topSongs =
      (try? await RadioService.shared.getTopSongs(artistId: artist.id, count: Self.topSongCount))
      ?? []
  }
}

/// An artist's top songs as the server ranks them, from its screen's See
/// all; a tap plays them from that song.
struct TopSongsView: View {
  let artist: Artist

  @EnvironmentObject private var scene: SceneModel
  @State private var songs: [Song] = []
  // Loading from its first frame: the songs are asked for as it appears.
  @State private var state = ListState(isLoading: true)

  /// How many the server is asked for.
  private static let count = 50

  private var collection: SongCollection {
    .artist(id: artist.id, name: artist.name, songs: songs)
  }

  var body: some View {
    PageScrollView {
      VStack(spacing: 16) {
        PageTitle("Top Songs")
        if !songs.isEmpty {
          ListHeader(count: "\(artist.name) · \(counted(songs.count, "song"))")
          PlayShuffle {
            scene.play(collection)
          } shuffle: {
            scene.shuffle(collection)
          }
          // Ranked, so a wide column reads them row by row.
          LazyPlatter(count: songs.count) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, _ in
              TopSongRow(artist: artist, songs: songs, index: index).platterRow(index)
            }
          }
        } else {
          Group {
            if state.isLoading {
              StateView(kind: .loading)
            } else if state.failed {
              StateView(
                kind: .error("The server could not be reached.", retry: { Task { await load() } })
              )
            } else {
              StateView(
                kind: .empty("The server knows no top songs of this artist."),
                systemImage: Glyph.playlist)
            }
          }
          .pagePlaceholder()
        }
      }
      .pageMargins()
      .padding(.bottom, 24)
    }
    .navigationBarTitleDisplayMode(.inline)
    .environment(\.shownItemId, artist.id)
    .task { if songs.isEmpty { await load() } }
  }

  private func load() async {
    state.isLoading = true
    state.failed = false
    do {
      songs = try await RadioService.shared.getTopSongs(artistId: artist.id, count: Self.count)
    } catch {
      state.failed = true
    }
    state.isLoading = false
  }
}

/// One of an artist's top songs, with its album under it; a tap plays the
/// list from it.
private struct TopSongRow: View {
  let artist: Artist
  let songs: [Song]
  let index: Int

  @EnvironmentObject private var scene: SceneModel

  var body: some View {
    let song = songs[index]
    let menu = MenuTarget.song(song, context: artist.name, isFromPlaylist: false)
    SongRow(song: song, menu: menu, subtitle: song.albumName, artSize: 40) {
      scene.play(
        SongCollection.artist(id: artist.id, name: artist.name, songs: songs), startingAt: index)
    } trailing: {
      ItemMenuButton(target: menu)
    }
  }
}

/// Play and Shuffle as an album's screen draws them: Play filled, Shuffle
/// round, or in a wide column named and as wide as a header column, with
/// what follows them on the row.
private struct PlayShuffle<Trailing: View>: View {
  var tint: Color?
  let play: () -> Void
  let shuffle: () -> Void
  /// Takes the buttons' height.
  @ViewBuilder var trailing: (CGFloat) -> Trailing

  @Environment(\.contentWidth) private var width

  var body: some View {
    let isWide = PageLayout.isWide(width)
    let size: CGFloat = isWide ? 44 : 50
    HStack(spacing: 10) {
      Button(action: play) { Label("Play", systemImage: "play.fill") }
        .buttonStyle(FillButtonStyle(tint: tint, height: size))
      if isWide {
        Button(action: shuffle) { Label("Shuffle", systemImage: "shuffle") }
          .buttonStyle(PlatterButtonStyle(height: size))
      } else {
        Button(action: shuffle) { Image(systemName: "shuffle") }
          .buttonStyle(CircleButtonStyle(size: size))
          .accessibilityLabel("Shuffle")
      }
      trailing(size)
    }
    .frame(maxWidth: isWide ? PageLayout.headerColumn : .infinity)
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

extension PlayShuffle where Trailing == EmptyView {
  init(play: @escaping () -> Void, shuffle: @escaping () -> Void) {
    self.init(play: play, shuffle: shuffle) { _ in EmptyView() }
  }
}

/// Artist Radio started from a screen. It ends with the screen, so a late
/// answer never replaces a queue edited meanwhile, and `.artistRadio(_:)`
/// says why nothing played.
@MainActor final class ArtistRadio: ObservableObject {
  /// Which button spins: the player's `isGeneratingMix` is also set while
  /// the artist's Play or Shuffle or Play Something builds.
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
