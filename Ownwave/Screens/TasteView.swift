//
//  TasteView.swift
//  Ownwave
//

import SwiftUI

/// The Taste tab's parts, one chip each.
enum TasteSegment: String, CaseIterable, Identifiable {
  case profile, top, boosted, avoided, skips

  var id: Self { self }
  var title: String { rawValue.capitalized }
}

/// What Play Something learns from: the latest mix's recipe, the artists of
/// the last 60 days, and the ratings and skips, each of which can be taken
/// back here.
struct TasteView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var scene: SceneModel
  // Liked follows the heart of the song playing.
  @EnvironmentObject private var player: PlayerViewModel
  @EnvironmentObject private var albumViewModel: AlbumViewModel
  @Environment(\.palette) private var palette
  @Environment(\.openLibrary) private var openLibrary
  @Environment(\.contentWidth) private var width
  @ObservedObject private var mixes = RecommendationLog.shared
  @ObservedObject private var ratings = RatingStore.shared

  /// What the summary is built from that can change while the tab stays
  /// mounted; Now Playing stands for the skips made in it.
  private struct Inputs: Equatable {
    let mixPlayedAt: Date?
    let songRatings: [String: Int]
    let artistRatings: [String: Int]
    let isNowPlayingShown: Bool
  }

  // Not private: the debug launch hook picks the segment.
  @SceneStorage("tasteSegment") var segment = TasteSegment.profile
  @State private var summary: TasteSummary?
  @State private var loads = 0

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        titleRow
        if let summary {
          content(summary)
        } else {
          StateView(kind: .loading)
        }
      }
      .pageMargins()
      .padding(.top, 8)
      .padding(.bottom, 24)
    }
    .toolbar(.hidden, for: .navigationBar)
    // A mix played while the tab is open changes the recipe, a rating the
    // lists, and Now Playing closes with what was skipped in it. The load
    // asks the server nothing.
    .task(
      id: Inputs(
        mixPlayedAt: mixes.played.first?.at, songRatings: ratings.ratings,
        artistRatings: ratings.artistRatings, isNowPlayingShown: scene.isNowPlayingPresented)
    ) {
      albumViewModel.fetch(.starredSongs, maxAge: ListState.reloadAfter)
      await reload()
    }
    // The tour's step here points at the recipe on Profile.
    .onChange(of: scene.tour, initial: true) { if $1 == .taste { segment = .profile } }
    #if DEBUG
      .onAppear { applyDebugSegment() }
    #endif
  }

  /// The title over the chips; in a wide column the chips sit at the title's
  /// trailing edge, as long as they fit there. The gear ends the row under
  /// the bar at the top.
  @ViewBuilder private var titleRow: some View {
    if PageLayout.isWide(width) {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 16) {
          PageTitle("Your Taste")
          segments.fixedSize()
          SettingsButton(onlyUnderTopBar: true)
        }
        stacked
      }
    } else {
      stacked
    }
  }

  private var stacked: some View {
    VStack(spacing: 18) {
      HStack {
        PageTitle("Your Taste")
        SettingsButton(onlyUnderTopBar: true)
      }
      segments
    }
  }

  private var segments: some View {
    ChipBar(options: TasteSegment.allCases.map { ($0, $0.title, nil) }, selection: $segment)
  }

  @ViewBuilder private func content(_ summary: TasteSummary) -> some View {
    switch segment {
    case .profile:
      TasteProfile(
        summary: summary,
        likedCount: app.likedSongs.count,
        openLiked: { openLibrary(.liked) }, open: { segment = $0 })
    case .top:
      list(
        isEmpty: summary.top.isEmpty, empty: "No plays in the last 60 days yet.",
        systemImage: "chart.bar"
      ) {
        ForEach(Array(summary.top.enumerated()), id: \.element.id) { rank, artist in
          TopRow(rank: rank + 1, artist: artist)
        }
      }
    case .boosted:
      rated(
        summary.boosted, action: "Clear Boost", toast: "Boost cleared", plays: true,
        empty:
          "Nothing boosted yet. Songs and artists you rate 5 stars come up more in your mixes.",
        systemImage: "star")
    case .avoided:
      rated(
        // As the item menu: a song can still be avoided through its artist.
        summary.avoided, action: "Clear Avoid", toast: "Avoid cleared",
        empty: "Nothing avoided. Songs and artists you rate 1 star stay out of your mixes.",
        systemImage: "hand.raised")
    case .skips:
      list(
        isEmpty: summary.skips.isEmpty,
        empty: "No recent skips. A song you skip is less likely in your mixes for about 2 weeks.",
        systemImage: "forward.end"
      ) {
        ForEach(summary.skips) { skip in
          ItemRow(
            art: .cover(albumId: skip.albumId), title: skip.title, subtitle: skip.subtitle,
            artSize: 40, subtitleLines: 2
          ) {
            actionButton("Undo") { forget(skip) }
          }
        }
      }
    }
  }

  /// The segment's rows on one platter, in two columns in a wide column, or
  /// its empty text there under a glyph.
  @ViewBuilder private func list(
    isEmpty: Bool, empty: String, systemImage: String, @ViewBuilder rows: () -> some View
  ) -> some View {
    Platter(flows: !isEmpty) {
      if isEmpty {
        StateView(kind: .empty(empty), systemImage: systemImage)
      } else {
        rows()
      }
    }
  }

  /// Boosted or avoided: the artists, then the songs, each under its
  /// heading and left out while empty. The boosted songs' heading has Play
  /// and Shuffle, as the liked ones'.
  @ViewBuilder private func rated(
    _ rows: [TasteSummary.Rated], action: String, toast: String, plays: Bool = false,
    empty: String, systemImage: String
  ) -> some View {
    if rows.isEmpty {
      list(isEmpty: true, empty: empty, systemImage: systemImage) {}
    } else {
      ForEach([("Artists", TasteSummary.Rated.Kind.artist), ("Songs", .song)], id: \.0) {
        heading, kind in
        let part = rows.filter { $0.kind == kind }
        if !part.isEmpty {
          VStack(spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              SectionTitle(heading)
              if plays, kind == .song {
                SongsButtons(collection: .boosted(part.compactMap(\.song)))
              }
            }
            Platter(flows: true) {
              ForEach(part) { row in
                ratedRow(row, action: action) { unrate(row, toast: toast) }
              }
            }
          }
        }
      }
    }
  }

  private func ratedRow(
    _ row: TasteSummary.Rated, action: String, perform: @escaping () -> Void
  ) -> some View {
    ItemRow(art: art(row), title: row.title, subtitle: row.subtitle, artSize: 40) {
      actionButton(action, perform: perform)
    }
  }

  private func art(_ row: TasteSummary.Rated) -> RowArt {
    switch row.kind {
    case .song: .cover(albumId: row.albumId)
    case .artist: row.artist.map(RowArt.artist) ?? .glyph(.artist)
    }
  }

  private func actionButton(_ title: String, perform: @escaping () -> Void) -> some View {
    Button(title, action: perform)
      .buttonStyle(.plain)
      .font(.rowSubtitle.weight(.semibold))
      .foregroundStyle(palette.accent)
      .padding(.vertical, 8)
      .padding(.leading, 10)
  }

  private func reload() async {
    loads += 1
    let load = loads
    let loaded = await TasteSummary.load()
    // A newer load is under way.
    if load == loads { summary = loaded }
  }

  /// Clears the boost or the avoid; the row leaves at once, Undo rates it
  /// as before and brings it back.
  private func unrate(_ row: TasteSummary.Rated, toast: String) {
    let ratings = RatingStore.shared
    let stars =
      row.kind == .song ? ratings.rating(for: row.id) : ratings.artistRating(row.id)
    rate(row, 0)
    summary?.boosted.removeAll { $0.kind == row.kind && $0.id == row.id }
    summary?.avoided.removeAll { $0.kind == row.kind && $0.id == row.id }
    scene.show("\(toast) · \(row.title)") {
      // Taking back the change avoids nothing new.
      rate(row, stars, skipsPlaying: false)
      Task { await reload() }
    }
  }

  private func rate(_ row: TasteSummary.Rated, _ stars: Int, skipsPlaying: Bool = true) {
    switch row.kind {
    case .song: RatingStore.shared.set(stars, playbackID: row.id, skipsPlaying: skipsPlaying)
    case .artist:
      RatingStore.shared.setArtist(stars, artistId: row.id, skipsPlaying: skipsPlaying)
    }
  }

  /// Skips live in this device's journal only, so the toast says so.
  private func forget(_ skip: TasteSummary.Skip) {
    let rows = PlaybackJournal.shared.forgetSkips(songId: skip.songId)
    guard !rows.isEmpty else { return scene.show("Could not undo the skip") }
    summary?.skips.removeAll { $0.id == skip.id }
    scene.show("Skip undone on this \(AppPlatform.deviceName) · \(skip.title)") {
      PlaybackJournal.shared.restoreSkips(rows)
      Task { await reload() }
    }
  }
}

/// A Top row: rank, artist and plays; it opens the artist when the library
/// knows it.
private struct TopRow: View {
  let rank: Int
  let artist: TasteSummary.TopArtist

  @Environment(\.palette) private var palette

  var body: some View {
    if let known = artist.artist {
      NavigationLink(value: Route.artist(known)) { row }.buttonStyle(.plain)
    } else {
      row
    }
  }

  private var row: some View {
    HStack(spacing: 12) {
      Text("\(rank)")
        .font(.rowSubtitle.weight(.semibold).monospacedDigit())
        .foregroundStyle(palette.secondary)
        .frame(minWidth: 20)
      Text(artist.name).font(.rowTitle).lineLimit(1)
      Spacer(minLength: 0)
      Text(counted(artist.plays, "play"))
        .font(.rowSubtitle.monospacedDigit())
        .foregroundStyle(palette.secondary)
    }
    .frame(minHeight: 56)
    .contentShape(Rectangle())
  }
}

/// The Profile segment: the recipe, the sound of the last 60 days and the
/// counts that open the other segments.
private struct TasteProfile: View {
  let summary: TasteSummary
  let likedCount: Int
  let openLiked: () -> Void
  let open: (TasteSegment) -> Void

  @Environment(\.palette) private var palette
  @Environment(\.contentWidth) private var width

  var body: some View {
    // A wide column pairs the cards, each pair as tall as its taller card.
    if PageLayout.isWide(width) {
      VStack(spacing: 16) {
        Columns(spacing: 16) {
          recipeCard(fillsHeight: true)
        } trailing: {
          VarietyCard().tasteCard(fillsHeight: true)
        }
        Columns(ratio: 1.35, spacing: 16) {
          soundCard(isWide: true)
        } trailing: {
          VStack(spacing: 12) {
            HStack(spacing: 12) {
              stats[0]
              stats[1]
            }
            HStack(spacing: 12) {
              stats[2]
              stats[3]
            }
          }
        }
      }
    } else {
      VStack(spacing: 12) {
        recipeCard(fillsHeight: false)
        soundCard(isWide: false)
        VarietyCard().tasteCard(fillsHeight: false)
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12
        ) {
          ForEach(stats.indices, id: \.self) { stats[$0] }
        }
      }
    }
  }

  private func recipeCard(fillsHeight: Bool) -> some View {
    RecipeCard(recipe: summary.recipe, size: summary.recipeSize)
      .tasteCard(fillsHeight: fillsHeight)
      .tourAnchor(.taste)
  }

  private var stats: [StatTile] {
    [
      StatTile(value: likedCount, label: "Liked", color: .liked, action: openLiked),
      StatTile(value: summary.boosted.count, label: "Boosted", color: .warning) {
        open(.boosted)
      },
      StatTile(value: summary.avoided.count, label: "Avoided", color: .destructive) {
        open(.avoided)
      },
      // Skips make a song less likely for a while; nothing is held back.
      StatTile(value: summary.skips.count, label: "Skipped lately", color: palette.secondary) {
        open(.skips)
      },
    ]
  }

  /// The treemap stays narrow in a narrow column; in a wide one it takes the
  /// card's width.
  private func soundCard(isWide: Bool) -> some View {
    VStack(spacing: 10) {
      CardHeader(title: "Your sound", meta: "Last 60 days").padding(.horizontal, 2)
      let artists = Array(summary.top.prefix(5))
      if artists.isEmpty {
        Text("Your sound fills in as you listen.")
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 2)
      } else {
        Treemap(artists: artists)
          .frame(maxWidth: isWide ? nil : 338)
          .frame(height: isWide ? 260 : 220)
      }
    }
    .padding(EdgeInsets(top: 18, leading: 16, bottom: 16, trailing: 16))
    .tasteCard(fillsHeight: isWide)
  }
}

extension View {
  /// A Taste card's platter; beside another card it takes that one's height,
  /// its content at the top.
  fileprivate func tasteCard(fillsHeight: Bool) -> some View {
    frame(maxHeight: fillsHeight ? .infinity : nil, alignment: .top).onPlatter()
  }
}

/// A card's title with its meta on the right: muted, or a chosen value in
/// the accent.
private struct CardHeader: View {
  let title: String
  let meta: String
  var isValue = false

  @Environment(\.palette) private var palette

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(title).font(.sectionTitle)
      Spacer(minLength: 0)
      Text(meta)
        .font(isValue ? .meta.weight(.semibold) : .meta)
        .foregroundStyle(isValue ? palette.accent : palette.secondary)
    }
  }
}

extension MixRanker.Variety {
  fileprivate var title: String { rawValue.capitalized }

  /// What it changes, after `MixRanker.Config(variety:)`.
  fileprivate var detail: String {
    switch self {
    case .familiar: "A heard song rests about a day; fewer picks explore."
    case .balanced: "A heard song rests about 3 days; a sixth of a mix explores."
    case .adventurous: "A heard song rests about a week; a third of a mix explores."
    }
  }
}

/// How far Play Something reaches past the favourites, on a slider with a
/// stop per variety. A watch that follows the phone takes it along.
private struct VarietyCard: View {
  @AppStorage(UserDefaultsKeys.mixVariety) private var variety = UserDefaultsManager.mixVariety

  @Environment(\.palette) private var palette

  private static let stops = MixRanker.Variety.allCases
  private static let knob: CGFloat = 28

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      CardHeader(title: "Mix variety", meta: variety.title, isValue: true)
      VStack(spacing: 6) {
        slider
        labels
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Mix variety")
      .accessibilityValue(variety.title)
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: step(1)
        case .decrement: step(-1)
        @unknown default: break
        }
      }
      Text(variety.detail)
        .font(.meta)
        .foregroundStyle(palette.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(EdgeInsets(top: 18, leading: 16, bottom: 16, trailing: 16))
    .sensoryFeedback(.selection, trigger: variety)
    .onChange(of: variety) { WatchLink.shared.updateWatch() }
  }

  private var index: Int { Self.stops.firstIndex(of: variety) ?? 1 }

  /// The track with the chosen part filled, a dot at each stop still ahead
  /// and the knob; a tap or a drag snaps to the nearest stop.
  private var slider: some View {
    GeometryReader { proxy in
      let inset = Self.knob / 2
      let room = proxy.size.width - Self.knob
      let x = inset + room * CGFloat(index) / CGFloat(Self.stops.count - 1)
      ZStack(alignment: .leading) {
        Capsule().fill(palette.surface2).frame(height: 6).padding(.horizontal, inset - 3)
        Capsule().fill(palette.accent).frame(width: x - inset + 6, height: 6)
          .offset(x: inset - 3)
        ForEach(Self.stops.indices.filter { $0 > index }, id: \.self) { stop in
          Circle()
            .fill(palette.secondary.opacity(0.6))
            .frame(width: 6, height: 6)
            .offset(x: inset - 3 + room * CGFloat(stop) / CGFloat(Self.stops.count - 1))
        }
        Circle()
          .fill(.white)
          .frame(width: Self.knob, height: Self.knob)
          .shadow(color: .black.opacity(0.3), radius: 3, y: 2)
          .offset(x: x - inset)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .onTapGesture { select(at: $0.x, inset: inset, room: room) }
      // Sideways only, so a scroll that starts on the slider still scrolls.
      .gesture(
        DragGesture(minimumDistance: 6).onChanged { drag in
          guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
          select(at: drag.location.x, inset: inset, room: room)
        }
      )
    }
    .frame(height: Self.knob + 8)
  }
  /// The stop nearest to `x` on the track.
  private func select(at x: CGFloat, inset: CGFloat, room: CGFloat) {
    guard room > 0 else { return }
    let position = (x - inset) / room * CGFloat(Self.stops.count - 1)
    select(Self.stops[min(max(Int(position.rounded()), 0), Self.stops.count - 1)])
  }

  private var labels: some View {
    HStack {
      ForEach(Self.stops, id: \.self) { stop in
        let isOn = stop == variety
        Button(stop.title) { select(stop) }
          .buttonStyle(.plain)
          .font(isOn ? .meta.weight(.semibold) : .meta)
          .foregroundStyle(isOn ? palette.text : palette.secondary)
          .frame(
            maxWidth: .infinity,
            alignment: stop == Self.stops.first
              ? .leading : stop == Self.stops.last ? .trailing : .center)
      }
    }
  }

  private func step(_ offset: Int) {
    let stop = min(max(index + offset, 0), Self.stops.count - 1)
    select(Self.stops[stop])
  }

  private func select(_ stop: MixRanker.Variety) {
    guard stop != variety else { return }
    withAnimation(.snappy(duration: 0.25)) { variety = stop }
  }
}

/// The latest mix's picks per kind as a stacked bar with a legend.
private struct RecipeCard: View {
  let recipe: [MixReason.Kind: Int]?
  let size: Int

  @Environment(\.palette) private var palette
  @Environment(\.colorScheme) private var scheme

  /// The shares in the counters' mono face, a size up from `.counter`.
  private static let shareFont = Font.mono(13, relativeTo: .footnote)

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      CardHeader(
        title: "Smart Mix recipe", meta: recipe == nil ? "" : "Last mix · \(counted(size, "song"))")
      if let recipe, size > 0 {
        bar(recipe)
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 18), count: 2), spacing: 10
        ) {
          ForEach(MixReason.Kind.allCases, id: \.self) { kind in
            HStack(spacing: 8) {
              Circle().fill(kind.color(scheme)).frame(width: 8, height: 8)
              Text(label(kind)).font(.rowSubtitle).lineLimit(1)
              Spacer(minLength: 0)
              Text("\(Int((Double(recipe[kind] ?? 0) / Double(size) * 100).rounded()))%")
                .font(Self.shareFont)
                .foregroundStyle(palette.secondary)
            }
          }
        }
      } else {
        Text("Play Something to see what goes into a mix.")
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
      }
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// One segment per kind in the mix, as wide as its share.
  private func bar(_ recipe: [MixReason.Kind: Int]) -> some View {
    let parts = MixReason.Kind.allCases.compactMap { kind in
      recipe[kind].flatMap { $0 > 0 ? (kind, $0) : nil }
    }
    return GeometryReader { proxy in
      let room = proxy.size.width - 3 * CGFloat(parts.count - 1)
      HStack(spacing: 3) {
        ForEach(parts, id: \.0) { kind, count in
          Capsule()
            .fill(kind.color(scheme))
            .frame(width: room * CGFloat(count) / CGFloat(size))
        }
      }
    }
    .frame(height: 10)
  }

  private func label(_ kind: MixReason.Kind) -> String {
    switch kind {
    // The design's "Often played" would claim too much of picks that only
    // fit the listening.
    case .history: "Your plays"
    case .liked: "Liked"
    case .rated: "Rated high"
    case .explore: "Explore"
    }
  }
}

/// The top artists as tiles sized by plays: each takes its share of the
/// room left, cut alternately across and down. Shares follow the square
/// root of the plays, since listening leans on one artist and plain shares
/// would leave the others too thin to read.
private struct Treemap: View {
  let artists: [TasteSummary.TopArtist]

  private static let gap: CGFloat = 4

  var body: some View {
    GeometryReader { proxy in
      let weights = artists.map { Double($0.plays).squareRoot() }
      let frames = Self.layout(weights, in: CGRect(origin: .zero, size: proxy.size))
      ForEach(Array(zip(artists, frames).enumerated()), id: \.element.0.id) { rank, tile in
        let (artist, frame) = tile
        TreemapTile(artist: artist, rank: rank, size: frame.size)
          .frame(width: frame.width, height: frame.height)
          .offset(x: frame.minX, y: frame.minY)
      }
    }
  }

  private static func layout(_ weights: [Double], in rect: CGRect) -> [CGRect] {
    var rest = rect
    var left = weights.reduce(0, +)
    return weights.indices.map { index in
      guard index < weights.count - 1, left > 0 else { return rest }
      let share = weights[index] / left
      left -= weights[index]
      let edge: CGRectEdge = index.isMultiple(of: 2) ? .minXEdge : .minYEdge
      let length = ((edge == .minXEdge ? rest.width : rest.height) - gap) * share
      let (tile, remainder) = rest.divided(atDistance: length, from: edge)
      rest = remainder.divided(atDistance: gap, from: edge).remainder
      return tile
    }
  }
}

/// One artist of Your sound on a quiet wash of the accent, stronger for the
/// more played.
private struct TreemapTile: View {
  let artist: TasteSummary.TopArtist
  let rank: Int
  let size: CGSize

  @Environment(\.palette) private var palette

  /// The accent's share in each tile, by rank, as in the design.
  private static let washes = [0.34, 0.22, 0.16, 0.12, 0.08]

  var body: some View {
    if let known = artist.artist {
      NavigationLink(value: Route.artist(known)) { tile }.buttonStyle(.plain)
    } else {
      tile
    }
  }

  private var tile: some View {
    let tiny = size.height < 50
    let wash = Self.washes[min(rank, Self.washes.count - 1)]
    return VStack(alignment: .leading, spacing: 3) {
      Text(artist.name)
        .font(nameFont(tiny: tiny))
        .lineLimit(tiny ? 1 : 2)
        .allowsTightening(true)
      if !tiny {
        Text(counted(artist.plays, "play"))
          .font(.caption.monospacedDigit())
          .foregroundStyle(palette.secondary)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    .padding(
      tiny
        ? EdgeInsets(top: 0, leading: 8, bottom: 9, trailing: 8)
        : EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10)
    )
    .background(
      palette.surface.mix(with: palette.accent, by: wash),
      in: RoundedRectangle(cornerRadius: 12, style: .continuous)
    )
    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
  }

  /// The brand face, smaller as the tile gets smaller.
  private func nameFont(tiny: Bool) -> Font {
    size.width >= 130
      ? .brand(17, relativeTo: .body)
      : tiny ? .brand(12, relativeTo: .caption) : .brand(13, relativeTo: .footnote)
  }
}

/// A count with its colour bar; a tap opens the list behind it.
private struct StatTile: View {
  let value: Int
  let label: String
  let color: Color
  let action: () -> Void

  @Environment(\.palette) private var palette

  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 8) {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 20, height: 4)
        Text("\(value)").font(.pageTitle.monospacedDigit())
        Text(label)
          .font(.rowSubtitle)
          .foregroundStyle(palette.secondary)
          .lineLimit(1)
          // The narrowest wide column leaves a tile less than its label.
          .minimumScaleFactor(0.8)
      }
      // Fills a tile stretched to the cards beside the stats.
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .padding(16)
      .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}
