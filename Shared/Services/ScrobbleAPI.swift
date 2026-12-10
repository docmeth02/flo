//
//  ScrobbleAPI.swift
//  Ownwave
//

import Alamofire
import Foundation

/// A playback state as OpenSubsonic's reportPlayback takes it.
enum PlaybackReportState: String {
  case starting, playing, paused, stopped
}

class ScrobbleAPI {
  static let shared: ScrobbleAPI = ScrobbleAPI()

  /// A counted listen, sent as a form body: a GET is a request HTTP lets a
  /// client send again by itself when a reused connection drops before the
  /// answer, a POST is not.
  private struct Submission: Encodable, Sendable {
    let id: String
    /// Unix milliseconds.
    let time: Int64
    let submission = "true"
  }

  /// Tells the server's now playing list that the song started, with a
  /// scrobble that counts nothing; for servers without reportPlayback.
  func nowPlaying(songId: String) async throws {
    try await APIManager.shared.subsonicAction(
      endpoint: API.SubsonicEndpoint.scrobble,
      parameters: ["submission": "false", "id": songId])
  }

  /// Counts a play of the song heard at `time`.
  func submit(songId: String, time: Date) async throws {
    let response: DataResponse<SubsonicEnvelope<BasicResponse>, AFError> =
      await APIManager.shared.subsonicPost(
        endpoint: API.SubsonicEndpoint.scrobble,
        form: Submission(id: songId, time: Int64(time.timeIntervalSince1970 * 1000)))
    if let failure = try response.result.get().failure { throw failure }
  }

  /// Tells the server where playback of a song stands, for its now playing
  /// list. Plays are counted by scrobbles alone, so the report never counts one.
  func reportPlayback(mediaId: String, positionMs: Int, state: PlaybackReportState) async throws {
    let params: [String: Any] = [
      "mediaId": mediaId, "mediaType": "song", "positionMs": positionMs,
      "state": state.rawValue, "ignoreScrobble": "true",
    ]
    #if DEBUG
      debugLogReport(params)
    #endif

    try await APIManager.shared.subsonicAction(
      endpoint: API.SubsonicEndpoint.reportPlayback, parameters: params)
  }

  /// Whether a failed scrobble, star or rating edit can never succeed and
  /// should be dropped instead of retried: the server says the item is gone or
  /// the request lacks a parameter. Navidrome answers those with HTTP 200 and a
  /// Subsonic code, so an HTTP error status comes from something in front of it
  /// (a proxy during an upgrade) and stays queued, like offline and timeouts.
  func isPermanentFailure(_ error: Error) -> Bool {
    guard let subsonicError = error as? SubsonicError else { return false }
    // 10: required parameter missing, 70: requested data not found
    return subsonicError.code == 10 || subsonicError.code == 70
  }
}
