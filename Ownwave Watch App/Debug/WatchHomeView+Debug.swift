//
//  WatchHomeView+Debug.swift
//  Ownwave Watch App
//

import SwiftUI

#if DEBUG
  // Simulator verification only. FLO_DEBUG_FETCH_ALBUMS=1 loads the album list
  // two seconds after launch, =now right away (racing the launch re-login), and
  // logs what the request log recorded.
  extension WatchHomeView {
    func runDebugFetchAlbums() async {
      let mode = ProcessInfo.processInfo.environment["FLO_DEBUG_FETCH_ALBUMS"]
      guard mode == "1" || mode == "now" else { return }
      if mode == "1" { try? await Task.sleep(nanoseconds: 2_000_000_000) }
      albumViewModel.fetch(.albums)
      try? await Task.sleep(nanoseconds: 20_000_000_000)
      let entries = RequestLog.shared.entries
      debugLog("request log: \(entries.count) entries")
      for entry in entries.reversed() {
        debugLog(
          "  \(entry.text) status=\(entry.status.map(String.init) ?? "-") retries=\(entry.retries) error=\(entry.error ?? "-")"
        )
      }
    }
  }

  /// `variable`=<anchor> scrolls the view marked `debugAnchor(<anchor>)` to
  /// `position` on the screen, the bottom by default, five seconds after the
  /// view appears: FLO_DEBUG_HOME_SCROLL=card|pinned|recent|library|settings,
  /// FLO_DEBUG_SETTINGS_SCROLL=syncPlaylists, FLO_DEBUG_DETAIL_SCROLL=actions
  /// or disc<N> (an album's disc heading), FLO_DEBUG_DOWNLOADS_SCROLL=albums,
  /// FLO_DEBUG_QUEUE_SCROLL=clear.
  struct DebugScroll: ViewModifier {
    let variable: String
    var position: UnitPoint = .bottom

    func body(content: Content) -> some View {
      ScrollViewReader { proxy in
        content.task {
          guard let anchor = ProcessInfo.processInfo.environment[variable] else { return }
          try? await Task.sleep(for: .seconds(5))
          proxy.scrollTo(anchor, anchor: position)
          debugLog("scroll hook: \(anchor)")
        }
      }
    }
  }
#endif

extension View {
  /// A view the FLO_DEBUG_*_SCROLL hooks scroll to (`DebugScroll`); nothing
  /// in other builds. Kept beside the hooks, so removing them finds its
  /// callers.
  func debugAnchor(_ name: String) -> some View {
    #if DEBUG
      id(name)
    #else
      self
    #endif
  }
}
