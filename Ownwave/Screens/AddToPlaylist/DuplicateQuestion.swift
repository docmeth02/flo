//
//  DuplicateQuestion.swift
//  Ownwave
//

import SwiftUI

/// What adding songs to a playlist that holds some of them already asks:
/// whether to add a song again, or of several only the new ones or all.
struct DuplicateQuestion {
  struct Choice {
    let label: String
    let songs: [Song]
  }

  let title: String
  let message: String
  let choices: [Choice]

  /// Nil when the playlist holds none of `songs`: songs that only repeat
  /// among themselves, as a queue's can, go in as they are, and so do they
  /// among the new ones offered here. `name` is the playlist's; a draft may
  /// have none yet.
  init?(adding songs: [Song], to held: [Song], named name: String? = nil) {
    let heldIds = Set(held.map(\.playbackID))
    let new = songs.filter { !heldIds.contains($0.playbackID) }
    let present = songs.count - new.count
    guard present > 0 else { return nil }
    title = name.map { "Already in “\($0)”" } ?? "Already in this playlist"
    if songs.count == 1, let song = songs.first {
      message = "“\(song.title)” is already in this playlist."
      choices = [Choice(label: "Add Anyway", songs: songs)]
    } else if new.isEmpty {
      message = "All \(songs.count) songs are already in this playlist."
      choices = [Choice(label: "Add All \(songs.count)", songs: songs)]
    } else {
      message =
        "\(present) of these \(songs.count) songs \(present == 1 ? "is" : "are") already in "
        + "this playlist."
      choices = [
        Choice(label: "Add \(counted(new.count, "New Song"))", songs: new),
        Choice(label: "Add All \(songs.count)", songs: songs),
      ]
    }
  }
}

extension View {
  /// Asks `question` and hands the songs of the choice taken to `add`;
  /// Cancel adds nothing.
  func asking(_ question: Binding<DuplicateQuestion?>, add: @escaping ([Song]) -> Void)
    -> some View
  {
    modifier(DuplicateAlert(question: question, add: add))
  }
}

private struct DuplicateAlert: ViewModifier {
  @Binding var question: DuplicateQuestion?
  let add: ([Song]) -> Void
  /// The title last asked, shown while the alert closes.
  @State private var title = ""

  func body(content: Content) -> some View {
    content
      .alert(
        question?.title ?? title,
        isPresented: Binding {
          question != nil
        } set: {
          if !$0 { question = nil }
        },
        presenting: question
      ) { asked in
        ForEach(asked.choices, id: \.label) { choice in
          Button(choice.label) { add(choice.songs) }
        }
        Button("Cancel", role: .cancel) {}
      } message: { asked in
        Text(asked.message)
      }
      .onChange(of: question?.title) { _, asked in
        if let asked { title = asked }
      }
  }
}
