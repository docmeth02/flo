//
//  WatchLinkProtocol.swift
//  Ownwave
//

import Foundation
import WatchConnectivity

/// What the iPhone and the watch tell each other over WatchConnectivity. Each
/// payload travels as JSON under one key, so neither side handles loose
/// dictionaries.
enum Link {
  /// A sign-in and a `play` go by `sendMessage` only: they need the other app
  /// running, and the system never keeps a password around for later. Only a
  /// handoff's result may be queued for a later delivery.
  enum Message: Codable, Equatable {
    case signIn(SignIn)
    case signInFailed(String)
    /// Playback moving to the other device; it answers with a `Reply`.
    case play(Handoff)
    /// How the start of a handoff went, once that is known.
    case handoffResult(id: UUID, result: HandoffResult)
  }

  /// The queue the sending device was playing, for the other one to take over.
  struct Handoff: Codable, Equatable {
    let id: UUID
    /// The sender's account; another one's queue is not taken.
    let accountKey: String
    let snapshot: QueueSnapshot
  }

  enum HandoffResult: Codable, Equatable {
    /// Playing on the receiver: the sender pauses.
    case started
    /// Queued on the receiver, paused: it could not start the audio.
    case ready
    case failed(String)
  }

  /// The encoded size a handoff's snapshot keeps under; the system's limit
  /// for a message is not documented.
  static let handoffBudget = 48_000

  /// The other device, as the texts about it name it.
  enum Peer {
    case iPhone, watch

    /// "the watch", "your iPhone", inside a sentence.
    var name: String {
      switch self {
      case .iPhone: "your iPhone"
      case .watch: "the watch"
      }
    }

    /// "The watch", "Your iPhone", at the start of one.
    var title: String {
      switch self {
      case .iPhone: "Your iPhone"
      case .watch: "The watch"
      }
    }
  }

  struct SignIn: Codable, Equatable {
    let server: String
    let user: String
    let password: String
    /// The phone's account, so a watch signed in to it says so.
    let accountKey: String
  }

  /// The immediate answer to a sign-in or a handoff. A sign-in's outcome
  /// follows as the watch's next state or a `signInFailed` message, a
  /// handoff's as a `handoffResult`.
  enum Reply: Codable, Equatable {
    case accepted
    case alreadySignedIn
    case otherAccount(user: String, host: String)
    /// The handed-over song can neither play from the device nor stream.
    case unavailable
    case notSignedIn
  }

  /// Why `peer` is of no use to this account. Without a user or host it
  /// could tell, the account goes unnamed.
  static func otherAccountMessage(user: String, host: String, on peer: Peer = .watch) -> String {
    guard !user.isEmpty, !host.isEmpty else {
      return "\(peer.title) is signed in to another account. Log out there first."
    }
    return "\(peer.title) is signed in as \(user) on \(host). Log out there first."
  }

  /// What a watch does with the phone's sign-in request when it gets to it.
  enum SignInAnswer: Equatable {
    /// Signed out, it signs in with what the phone sent.
    case signIn
    /// It keeps its login; `error` is what the phone hears, nil when the
    /// login is the phone's account.
    case finished(error: String?)
  }

  /// Signed in meanwhile, the watch keeps its login, and its state tells the
  /// phone; signed in to another account, the phone hears why, as it would
  /// have at once. A login the Keychain would not read is kept too, and has
  /// no account to name. `account` is asked only for another account's name.
  static func signInAnswer(
    to request: SignIn, isLoggedIn: Bool, accountKey: String?,
    account: @autoclosure () -> WatchState.Account?
  ) -> SignInAnswer {
    guard isLoggedIn else { return .signIn }
    guard let accountKey else {
      return .finished(error: "The watch cannot read its login right now. Try again later.")
    }
    guard accountKey != request.accountKey else { return .finished(error: nil) }
    let account = account()
    return .finished(
      error: otherAccountMessage(user: account?.user ?? "", host: account?.host ?? ""))
  }

  /// A send's progress, 0 to 1: each of its `songs` counts once downloaded
  /// and once transferred, by the bytes sent. `downloading` songs are still
  /// to come from the server and `unsent` holds, for each song handed to the
  /// system, the share not yet transferred. Nil when nothing downloads or
  /// transfers any more: the send is over.
  static func sendProgress(songs: Int, downloading: Int, unsent: [Double]) -> Double? {
    guard downloading + unsent.count > 0 else { return nil }
    return (Double(2 * songs - 2 * downloading) - unsent.reduce(0, +)) / Double(2 * songs)
  }

  /// The songs the watch still expects from the phone, per collection: what
  /// the phone is `sending` less the songs `here`, the files a collection
  /// has on the watch. A collection with all its songs drops out.
  static func incoming(sending: [String: Int], here: (String) -> Int) -> [String: Int] {
    sending.reduce(into: [:]) { left, album in
      let here = here(album.key)
      if album.value > here { left[album.key] = album.value - here }
    }
  }

  /// What the sender of a handoff says when the other device did not take
  /// over; nil for an answer that took it.
  static func handoffMessage(_ reply: Reply?, peer: Peer) -> String? {
    switch reply {
    case .accepted: nil
    case .unavailable: "The song cannot play on \(peer.name) right now."
    case .notSignedIn: "Sign in to Ownwave on \(peer.name) first."
    case .otherAccount(let user, let host): otherAccountMessage(user: user, host: host, on: peer)
    case .alreadySignedIn, nil: "\(peer.title) did not answer."
    }
  }

  /// The phone's application context: the settings the watch follows while
  /// `share` is on, and the albums on their way.
  struct PhoneState: Codable, Equatable {
    let share: Bool
    /// The phone's cellular limit; the watch streams on its own link.
    let streamingBitRate: String
    let downloadBitRate: String
    let keepPlaying: Bool
    /// Nil from a phone before build 43.
    var downloadOverCellular: Bool? = nil
    /// A `MixRanker.Variety`; nil from a phone before build 47.
    var mixVariety: String? = nil
    /// "Why this song"; nil from a phone before build 48.
    var showMixReasons: Bool? = nil
    /// The phone takes and sends handoffs; nil from a phone before build 51.
    var handoff: Bool? = nil
    /// "Sync queue"; nil from a phone before build 51.
    var syncQueue: Bool? = nil
    /// "Sync playlists", under the name it was first sent with; nil from a
    /// phone before smart playlists.
    var syncSmartPlaylists: Bool? = nil
    /// "Normalize volume"; nil from a phone before build 59.
    var normalizeVolume: Bool? = nil
    /// "Volume boost" in dB; nil from a phone before build 61.
    var volumeBoost: Int? = nil
    /// The songs of each album the phone is sending; an album it gave up on
    /// drops out.
    var sending: [String: Int] = [:]
  }

  /// The watch's application context.
  struct WatchState: Codable, Equatable {
    struct Account: Codable, Equatable {
      let user: String
      let host: String
      let key: String
    }

    struct Collection: Codable, Equatable, Identifiable {
      let id: String
      let name: String
      let songs: Int
      /// Nil when its songs came at different bitrates.
      let kbps: Int?
      /// Songs the watch is still downloading itself; nil when none.
      var downloading: Int? = nil
    }

    var account: Account?
    var downloadBitRate = TranscodingSettings.defaultBitRate
    var collections: [Collection] = []
    /// Songs still expected from the phone, per collection.
    var incoming: [String: Int] = [:]
    var musicBytes: Int64 = 0
    var freeBytes: Int64 = 0
    /// The watch takes and sends handoffs; nil from a watch before build 51.
    var handoff: Bool? = nil

    /// Whether the collection is on the watch with at least `songs` songs.
    /// A partly arrived album is not: it may be sent again, and the songs
    /// already there are simply replaced.
    func holds(_ collectionId: String, songs: Int) -> Bool {
      collections.first { $0.id == collectionId }.map { $0.songs >= songs } ?? false
    }
  }

  /// The metadata of a file sent to the watch.
  struct FileInfo: Codable, Equatable {
    enum Kind: String, Codable { case song, cover }

    let kind: Kind
    let accountKey: String
    let collectionId: String
    /// The songs the whole send brings, for the phone's progress after a
    /// relaunch.
    let songCount: Int
    /// Without its songs.
    let album: Album
    let song: Song?
    let suffix: String
    let kbps: Int
  }

  private static let key = "payload"

  static func encode(_ value: some Encodable) -> [String: Any] {
    guard let data = try? JSONEncoder().encode(value) else { return [:] }
    return [key: data]
  }

  static func decode<T: Decodable>(_ type: T.Type, from dictionary: [String: Any]) -> T? {
    guard let data = dictionary[key] as? Data else { return nil }
    return try? JSONDecoder().decode(type, from: data)
  }
}

extension WCSession {
  /// Sends `message` to the other app, which must be reachable, and returns
  /// its reply; nil for one this build cannot read.
  func request(_ message: Link.Message) async throws -> Link.Reply? {
    try await withCheckedThrowingContinuation { continuation in
      sendMessage(Link.encode(message)) { reply in
        continuation.resume(returning: Link.decode(Link.Reply.self, from: reply))
      } errorHandler: {
        continuation.resume(throwing: $0)
      }
    }
  }

  /// Sends `message` without waiting for an answer; a failure is noted.
  func post(_ message: Link.Message) {
    sendMessage(Link.encode(message), replyHandler: nil) { error in
      RequestLog.shared.note("link: message not sent: \(error.localizedDescription)")
    }
  }

  /// Sends `message` now when the other app is reachable, else, or when
  /// that fails, queues it for the other app's next run
  /// (`didReceiveUserInfo`); the receiver must take a copy that arrives
  /// twice once.
  func deliver(_ message: Link.Message) {
    guard activationState == .activated else { return }
    let payload = Link.encode(message)
    guard isReachable else {
      transferUserInfo(payload)
      return
    }
    sendMessage(payload, replyHandler: nil) { error in
      RequestLog.shared.note("link: message queued: \(error.localizedDescription)")
      self.transferUserInfo(payload)
    }
  }
}
