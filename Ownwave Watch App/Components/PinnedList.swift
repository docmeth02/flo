//
//  PinnedList.swift
//  Ownwave Watch App
//

import SwiftUI

/// List sections for a library list with pins: the pinned items under
/// "Pinned", then every item, the pinned ones again in their place, under
/// `allLabel`. Without pins only the full list shows.
struct PinnedList<Item: Identifiable, Rows: View>: View where Item.ID == String {
  @EnvironmentObject private var pinStore: PinStore

  let items: [Item]
  let kind: PinStore.Kind
  /// Nil when the full list brings sections of its own.
  var allLabel: String?
  /// The rows of `items`; `isPinnedPart` for the pinned ones on top, which
  /// sit in a section already.
  @ViewBuilder let rows: (_ items: [Item], _ isPinnedPart: Bool) -> Rows

  var body: some View {
    // A pinned item gone from the library leaves no empty section.
    let ids = pinStore.pinned(kind)
    let pinned = items.filter { ids.contains($0.id) }
    if pinned.isEmpty {
      rows(items, false)
    } else {
      Section {
        rows(pinned, true)
      } header: {
        SectionHeader("Pinned")
      }
      if let allLabel {
        Section {
          rows(items, false)
        } header: {
          SectionHeader(allLabel)
        }
      } else {
        rows(items, false)
      }
    }
  }
}

/// `row` for each item, each its own list row, joined on one platter.
struct JoinedRows<Item: Identifiable, Row: View>: View {
  let items: [Item]
  @ViewBuilder let row: (Item) -> Row

  var body: some View {
    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
      row(item).joinedRow(RowPosition(index: index, count: items.count))
    }
  }
}

/// An album, artist, playlist or song on a joined platter: its cover or
/// glyph, the name on up to two lines, a meta line, and the pin of a pinned
/// item. A tap runs `open`, a hold opens its menu.
struct LibraryRow: View {
  @EnvironmentObject private var pinStore: PinStore

  let target: MenuTarget
  /// For a row that opens a list of its own, such as a playlist.
  var showsChevron = false
  @Binding var menu: MenuTarget?
  let open: () -> Void

  private var isPinned: Bool {
    pinStore.isPinned(target)
  }

  var body: some View {
    CoverRow(
      tile: CoverTile(target), title: target.title, subtitle: target.rowSubtitle,
      mark: target.rowMark, titleLineLimit: 2, tileSize: WatchLayout.smallThumbnail
    ) {
      if isPinned {
        PinGlyph()
      } else if showsChevron {
        Chevron()
      }
    }
    .holdable(onTap: open, onHold: { menu = target })
  }
}

extension MenuTarget {
  /// The line under the item's name in a library row: a playlist's counts.
  var rowSubtitle: String {
    if case .playlist(let playlist) = self { playlist.rowLine } else { subtitle }
  }

  /// The glyph before `rowSubtitle`: a smart playlist's mark.
  var rowMark: String? {
    if case .playlist(let playlist) = self { playlist.rowMark } else { nil }
  }
}

extension Playlist {
  /// "3 songs · 16 min" for a playlist's row; a smart one's reads "25 songs"
  /// after its mark, which stands for "Smart": the row has no room for both
  /// and the length.
  var rowLine: String {
    isSmart ? Self.smartLine(songs: songCount) : songsAndLength(songCount, seconds: duration)
  }

  /// "25 songs" for the line after a smart playlist's mark, or "Smart
  /// playlist" while the count is unknown.
  static func smartLine(songs: Int) -> String {
    songs > 0 ? counted(songs, "song") : "Smart playlist"
  }

  /// The glyph before `rowLine`: a smart playlist's mark.
  var rowMark: String? { isSmart ? Glyph.smartPlaylist : nil }
}

/// The trailing mark of a pinned row.
struct PinGlyph: View {
  var body: some View {
    Image(systemName: "pin.fill")
      .font(.system(size: 13))
      .foregroundStyle(Dusk.fill)
      .accessibilityLabel("Pinned")
  }
}
