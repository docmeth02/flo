//
//  NowPlayingView.swift
//  Ownwave
//

import SwiftUI

/// The player and Up Next, arranged by the size the cover is given. In a
/// narrow window Up Next is one page down: the player follows a vertical drag
/// through a rubber band, so the queue opens, and a pull down closes the
/// player, only past a point; short of it the player springs back. The queue
/// scrolls on its own, and pulling down at its top returns to the player
/// through the system's own bounce. A wide window shows Up Next in a panel
/// beside the player, a tall regular one in a panel under it that opens over
/// the player's lower part.
struct NowPlayingView: View {
  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette
  @Environment(\.dismiss) private var dismiss

  /// A drag commits once its damped distance passes this, about 165 pt of
  /// finger travel; the pull at Up Next's top uses it too.
  static let threshold: CGFloat = 70

  @State private var shades: CoverShades?
  /// The damped drag on the player; positive toward the queue. A gesture
  /// state, so an interrupted pull (the device locked mid-drag) springs back.
  @GestureState(resetTransaction: Transaction(animation: .spring(duration: 0.4)))
  private var drag: CGFloat = 0
  /// The closed panel's height under the player, which the player keeps
  /// clear of.
  @State private var panelHeight: CGFloat = 0

  private var albumId: String { player.nowPlayingAlbumId }

  /// Where Up Next goes, from the window's size alone.
  private enum Arrangement {
    /// One page down, as on a phone.
    case pager
    /// In a panel beside the player.
    case beside
    /// In a panel under the player, in a window taller than wide; a
    /// station, which has no queue, shows the player alone this way in any
    /// wide window.
    case under

    /// The narrowest landscape window with room for the panel beside the
    /// player.
    private static let besideWidth: CGFloat = 900

    init(_ size: CGSize, hasQueue: Bool) {
      let isTall = size.height >= size.width
      if hasQueue, !isTall, size.width >= Self.besideWidth {
        self = .beside
      } else if PageLayout.isWide(size.width), isTall || !hasQueue {
        self = .under
      } else {
        self = .pager
      }
    }
  }

  var body: some View {
    GeometryReader { proxy in
      if let song = player.nowPlaying {
        Group {
          switch Arrangement(proxy.size, hasQueue: !player.isLiveRadio) {
          case .pager: pager(song, proxy)
          case .beside: beside(song)
          case .under: under(song, height: proxy.size.height)
          }
        }
        .onChange(of: player.isLiveRadio) { if $1 { scene.showsQueue = false } }
        #if DEBUG
          .task { await runDebugUpNext { show(queue: true) } }
        #endif
      }
    }
    // Keeps the queue's rows from running under the status bar.
    .overlay(alignment: .top) {
      GeometryReader { proxy in
        LinearGradient(
          colors: [backdropTop, backdropTop.opacity(0)], startPoint: .top, endPoint: .bottom
        )
        .frame(height: proxy.safeAreaInsets.top + 8)
        .ignoresSafeArea()
      }
      .allowsHitTesting(false)
    }
    .background {
      LinearGradient(
        stops: [
          .init(color: backdropTop, location: 0), .init(color: palette.background, location: 0.78),
        ],
        startPoint: .top, endPoint: .bottom
      )
      .ignoresSafeArea()
    }
    // The tabs' toast and tour sit under this cover. A step of the tabs shows
    // here too while something else opened the cover, not while it closes.
    .toastOverlay(scene.toast, bottom: 24)
    // The tabs' Add to Playlist cannot present over this cover.
    .playlistPicker(isOnTop: scene.isNowPlayingPresented)
    .tourOverlay(scene.tour.flatMap { $0.isOnNowPlaying || scene.isNowPlayingPresented ? $0 : nil })
    .coverShades($shades, albumId: albumId, url: player.coverArt)
    .onChange(of: player.nowPlaying != nil, initial: true) { _, playing in
      if !playing { dismiss() }
    }
    #if DEBUG
      .debugPlayerSize()
    #endif
  }

  private var backdropTop: Color { shades?.background ?? palette.surface }

  private var tint: Color { shades?.tint ?? palette.accent }

  @ViewBuilder private func pager(_ song: QueueEntity, _ proxy: GeometryProxy) -> some View {
    let insets = proxy.safeAreaInsets
    let page = proxy.size.height + insets.top + insets.bottom
    VStack(spacing: 0) {
      PlayerPage(
        song: song, tint: tint,
        style: .page(isPastPeek: drag > Self.threshold, showQueue: { show(queue: true) }),
        close: { dismiss() }
      )
      .padding(.top, insets.top)
      .padding(.bottom, max(insets.bottom, 20))
      .frame(height: page)
      .contentShape(Rectangle())
      .gesture(playerDrag)
      // A station has no queue to show.
      if !player.isLiveRadio {
        UpNextList(
          tint: tint, mode: .page(isShown: scene.showsQueue),
          insets: EdgeInsets(
            top: insets.top, leading: 16, bottom: insets.bottom + 24, trailing: 16),
          close: { show(queue: false) }
        )
        .ignoresSafeArea()
        .frame(height: page)
      }
    }
    .offset(y: (scene.showsQueue ? -page : 0) - drag)
    .frame(height: page, alignment: .top)
    .ignoresSafeArea()
  }

  /// The design's 440 pt player column beside the Up Next panel, which holds
  /// AirPlay and the song's menu.
  private func beside(_ song: QueueEntity) -> some View {
    HStack(spacing: 44) {
      PlayerPage(song: song, tint: tint, style: .column, close: { dismiss() })
        .frame(width: 440)
        .contentShape(Rectangle())
        .gesture(closeDrag)
      VStack(spacing: 0) {
        HStack(spacing: 8) {
          PanelTitle(detail: player.upNextSource)
          RoutePicker()
          SongMenu(song: song)
        }
        .padding(.horizontal, UpNextPanel.margin)
        .padding(.top, 16)
        .tourAnchor(.peek)
        UpNextList(
          tint: tint, mode: .panel(backdrop: backdropTop), insets: UpNextPanel.listInsets(top: 12),
          close: nil)
      }
      .upNextPanel()
    }
    .padding(.leading, 56)
    .padding(.trailing, 24)
    .padding(.top, 10)
    .padding(.bottom, 24)
    .ignoresSafeArea(.container, edges: .bottom)
  }

  /// The player over the Up Next panel, which shows the next songs and opens
  /// into the queue over the player's lower part. A station shows the player
  /// alone.
  private func under(_ song: QueueEntity, height: CGFloat) -> some View {
    let hasQueue = !player.isLiveRadio
    return PlayerPage(song: song, tint: tint, style: .wide, close: { dismiss() })
      .padding(.horizontal, 40)
      .padding(.top, 10)
      // Clear of the closed panel, which the cover shrinks for.
      .padding(.bottom, hasQueue ? panelHeight + 40 : 24)
      // Dimmed under the open queue, its controls take no touch.
      .accessibilityHidden(scene.showsQueue)
      .contentShape(Rectangle())
      .gesture(playerDrag)
      .overlay {
        if scene.showsQueue {
          Color.black.opacity(0.3)
            .ignoresSafeArea()
            .onTapGesture { show(queue: false) }
            .transition(.opacity)
        }
      }
      .overlay(alignment: .bottom) {
        if hasQueue {
          // Open, it leaves the header and the cover's upper part in view.
          UnderPanel(
            tint: tint, backdrop: backdropTop, isOpen: scene.showsQueue,
            openHeight: height * 0.62, closedHeight: $panelHeight, show: show(queue:)
          )
          .padding(.horizontal, 24)
          .padding(.bottom, 24)
          .ignoresSafeArea(.container, edges: .bottom)
        }
      }
  }

  /// Up toward the queue, down to close; the scrubber's own drag wins on it.
  private var playerDrag: some Gesture {
    DragGesture(minimumDistance: 10)
      .updating($drag) { value, drag, _ in drag = damped(value) }
      .onEnded { value in
        let pulled = damped(value)
        if pulled > Self.threshold, !player.isLiveRadio {
          show(queue: true)
        } else if pulled < -Self.threshold {
          dismiss()
        }
      }
  }

  /// A pull down closes, beside a queue that needs no pull up.
  private var closeDrag: some Gesture {
    DragGesture(minimumDistance: 10)
      .onEnded { if damped($0) < -Self.threshold { dismiss() } }
  }

  private func damped(_ value: DragGesture.Value) -> CGFloat {
    let travel = -value.translation.height
    // A station has no queue: the pull up only gives.
    return Self.rubberBand(player.isLiveRadio ? min(travel, 0) : travel)
  }

  private func show(queue: Bool) {
    withAnimation(.smooth(duration: 0.5)) { scene.showsQueue = queue }
  }

  /// The design's resistance: the farther the finger, the less the player
  /// follows, up to 320 pt. 0.55 is the system's own overscroll factor.
  private static func rubberBand(_ travel: CGFloat) -> CGFloat {
    let limit: CGFloat = 320
    let damped = (1 - 1 / (abs(travel) * 0.55 / limit + 1)) * limit
    return travel < 0 ? -damped : damped
  }
}

/// The player: cover, song, scrubber, transport, the row of shuffle, rating
/// and repeat, and why the mix picked the song, under a header with the
/// queue's source. Every arrangement shows these same parts.
private struct PlayerPage: View {
  enum Style {
    /// The pager's first page, which ends in a peek at Up Next.
    case page(isPastPeek: Bool, showQueue: () -> Void)
    /// A column beside the Up Next panel, which holds AirPlay and the menu.
    case column
    /// The width of a regular window, over the Up Next panel.
    case wide
  }

  let song: QueueEntity
  let tint: Color
  let style: Style
  let close: () -> Void

  @EnvironmentObject private var scene: SceneModel
  @EnvironmentObject private var player: PlayerViewModel
  @ObservedObject private var ratings = RatingStore.shared
  @ObservedObject private var mixes = RecommendationLog.shared
  @Environment(\.palette) private var palette

  var body: some View {
    switch style {
    case .page(let isPastPeek, let showQueue):
      VStack(spacing: 16) {
        header
        parts
        Spacer(minLength: 0)
        if !player.isLiveRadio { peek(isPastPeek: isPastPeek, showQueue: showQueue) }
      }
      .padding(.horizontal, 24)
    case .column, .wide:
      VStack(spacing: 0) {
        header
        CoverColumn(spacing: 18) { parts }
          .padding(.top, 18)
          .frame(maxHeight: .infinity)
      }
    }
  }

  /// The cover's largest side: a narrow column's, the design's beside the
  /// queue, and its portrait one.
  private var coverSide: CGFloat {
    switch style {
    case .page: CoverColumn.narrowWidth
    case .column: 400
    case .wide: 580
    }
  }

  @ViewBuilder private var parts: some View {
    CoverArt(albumId: player.nowPlayingAlbumId, url: player.coverArt, radius: 20)
      .aspectRatio(1, contentMode: .fit)
      .frame(maxWidth: coverSide)
      .shadow(color: .black.opacity(0.35), radius: 25, y: 24)
    titleRow
    if player.isLiveRadio {
      Text("Live")
        .font(.meta.weight(.semibold))
        .foregroundStyle(Color.liked)
        .frame(height: 43)
    } else {
      Scrubber(
        clock: player.clock, duration: song.duration, status: status, seek: player.seek(to:)
      )
      // A drag held past the song's end dies with its song.
      .id(song.objectID)
    }
    transport
    if !player.isLiveRadio {
      utilityRow
      reason
    }
  }

  /// A station is neither queued nor liked like a song, so it has no •••
  /// and AirPlay takes its place. On the page, with both, a clear slot on
  /// the left keeps the pill centred; elsewhere the pill follows the chevron.
  private var header: some View {
    HStack(spacing: 8) {
      GlassCircle(systemImage: "chevron.down", action: close)
      if isPage {
        if !player.isLiveRadio { Color.clear.frame(width: 40, height: 40) }
        Spacer(minLength: 0)
        source
      } else {
        source.padding(.leading, 4)
      }
      Spacer(minLength: 0)
      if hasActions {
        RoutePicker()
        if !player.isLiveRadio { SongMenu(song: song) }
      }
    }
  }

  private var isPage: Bool {
    if case .page = style { true } else { false }
  }

  /// Beside the queue, its panel has AirPlay and the menu.
  private var hasActions: Bool {
    if case .column = style { false } else { true }
  }

  private var titleRow: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text(song.songName ?? "Unknown").font(isPage ? .playerTitle : .heroTitle)
        Text(song.artistName ?? "Unknown")
          .font(.rowTitle.weight(.regular))
          .foregroundStyle(tint)
      }
      .lineLimit(1)
      .frame(maxWidth: .infinity, alignment: .leading)
      if !player.isLiveRadio { heart }
    }
  }

  private var heart: some View {
    Button {
      let liked = !player.isStarred
      player.toggleStar()
      scene.show(liked ? "Liked" : "Removed from Liked")
    } label: {
      Image(systemName: player.isStarred ? "heart.fill" : "heart")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(player.isStarred ? Color.liked : palette.text)
        .frame(width: 46, height: 46)
        .glassEffect(.regular.interactive(), in: Circle())
    }
    .buttonStyle(.plain)
  }

  /// Where the queue came from, behind a glyph for its kind.
  private var source: some View {
    HStack(spacing: 6) {
      Image(systemName: sourceSymbol)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(tint)
      Text(player.sourceName).font(.source).lineLimit(1)
    }
    .padding(.horizontal, 12)
    .frame(height: 28)
    .glassEffect(.regular, in: Capsule())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Playing from \(player.sourceName)")
  }

  /// The queue entry knows only its queue's name and whether a playlist
  /// queued it, so the rest is told by the name.
  private var sourceSymbol: String {
    if player.isLiveRadio { return "dot.radiowaves.left.and.right" }
    switch song.playbackOrigin {
    case .smartShuffle, .keepPlaying: return "sparkles"
    case .starred: return "heart.fill"
    case .cached: return "arrow.down.circle"
    case .playlist: return Glyph.playlist
    case .album:
      guard let name = song.contextName else { return "music.note" }
      if name == song.albumName { return Glyph.album }
      if name == song.artistName { return Glyph.artist }
      if name == SongCollection.Name.search { return "magnifyingglass" }
      if name.hasSuffix(SongCollection.Name.artistRadioSuffix) {
        return "dot.radiowaves.left.and.right"
      }
      return "music.note"
    }
  }

  /// Why the song is not playing, when it waits on more than its data.
  private var status: String? {
    if player.isStreamingBlocked { return .streamingBlocked }
    if player.isWaitingForConnection { return "Offline" }
    return nil
  }

  private var transport: some View {
    HStack(spacing: 40) {
      if !player.isLiveRadio {
        Button(action: player.prevSong) { skipGlyph("backward.fill") }
      }
      PlayPauseButton(tint: tint)
      if !player.isLiveRadio {
        Button {
          player.nextSong(userInitiated: true)
        } label: {
          skipGlyph("forward.fill")
        }
      }
    }
    .buttonStyle(.plain)
  }

  /// Shuffle, the rating and repeat under the transport. The stars sit
  /// centred between two equal gaps; the rating's label is drawn over the
  /// gap after them, so it never moves them.
  private var utilityRow: some View {
    HStack(spacing: 0) {
      Button(action: player.shuffleCurrentQueue) {
        modeGlyph("shuffle", isOn: player.isShuffling)
      }
      starGap
      stars
      starGap.overlay(alignment: .leading) { ratingLabel }
      Button(action: player.cyclePlaybackMode) {
        modeGlyph(
          player.playbackMode == PlaybackMode.repeatOnce ? "repeat.1" : "repeat",
          isOn: player.playbackMode != PlaybackMode.defaultPlayback)
      }
    }
    .buttonStyle(.plain)
  }

  private func modeGlyph(_ name: String, isOn: Bool) -> some View {
    Image(systemName: name)
      .font(.system(size: 20, weight: .semibold))
      .foregroundStyle(isOn ? tint : palette.secondary)
      .frame(width: 44, height: 44)
  }

  private func skipGlyph(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: 30))
      .foregroundStyle(palette.text)
      .frame(width: 56, height: 56)
      .contentShape(Rectangle())
  }

  private var rating: Int {
    #if DEBUG
      if let shown = NowPlayingView.debugShownRating { return shown }
    #endif
    return ratings.rating(for: song.id ?? "")
  }

  private static let ratingLabels = ["", "Avoided", "Rated 2", "Rated 3", "Rated 4", "Boosted"]

  private var ratingColor: Color {
    switch rating {
    case 1: .destructive
    case 5: .warning
    default: palette.secondary
    }
  }

  /// Five stars, centred in the utility row.
  private var stars: some View {
    HStack(spacing: 0) {
      ForEach(1...5, id: \.self) { n in
        Button {
          rate(n)
        } label: {
          Image(systemName: n <= rating ? "star.fill" : "star")
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(
              n > rating ? palette.secondary : rating == 1 ? Color.destructive : .warning
            )
            .frame(width: 28, height: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(counted(n, "star"))
      }
    }
    .tourAnchor(.rate)
  }

  /// The room on either side of the stars, as tall as the buttons.
  private var starGap: some View {
    Color.clear.frame(maxWidth: .infinity).frame(height: 44)
  }

  /// The rating's word after the stars, shrinking a little where the gap
  /// is narrower than it.
  private var ratingLabel: some View {
    Text(Self.ratingLabels[rating])
      .font(.meta.weight(.semibold))
      .foregroundStyle(ratingColor)
      .lineLimit(1)
      .minimumScaleFactor(0.75)
      .padding(.leading, 8)
  }

  /// Why the mix picked the song, on a line kept while there is none, so
  /// the page does not move between songs.
  private var reason: some View {
    Text(" ")
      .hidden()
      .frame(maxWidth: .infinity)
      .overlay {
        if let why = mixes.shownReason(for: song) {
          ReasonLabel(reason: why, isShort: false)
            .foregroundStyle(palette.secondary)
            .tourAnchor(.why)
        }
      }
      .font(.meta)
      .padding(.top, -10)
  }

  /// Tapping the current rating again clears it.
  private func rate(_ n: Int) {
    let value = rating == n ? 0 : n
    // Read before the rating: an Avoid skips the song at once.
    let skips = player.leavesForAnotherSong
    player.rateNowPlaying(value)
    if value == RatingStore.avoid { scene.show(skips ? "Avoided · skipped" : "Avoided") }
    if value == RatingStore.boost { scene.show("Boosted") }
  }

  private func peek(isPastPeek: Bool, showQueue: @escaping () -> Void) -> some View {
    Button(action: showQueue) {
      VStack(spacing: 6) {
        Capsule()
          .fill(palette.secondary)
          .frame(width: 36, height: 5)
          .opacity(isPastPeek ? 1 : 0.45)
        HStack(spacing: 6) {
          Text(isPastPeek ? "Release for Up Next" : "Up Next")
            .fontWeight(.bold)
            .foregroundStyle(isPastPeek ? tint : palette.text)
          if !isPastPeek {
            Text(nextUp).foregroundStyle(palette.secondary).lineLimit(1)
          }
        }
        .font(.rowSubtitle)
      }
      .padding(.top, 4)
      .frame(maxWidth: .infinity)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .tourAnchor(.peek)
  }

  private var nextUp: String {
    guard let next = player.upNext.first else { return "End of queue" }
    return "\(next.songName ?? "Unknown") · \(next.artistName ?? "Unknown")"
  }
}

/// The song's •••: Play on Watch while a watch can take it, then the item
/// menu with Add Queue to Playlist.
private struct SongMenu: View {
  let song: QueueEntity

  @ObservedObject private var watch = WatchLink.shared
  @ObservedObject private var handoff = WatchLink.shared.handoff

  var body: some View {
    Menu {
      if watch.canHandOff { playOnWatch }
      ItemMenuItems(
        target: .song(
          Song(from: song), context: song.contextName ?? "", isFromPlaylist: song.isFromPlaylist
        ),
        addsQueue: true)
    } label: {
      GlassCircle.label("ellipsis")
    }
  }

  private var playOnWatch: some View {
    Section {
      Button(
        handoff.phase == .sending ? "Sending to Watch…" : "Play on Watch",
        systemImage: "applewatch"
      ) {
        Task { await watch.playOnWatch() }
      }
      .disabled(handoff.phase == .sending)
    }
  }
}

/// Up Next under the player: the next few songs, or, open, the whole queue
/// over the player's lower part. A tap or a pull up opens it; a tap on its
/// header, a pull down there or at the list's top, and a tap outside close
/// it.
private struct UnderPanel: View {
  let tint: Color
  let backdrop: Color
  let isOpen: Bool
  let openHeight: CGFloat
  /// The closed panel's height, for the player above it.
  @Binding var closedHeight: CGFloat
  let show: (_ queue: Bool) -> Void

  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette

  private static let shown = 3
  private static let space = "panel"

  var body: some View {
    VStack(spacing: 0) {
      header
      if isOpen {
        UpNextList(
          tint: tint, mode: .panel(backdrop: backdrop), insets: UpNextPanel.listInsets(top: 4),
          close: { show(false) }
        )
        .transition(.opacity)
      } else {
        preview
          .contentShape(Rectangle())
          .onTapGesture { show(true) }
          .gesture(pull)
          // Its bottom is the closed panel's height, also while the panel
          // grows or shrinks around it.
          .onGeometryChange(for: CGFloat.self) {
            $0.frame(in: .named(Self.space)).maxY
          } action: {
            closedHeight = $0
          }
          .transition(.opacity)
      }
    }
    .frame(height: isOpen ? openHeight : nil, alignment: .top)
    .coordinateSpace(.named(Self.space))
    .upNextPanel()
  }

  private var header: some View {
    VStack(spacing: 8) {
      Capsule()
        .fill(palette.secondary.opacity(0.45))
        .frame(width: 40, height: 5)
      HStack(alignment: .firstTextBaseline) { PanelTitle(detail: summary) }
    }
    .padding(.top, 10)
    .padding(.horizontal, UpNextPanel.margin)
    .padding(.bottom, 6)
    .contentShape(Rectangle())
    .onTapGesture { show(!isOpen) }
    .gesture(pull)
    .tourAnchor(.peek)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityHint(isOpen ? "Closes the queue" : "Opens the queue")
  }

  private var summary: String {
    let count = player.upNext.count
    return count > 0 ? "\(counted(count, "song")) · \(player.upNextSource)" : player.upNextSource
  }

  /// The songs that play next, as the list shows them, without its handles.
  private var preview: some View {
    let next = Array(player.upNext.prefix(Self.shown))
    return VStack(alignment: .leading, spacing: 0) {
      if next.isEmpty { EndOfQueue().padding(.vertical, 20) }
      ForEach(next, id: \.objectID) { entry in
        if entry != next.first {
          Rectangle()
            .fill(palette.hairline)
            .frame(height: 0.5)
            .padding(.leading, UpNextRow.textInset)
        }
        UpNextRow(entry: entry)
          .padding(.vertical, 10)
          .padding(.horizontal, UpNextRow.margin)
      }
    }
    .padding(.horizontal, UpNextPanel.margin)
    .padding(.bottom, 8)
  }

  private var pull: some Gesture {
    DragGesture(minimumDistance: 10).onEnded { value in
      let pulled = -value.translation.height
      if pulled > NowPlayingView.threshold / 2 {
        show(true)
      } else if pulled < -NowPlayingView.threshold / 2 {
        show(false)
      }
    }
  }
}

/// "Up Next" and a line about the queue, spread across an Up Next panel's
/// title row; the row brings its alignment and what follows them.
private struct PanelTitle: View {
  let detail: String

  @Environment(\.palette) private var palette

  var body: some View {
    Text("Up Next").font(.sectionTitle)
    Spacer(minLength: 8)
    Text(detail).font(.meta).foregroundStyle(palette.secondary).lineLimit(1)
  }
}

/// The Up Next panel's measures.
private enum UpNextPanel {
  /// The side margin, for the panel's header and its list.
  static let margin: CGFloat = 20

  /// The list's insets, under the panel's header.
  static func listInsets(top: CGFloat) -> EdgeInsets {
    EdgeInsets(top: top, leading: margin, bottom: 20, trailing: margin)
  }
}

/// The Up Next panel's glass, inside which its list scrolls. The glass
/// lies on a veil of the page's color, so the player's controls under the
/// open panel do not show through behind the rows.
private struct UpNextPanelGlass: ViewModifier {
  @Environment(\.palette) private var palette

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
    content
      .clipShape(shape)
      .glassEffect(.regular, in: shape)
      .background(palette.background.opacity(0.85), in: shape)
  }
}

extension View {
  fileprivate func upNextPanel() -> some View { modifier(UpNextPanelGlass()) }
}

/// The cover over the song's controls in a column as wide as the cover. The
/// cover takes the height the controls leave, up to its largest side, so a
/// short window shrinks it before any control clips; the controls keep a
/// narrow column's width at least.
private struct CoverColumn: Layout {
  let spacing: CGFloat

  /// A narrow column's width: the cover's largest side there, and the
  /// least width of the controls under a larger cover.
  static let narrowWidth: CGFloat = 345

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let (side, width) = measure(proposal, subviews)
    return CGSize(width: width, height: side + controlsHeight(width, subviews))
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    guard let cover = subviews.first else { return }
    let (side, width) = measure(proposal, subviews)
    cover.place(
      at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
      proposal: ProposedViewSize(width: side, height: side))
    var y = bounds.minY + side
    for control in subviews.dropFirst() {
      y += spacing
      let height = control.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
      control.place(
        at: CGPoint(x: bounds.midX, y: y), anchor: .top,
        proposal: ProposedViewSize(width: width, height: height))
      y += height
    }
  }

  /// The cover's side and the column's width. The cover's own frame caps
  /// its side.
  private func measure(_ proposal: ProposedViewSize, _ subviews: Subviews) -> (
    side: CGFloat, width: CGFloat
  ) {
    guard let cover = subviews.first else { return (0, 0) }
    let available = proposal.replacingUnspecifiedDimensions(
      by: CGSize(width: Self.narrowWidth, height: .infinity))
    let largest = cover.sizeThatFits(ProposedViewSize(width: available.width, height: nil)).width
    let room = available.height - controlsHeight(min(largest, available.width), subviews)
    let side = max(min(largest, room), 0)
    return (side, min(max(side, Self.narrowWidth), available.width))
  }

  private func controlsHeight(_ width: CGFloat, _ subviews: Subviews) -> CGFloat {
    subviews.dropFirst().reduce(0) {
      $0 + spacing + $1.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
    }
  }
}

/// The big play button: a disc in the text color inside a hairline ring,
/// which spins a tinted arc while the song loads or waits.
private struct PlayPauseButton: View {
  let tint: Color

  @EnvironmentObject private var player: PlayerViewModel
  @Environment(\.palette) private var palette

  private var isLoading: Bool {
    !player.isMediaFailed
      && (player.isMediaLoading || player.isBuffering || player.isWaitingForConnection)
  }

  var body: some View {
    Button(action: player.togglePlayback) {
      Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
        .font(.system(size: 32))
        .foregroundStyle(palette.background)
        .frame(width: 76, height: 76)
        .background(palette.text, in: Circle())
        .overlay {
          Circle().inset(by: -3).stroke(palette.hairline, lineWidth: 6)
          if isLoading {
            TimelineView(.animation) { context in
              let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(
                dividingBy: 1)
              Circle()
                .inset(by: -3)
                .trim(from: 0, to: 0.25)
                .stroke(tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(turn * 360 - 90))
            }
          }
        }
    }
    .buttonStyle(.plain)
  }
}

/// The song's position as a thin track with a knob, draggable, with elapsed
/// and remaining time; observes the clock itself so the player does not
/// redraw every second.
private struct Scrubber: View {
  @ObservedObject var clock: PlayerClock
  let duration: Double
  let status: String?
  let seek: (Double) -> Void

  @Environment(\.palette) private var palette
  // The position under the finger while dragging.
  @State private var dragged: Double?
  // Decided when a drag starts: sideways seeks, up or down is the pager's.
  @State private var seeks: Bool?
  // A gesture state, so a drag the system cancels (the device locked
  // mid-drag) lets go of the knob without seeking.
  @GestureState private var isDragging = false

  var body: some View {
    let held = isDragging ? dragged : nil
    let shown = held ?? clock.clampedProgress
    VStack(spacing: 7) {
      GeometryReader { proxy in
        let width = max(proxy.size.width, 1)
        let knob: CGFloat = held == nil ? 10 : 14
        ZStack(alignment: .leading) {
          Capsule().fill(palette.hairline)
          Capsule().fill(palette.text).frame(width: width * shown)
        }
        .frame(height: 4)
        .overlay(alignment: .leading) {
          Circle()
            .fill(palette.text)
            .frame(width: knob, height: knob)
            .offset(x: min(max(width * shown - knob / 2, 0), width - knob))
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { seek(min(max($0.x / width, 0), 1)) }
        .gesture(
          DragGesture(minimumDistance: 6)
            .updating($isDragging) { _, isDragging, _ in isDragging = true }
            .onChanged {
              if seeks == nil { seeks = abs($0.translation.width) > abs($0.translation.height) }
              guard seeks == true else { return }
              dragged = min(max($0.location.x / width, 0), 1)
            }
            .onEnded { _ in
              if let dragged { seek(dragged) }
            }
        )
        .onChange(of: isDragging) {
          guard !$1 else { return }
          dragged = nil
          seeks = nil
        }
      }
      .frame(height: 18)
      HStack {
        Text((shown * duration).minuteSecond)
        Spacer()
        if let status {
          Text(status).foregroundStyle(Color.warning)
          Spacer()
        }
        Text("-" + (duration * (1 - shown)).minuteSecond)
      }
      .font(.meta.weight(.semibold))
      .monospacedDigit()
      .foregroundStyle(palette.secondary)
    }
  }
}

extension Font {
  /// The queue's source in the header's pill.
  fileprivate static let source = brand(14, relativeTo: .subheadline)
}
