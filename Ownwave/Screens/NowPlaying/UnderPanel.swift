//
//  UnderPanel.swift
//  Ownwave
//

import SwiftUI

/// Up Next under the player: the next few songs, or, open, the whole queue
/// over the player's lower part. A tap or a pull up opens it; a tap on its
/// header, a pull down there or at the list's top, and a tap outside close
/// it.
struct UnderPanel: View {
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
struct PanelTitle: View {
  let detail: String

  @Environment(\.palette) private var palette

  var body: some View {
    Text("Up Next").font(.sectionTitle)
    Spacer(minLength: 8)
    Text(detail).font(.meta).foregroundStyle(palette.secondary).lineLimit(1)
  }
}

/// The Up Next panel's measures.
enum UpNextPanel {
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
  func upNextPanel() -> some View { modifier(UpNextPanelGlass()) }
}
