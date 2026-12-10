//
//  ScrobbleReceipts.swift
//  Ownwave
//

import Foundation

/// Outbox rows the server accepted, written to a small file before the row is
/// deleted, so a delete that fails to save never sends the listen again, not
/// even after a relaunch. Beside them, in a file of their own, the rows sent
/// without an answer yet, written before each send: the server may have
/// counted those, so the outbox looks for them in its log before sending
/// them again. A file that cannot be written leaves the set in memory, which
/// protects this process only. A mark is cleared after the receipts are
/// written, so a process that ends between the two leaves a row to look up,
/// never one to send blind. Main thread.
final class ScrobbleReceipts {
  struct Receipt: Codable, Hashable {
    /// The outbox row's object id URI, stable across launches.
    let row: String
  }

  static let defaultURL = URL.applicationSupportDirectory
    .appendingPathComponent("scrobble-receipts.json")

  private let file: JSONFile<Set<Receipt>>
  private var receipts: Set<Receipt>
  private let unansweredFile: JSONFile<Set<String>>
  private var unanswered: Set<String>

  /// The unanswered rows are kept in the same folder as `fileURL`.
  init(fileURL: URL = defaultURL) {
    file = JSONFile(fileURL: fileURL, label: "scrobble receipts", empty: [])
    receipts = file.load()
    unansweredFile = JSONFile(
      fileURL: fileURL.deletingLastPathComponent()
        .appendingPathComponent("scrobble-unanswered.json"),
      label: "unanswered scrobbles", empty: [])
    unanswered = unansweredFile.load()
  }

  func contains(_ receipt: Receipt) -> Bool {
    receipts.contains(receipt)
  }

  /// The row was delivered, so it is in doubt no longer once its receipt is
  /// on disk.
  func insert(_ receipt: Receipt) {
    if receipts.insert(receipt).inserted, !save() { return }
    clearUnanswered(receipt)
  }

  /// The row is gone.
  func remove(_ receipt: Receipt) {
    if receipts.remove(receipt) != nil { save() }
    clearUnanswered(receipt)
  }

  /// The row goes out; until an answer comes it may be counted.
  func markUnanswered(_ receipt: Receipt) {
    guard unanswered.insert(receipt.row).inserted else { return }
    unansweredFile.save(unanswered)
  }

  /// The row is in doubt no longer.
  func clearUnanswered(_ receipt: Receipt) {
    guard unanswered.remove(receipt.row) != nil else { return }
    unansweredFile.save(unanswered)
  }

  func isUnanswered(_ receipt: Receipt) -> Bool {
    unanswered.contains(receipt.row)
  }

  /// Drops what is kept for rows that are gone.
  func keep(rows: Set<String>) {
    let kept = receipts.filter { rows.contains($0.row) }
    if kept.count != receipts.count {
      receipts = kept
      save()
    }
    let stillUnanswered = unanswered.intersection(rows)
    if stillUnanswered.count != unanswered.count {
      unanswered = stillUnanswered
      unansweredFile.save(unanswered)
    }
  }

  func removeAll() {
    if !receipts.isEmpty {
      receipts = []
      save()
    }
    guard !unanswered.isEmpty else { return }
    unanswered = []
    unansweredFile.save(unanswered)
  }

  @discardableResult
  private func save() -> Bool {
    file.save(receipts)
  }
}
