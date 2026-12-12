//
//  DuplicateQuestion.swift
//  Ownwave
//

import SwiftUI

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
