//
//  CoverColumn.swift
//  Ownwave
//

import SwiftUI

/// The cover over the song's controls in a column as wide as the cover. The
/// cover takes the height the controls leave, up to its largest side, so a
/// short window shrinks it before any control clips; the controls keep a
/// narrow column's width at least.
struct CoverColumn: Layout {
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
