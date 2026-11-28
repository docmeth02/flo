//
//  Layout.swift
//  Ownwave
//

import SwiftUI

extension EnvironmentValues {
  /// The width of the column a screen is laid out in, measured by its
  /// stack; zero until measured. Screens follow it, never the device or its
  /// orientation.
  @Entry var contentWidth: CGFloat = 0
}

/// The one breakpoint: an iPad's column, not a phone's, gets the wide
/// layouts.
enum PageLayout {
  static let wideWidth: CGFloat = 700

  static func isWide(_ width: CGFloat) -> Bool { width >= wideWidth }

  /// The page's side margin.
  static func margin(_ width: CGFloat) -> CGFloat { isWide(width) ? 32 : 16 }
}

extension View {
  /// Measures this view's width and hands it down as `contentWidth`.
  func measuresContentWidth() -> some View { modifier(MeasuresContentWidth()) }

  /// The page's side margins: 16 pt, or 32 pt in a wide column. With
  /// `outset`, pulls a horizontal scroller out over them to the column's
  /// edges, its content keeping them.
  func pageMargins(outset: Bool = false) -> some View { modifier(PageMargins(outset: outset)) }

  /// A tab's root screen, which draws its own title. Its navigation bar is
  /// hidden in a compact window; in a regular one it stays, empty, since the
  /// tab bar at the top sits in it and the screen has to start below.
  func tabRootNavigationBar() -> some View { modifier(TabRootNavigationBar()) }
}

private struct TabRootNavigationBar: ViewModifier {
  @Environment(\.horizontalSizeClass) private var sizeClass

  func body(content: Content) -> some View {
    content.toolbar(sizeClass == .regular ? .visible : .hidden, for: .navigationBar)
  }
}

private struct MeasuresContentWidth: ViewModifier {
  @State private var width: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .environment(\.contentWidth, width)
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        width = $0
      }
  }
}

private struct PageMargins: ViewModifier {
  let outset: Bool

  @Environment(\.contentWidth) private var width

  func body(content: Content) -> some View {
    let margin = PageLayout.margin(width)
    content.padding(.horizontal, outset ? -margin : margin)
  }
}

/// Two views side by side from the breakpoint on, the leading one `ratio`
/// times as wide as the trailing one, given the same height; below it, one
/// over the other.
struct Columns<Leading: View, Trailing: View>: View {
  /// The leading column's width over the trailing one's: 1.7 for 1.7 : 1.
  var ratio: CGFloat = 1
  var spacing: CGFloat = 16
  @ViewBuilder var leading: Leading
  @ViewBuilder var trailing: Trailing

  @Environment(\.contentWidth) private var width

  var body: some View {
    if PageLayout.isWide(width) {
      Split(ratio: ratio, spacing: spacing) {
        leading
        trailing
      }
    } else {
      VStack(spacing: spacing) {
        leading
        trailing
      }
    }
  }
}

/// Lays out two subviews by `ratio` across the offered width, at the
/// taller one's height.
private struct Split: Layout {
  let ratio: CGFloat
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.replacingUnspecifiedDimensions().width
    let height = zip(subviews, widths(width)).map {
      $0.sizeThatFits(ProposedViewSize(width: $1, height: proposal.height)).height
    }.max()
    return CGSize(width: width, height: height ?? 0)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    var x = bounds.minX
    for (subview, width) in zip(subviews, widths(bounds.width)) {
      subview.place(
        at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
        proposal: ProposedViewSize(width: width, height: bounds.height))
      x += width + spacing
    }
  }

  private func widths(_ total: CGFloat) -> [CGFloat] {
    let leading = (total - spacing) * ratio / (ratio + 1)
    return [leading, total - spacing - leading]
  }
}
