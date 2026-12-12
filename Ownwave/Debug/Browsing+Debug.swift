//
//  Browsing+Debug.swift
//  Ownwave
//

#if DEBUG
  import SwiftUI

  // Simulator verification only, for screenshots of the browsing screens.
  // FLO_DEBUG_DOWNLOADS=cached opens the cached songs from Library >
  // Downloads, which have no route of their own; with an empty stream cache
  // the list shows the first songs of the song library instead, so it can
  // be shot without playing anything.
  extension View {
    func debugOpensCached(_ cached: [Song], @ViewBuilder list: @escaping ([Song]) -> some View)
      -> some View
    {
      modifier(DebugOpensCached(cached: cached, list: list))
    }
  }

  // FLO_DEBUG_SHOWN_MARKS=liked|boosted|avoided|none, or several joined by
  // commas, draws those marks on every song row whatever the songs' are, so
  // each can be shot without liking or rating anything on the account.
  extension SongMarks {
    static let debugShown: [SongMark]? = ProcessInfo.processInfo.environment[
      "FLO_DEBUG_SHOWN_MARKS"
    ].map { value in
      SongMark.allCases.filter {
        value.split(separator: ",").contains(Substring($0.title.lowercased()))
      }
    }
  }

  // FLO_DEBUG_SHOWN_LIKE=1|0 draws an album header's heart filled or empty,
  // whatever the album's like, without liking anything on the account.
  extension CollectionActions {
    static let debugShownLiked = ProcessInfo.processInfo.environment["FLO_DEBUG_SHOWN_LIKE"]
      .map { $0 == "1" }
  }

  private struct DebugOpensCached<List: View>: ViewModifier {
    let cached: [Song]
    let list: ([Song]) -> List

    @State private var songs: [Song]?

    func body(content: Content) -> some View {
      content
        .navigationDestination(item: $songs, destination: list)
        .task {
          guard ProcessInfo.processInfo.environment["FLO_DEBUG_DOWNLOADS"] == "cached" else {
            return
          }
          // After the chip's load has read the cache.
          try? await Task.sleep(for: .seconds(1))
          let library = await SmartPlaybackService.shared.searchableSongs()
          songs = cached.isEmpty ? Array(library.prefix(12)) : cached
          debugLog("cached songs hook: \(cached.isEmpty ? "library stand-in" : "cache")")
        }
    }
  }
#endif
