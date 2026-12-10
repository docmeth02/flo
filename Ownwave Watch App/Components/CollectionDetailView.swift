//
//  CollectionDetailView.swift
//  Ownwave Watch App
//

import SwiftUI

/// The body of an album or playlist: cover, title, Play/Shuffle, download
/// state and the tracks on one platter, over a backdrop in the cover's
/// shade. The caller supplies the download and removal calls, which differ
/// between albums and playlists.
struct CollectionDetailView: View {
  /// What a playlist's screen adds to an album's: its download is a snapshot
  /// that `update` brings to the songs the server lists now.
  struct PlaylistParts {
    /// Built by the server from rules: its meta line carries the mark.
    let isSmart: Bool
    /// What a list without songs says.
    let emptyText: String
    /// The songs shown are the server's list, not only the download.
    let isListed: Bool
    /// Runs the playlist's Update and says what to show.
    let update: () async -> String?
  }

  @EnvironmentObject var playerViewModel: PlayerViewModel
  @EnvironmentObject var downloads: DownloadSession
  @ObservedObject private var phone = PhoneLink.shared
  @ObservedObject private var sync = PlaylistSync.shared

  private static let coverSize: CGFloat = 80
  private static let coverRadius: CGFloat = 12
  private static let buttonHeight: CGFloat = 40

  /// Ids of rows screenshots scroll to (FLO_DEBUG_DETAIL_SCROLL).
  enum Anchor: String {
    case actions
  }

  let collectionId: String
  /// A cover of its own, such as a playlist's mosaic; the album's when nil.
  var artId: String?
  let title: String
  let meta: String
  let songs: [Song]
  /// The songs are being asked for and none are shown yet.
  let isLoading: Bool
  /// None are on the watch and the server could not be asked.
  let isUnavailable: Bool
  var tint: Color = Dusk.fill
  /// The top of the backdrop, fading to black; a lilac wash when nil.
  var shade: Color?
  /// An album's cover also lies blurred behind the header.
  var blursCover = false
  /// The tracks' artist line is left out where it repeats this one.
  var artist = ""
  let trackNumber: (_ index: Int, _ song: Song) -> Int
  /// Built on demand, so a playlist is only converted when it is played.
  let playable: () -> Album
  /// Starts the download and says what to show about it.
  let onDownload: () async -> String?
  let onRemove: () -> Void
  var playlist: PlaylistParts?

  @Environment(\.showPlayer) private var showPlayer
  @State private var downloaded = false
  @State private var downloadedIds: Set<String> = []
  @State private var isUpdating = false
  @State private var openedAlbum: Album?
  @State private var openedArtist: Artist?
  @State private var menu: MenuTarget?
  @State private var toast: Toast.Message?

  // From the downloaded records, so it is right as soon as a download ends.
  private var missingTrackCount: Int {
    songs.filter { !downloadedIds.contains($0.playbackID) }.count
  }

  private func downloadState(notice: PlaylistSync.Notice?) -> DownloadControl.State {
    let status = downloads.status(collectionId: collectionId)
    if case .downloading(let percent) = status {
      return notice == .updating ? .updating(percent: percent) : .downloading(percent: percent)
    }
    // Songs the iPhone is still sending are on their way, not missing.
    if phone.isReceiving(collectionId: collectionId) {
      return .receiving(
        percent: phone.progress(collectionId: collectionId, songs: downloadedIds.count))
    }
    if status == .failed { return .failed }
    // An interrupted download leaves some tracks behind; offer the rest. A
    // playlist's songs missing here are new ones, which Update brings.
    if downloaded && playlist == nil && missingTrackCount > 0 {
      return .partial(missing: missingTrackCount)
    }
    return downloaded ? .done : .none
  }

  /// What a playlist's download shows besides its state: how it differs
  /// from the songs the server lists now, or that an update's songs are
  /// arriving. Nil for an album, and while a first download or a send from
  /// the iPhone is under way.
  private var notice: PlaylistSync.Notice? {
    #if DEBUG
      if playlist != nil, let drift = Self.debugDrift { return .differs(drift) }
    #endif
    guard let playlist, downloaded, !phone.isReceiving(collectionId: collectionId) else {
      return nil
    }
    return sync.notice(
      for: collectionId, isSmart: playlist.isSmart, listed: playlist.isListed ? songs : nil,
      here: downloadedIds, status: downloads.status(collectionId: collectionId))
  }

  /// What shows in place of the tracks when there are none: the playlist's
  /// own text when the server lists it empty, "Not available offline" when
  /// none are on the watch and the server could not be asked.
  private var emptyText: String? {
    if isUnavailable { return .notAvailableOffline }
    if let playlist, playlist.isListed, songs.isEmpty { return playlist.emptyText }
    return nil
  }

  var body: some View {
    let notice = notice
    ScrollView {
      VStack(spacing: 6) {
        VStack(spacing: 2) {
          WatchAlbumArtView(albumId: collectionId, artId: artId, size: Self.coverSize)
            .clipShape(RoundedRectangle(cornerRadius: Self.coverRadius, style: .continuous))
            .shadow(color: .black.opacity(0.7), radius: 10, y: 6)
            .padding(.bottom, 6)
          Text(title)
            .font(.song)
            .lineLimit(2)
            .multilineTextAlignment(.center)
          if !meta.isEmpty {
            MarkedText(meta, mark: playlist?.isSmart == true ? Glyph.smartPlaylist : nil)
              .lineLimit(1)
              .minimumScaleFactor(0.8)
          }
        }
        .padding(.bottom, 4)

        HStack(spacing: 6) {
          Button {
            if playerViewModel.playItem(item: playable()) { showPlayer() }
          } label: {
            Label("Play", systemImage: "play.fill")
          }
          .buttonStyle(PrimaryButtonStyle(fill: tint, height: Self.buttonHeight))

          Button {
            if playerViewModel.shuffleItem(item: playable()) { showPlayer() }
          } label: {
            Image(systemName: "shuffle")
          }
          .buttonStyle(
            RoundButtonStyle(tint: tint, fill: tint.opacity(0.18), size: Self.buttonHeight)
          )
          .accessibilityLabel("Shuffle")
        }
        // Nothing to play until the songs are here.
        .opacity(songs.isEmpty ? 0.6 : 1)
        .disabled(songs.isEmpty)
        .id(Anchor.actions)

        if let playlist, case .differs(let drift) = notice {
          updateRow(drift, of: playlist)
        }

        DownloadControl(
          state: downloadState(notice: notice),
          onDownload: {
            Task {
              if let text = await onDownload() { toast = Toast.Message(text: text) }
            }
          },
          onCancel: {
            downloads.cancel(collectionId: collectionId)
            if playlist != nil { PlaylistSync.shared.stop(collectionId) }
          },
          onRemove: onRemove)

        if isLoading {
          StateView(kind: .loading).padding(.top, 4)
        } else if let emptyText {
          Text(emptyText)
            .font(.meta)
            .foregroundStyle(Dusk.secondary)
            .padding(.top, 8)
        } else {
          tracks.padding(.top, 4)
        }
      }
      .padding(.horizontal, 8)
      .padding(.bottom, 16)
    }
    .background { backdrop }
    #if DEBUG
      .modifier(
        DebugScroll(
          variable: "FLO_DEBUG_DETAIL_SCROLL", position: .top, anchor: Anchor.init(rawValue:)))
    #endif
    .navigationDestination(item: $openedAlbum) { WatchAlbumDetailView(album: $0) }
    .navigationDestination(item: $openedArtist) { WatchArtistDetailView(artist: $0) }
    // An album's own songs offer no Go to Album; a playlist's do.
    .itemMenu(
      $menu, showing: collectionId, openedAlbum: $openedAlbum, openedArtist: $openedArtist
    )
    .toast($toast)
    .onAppear { refreshDownloadState() }
    .onReceive(downloads.downloadFinished.merge(with: downloads.songsRemoved)) { id in
      if id == collectionId { refreshDownloadState() }
    }
    // Sent only when a removal went through: Remove Download, or an emptied
    // playlist's update taking its whole download. One that failed kept the
    // records, and with them the state shown.
    .onReceive(downloads.downloadsRemoved) { refreshDownloadState() }
  }

  /// "Update" with what it changes: "3 new · 2 removed", or "3 new · 2 no
  /// longer match" for a smart playlist.
  private func updateRow(_ drift: PlaylistSync.Drift, of playlist: PlaylistParts) -> some View {
    return PlatterRows([
      PlatterRows.Row(
        title: "Update", detail: drift.text(isSmart: playlist.isSmart),
        systemImage: "arrow.down.circle", label: Dusk.fill, wraps: true,
        action: {
          guard !isUpdating else { return }
          isUpdating = true
          Task {
            if let text = await playlist.update() { toast = Toast.Message(text: text) }
            isUpdating = false
            refreshDownloadState()
          }
        })
    ])
    .opacity(isUpdating ? WatchLayout.pressedOpacity : 1)
  }

  private var tracks: some View {
    TrackRows(
      songs: songs, playingId: playerViewModel.nowPlayingId, artist: artist, tint: tint,
      context: title, trackNumber: trackNumber,
      onHold: { song, context in
        menu = .song(song, context: context, isFromPlaylist: playable().isPlaylist)
      },
      play: { index in
        if playerViewModel.playItem(item: playable(), startingAt: index) { showPlayer() }
      }
    )
    .equatable()
  }

  private var backdrop: some View {
    ZStack(alignment: .top) {
      if blursCover {
        CoverBackdrop(albumId: collectionId, height: 200)
          .blur(radius: 8)
          .opacity(0.3)
      }
      LinearGradient(
        stops: [
          .init(color: shade ?? Dusk.accent.opacity(0.18), location: 0),
          .init(color: .black, location: 0.7),
        ],
        startPoint: .top, endPoint: .bottom)
    }
    .ignoresSafeArea()
  }

  private func refreshDownloadState() {
    downloaded = DownloadStore.checkIfAlbumDownloaded(albumID: collectionId)
    downloadedIds = DownloadStore.downloadedMediaFileIds(collectionId: collectionId)
  }
}

/// The tracks on one platter, by position: a playlist can hold a song twice.
/// Equal while what the rows show is unchanged, so a download's progress or
/// a message from the iPhone leaves a long list alone.
private struct TrackRows: View, Equatable {
  let songs: [Song]
  /// The id `PlayerViewModel.isCurrent` compares.
  let playingId: String?
  /// The tracks' artist line is left out where it repeats this one.
  let artist: String
  let tint: Color
  /// The collection's title, which the song menu names.
  let context: String
  let trackNumber: (_ index: Int, _ song: Song) -> Int
  let onHold: (_ song: Song, _ context: String) -> Void
  let play: (_ index: Int) -> Void

  // The closures are left out: the track numbers follow from the songs, and
  // the actions read what they need when they run.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.songs == rhs.songs && lhs.playingId == rhs.playingId && lhs.artist == rhs.artist
      && lhs.tint == rhs.tint && lhs.context == rhs.context
  }

  var body: some View {
    PlatterStack(songs, hairlineInset: TrackRowView.textInset) { index, song in
      TrackRowView(
        trackNumber: trackNumber(index, song),
        title: song.title,
        artist: song.artist == artist ? "" : song.artist,
        isPlaying: song.playbackID == playingId,
        tint: tint,
        idleBackground: .clear,
        onHold: { onHold(song, context) }
      ) {
        play(index)
      }
    }
  }
}
