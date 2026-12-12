//
//  APIManager.swift
//  Ownwave
//

import Alamofire
import Foundation

class APIManager {
  static let shared = APIManager()

  private(set) var session: Alamofire.Session

  private init() {
    session = Self.createSession()
  }

  private static func createSession() -> Session {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 30
    // Requests carry the password, tokens and Subsonic t=/s= credentials,
    // which an on-disk HTTP cache would keep in plain text.
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData

    return Alamofire.Session(
      configuration: configuration, interceptor: NDSessionInterceptor(),
      eventMonitors: [RequestLog.shared.monitor])
  }

  // Requests outlive the task awaiting them: a view's task ends when the
  // view goes, and the answer still counts. The stream decision is the one
  // exception (StreamSources caches its task and cancels it on logout).
  func ndRequest<T: Decodable>(
    endpoint: String, parameters: Parameters?
  ) async -> DataResponse<T, AFError> {
    await nd(endpoint) {
      session.request($0, parameters: parameters, headers: $1)
    } serialize: {
      $0.serializingDecodable(T.self, automaticallyCancelling: false)
    }
  }

  /// A change sent to Navidrome's own API, with a JSON body when given; the
  /// answer's data, which a delete leaves empty. Like the reads it runs to
  /// its end when the task awaiting it is cancelled.
  @discardableResult
  func ndWrite(_ method: HTTPMethod, endpoint: String, body: JSONValue? = nil) async throws -> Data
  {
    let response = await nd(endpoint) { url, headers in
      if let body {
        session.request(
          url, method: method, parameters: body, encoder: JSONParameterEncoder.default,
          headers: headers)
      } else {
        session.request(url, method: method, headers: headers)
      }
    } serialize: {
      $0.serializingData(automaticallyCancelling: false, emptyResponseCodes: [200, 204, 205])
    }
    return try response.result.get()
  }

  /// A call to Navidrome's own API with the session's token, which the
  /// server may answer with a renewed one.
  private func nd<Value>(
    _ endpoint: String, request: (String, HTTPHeaders) -> DataRequest,
    serialize: (DataRequest) -> DataTask<Value>
  ) async -> DataResponse<Value, AFError> {
    guard !UserDefaultsManager.serverBaseURL.isEmpty else { return Self.signedOut() }
    let authSession = AuthService.shared.sessionSnapshot()
    let url = "\(UserDefaultsManager.serverBaseURL)\(endpoint)"
    let headers: HTTPHeaders = [API.ndAuthHeader: "Bearer \(authSession.ndToken)"]

    let response = await serialize(request(url, headers).validate(statusCode: 200..<300)).response
    if response.error == nil,
      let refreshed = response.response?.value(forHTTPHeaderField: "X-Nd-Authorization")
    {
      AuthService.shared.adoptRefreshedToken(refreshed, from: authSession)
    }
    ConnectivityMonitor.shared.record(
      response: response.response, error: response.error?.underlyingError)
    return response
  }

  func subsonicRequest<T: Decodable>(
    endpoint: String, parameters: Parameters?
  ) async -> DataResponse<T, AFError> {
    await subsonic(endpoint) { session.request($0, parameters: parameters) }
  }

  /// A Subsonic call whose parameters go in the body in the order `form`
  /// declares them, so a list of ids keeps its order and is not bound by
  /// the length of a URL.
  func subsonicPost<T: Decodable>(
    endpoint: String, form: some Encodable & Sendable
  ) async -> DataResponse<T, AFError> {
    await subsonic(endpoint) {
      session.request($0, method: .post, parameters: form, encoder: .inOrder)
    }
  }

  private func subsonic<T: Decodable>(
    _ endpoint: String, request: (String) -> DataRequest
  ) async -> DataResponse<T, AFError> {
    guard !UserDefaultsManager.serverBaseURL.isEmpty else { return Self.signedOut() }
    let authSession = AuthService.shared.sessionSnapshot()
    let url =
      "\(UserDefaultsManager.serverBaseURL)\(endpoint)\(authSession.subsonicCredentials)"

    let response = await request(url)
      .validate(statusCode: 200..<300)
      .serializingDecodable(T.self, automaticallyCancelling: false).response
    Self.notifyIfSessionExpired(
      response: response.response, error: response.error, authSession: authSession)
    ConnectivityMonitor.shared.record(
      response: response.response, error: response.error?.underlyingError)
    return response
  }

  /// A request whose task started after a logout: it asks nothing and leaves
  /// no verdict on the server's reachability.
  private static func signedOut<T>() -> DataResponse<T, AFError> {
    DataResponse(
      request: nil, response: nil, data: nil, metrics: nil, serializationDuration: 0,
      result: .failure(.explicitlyCancelled))
  }

  /// A Subsonic call without payload. Subsonic reports failures with HTTP
  /// 200, so only a body whose status is "ok" counts as success.
  func subsonicAction(endpoint: String, parameters: Parameters?) async throws {
    try Self.accepted(await subsonicRequest(endpoint: endpoint, parameters: parameters))
  }

  /// `subsonicAction` as a form post (`subsonicPost`).
  func subsonicPostAction(endpoint: String, form: some Encodable & Sendable) async throws {
    try Self.accepted(await subsonicPost(endpoint: endpoint, form: form))
  }

  /// Throws the request's failure, else the one its answer reports.
  private static func accepted(
    _ response: DataResponse<SubsonicEnvelope<BasicResponse>, AFError>
  ) throws {
    if let failure = try response.result.get().failure { throw failure }
  }

  /// Downloads to a temporary file. A Subsonic error body, which arrives with
  /// status 200, or an empty file fails like an HTTP error. Cancelling the
  /// awaiting task cancels the download.
  func subsonicDownload(
    endpoint: String, parameters: Parameters?, allowsCellular: Bool = true
  ) async throws -> URL {
    let url =
      "\(UserDefaultsManager.serverBaseURL)\(endpoint)\(AuthService.shared.sessionSnapshot().subsonicCredentials)"

    let response = await session.download(
      url, parameters: parameters,
      requestModifier: {
        $0.timeoutInterval = 60
        $0.allowsCellularAccess = allowsCellular
      }
    )
    .validate { _, response, fileURL in
      let bytes = fileURL.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
      let (failure, code) = DownloadFailure.check(
        response, file: fileURL, bytes: Int64(bytes ?? 0))
      guard failure == nil else {
        return .failure(SubsonicError(code: code ?? 0, message: "no file in the response"))
      }
      return .success(())
    }
    .serializingDownloadedFileURL().response

    do {
      return try response.result.get()
    } catch {
      // A rejected body would otherwise stay in the temporary folder.
      if let file = response.fileURL { try? FileManager.default.removeItem(at: file) }
      throw error
    }
  }
}

/// A Subsonic URL with the credentials (which start with "?") and the
/// percent-encoded parameters in its query.
func subsonicURL(endpoint: String, parameters: [String: Any]) -> String {
  let query = parameters.sorted { $0.key < $1.key }
    .flatMap { URLEncoding.queryString.queryComponents(fromKey: $0.key, value: $0.value) }
    .map { "\($0)=\($1)" }
    .joined(separator: "&")
  return
    "\(UserDefaultsManager.serverBaseURL)\(endpoint)\(AuthService.shared.sessionSnapshot().subsonicCredentials)&\(query)"
}

/// One retry for transient connection failures and, by Alamofire's defaults,
/// for an idempotent request answered 408, 500, 502, 503 or 504. Time-outs
/// are not retried, since the listener already waited the full request
/// timeout, and scrobbles never are: a lost response would submit the same
/// listen again.
final class ConnectionRetryPolicy: RetryPolicy {
  init() {
    var codes = RetryPolicy.defaultRetryableURLErrorCodes
    codes.remove(.timedOut)
    super.init(retryLimit: 1, retryableURLErrorCodes: codes)
  }

  override func shouldRetry(request: Request, dueTo error: Error) -> Bool {
    if request.request?.url?.path.hasSuffix(API.SubsonicEndpoint.scrobble) == true {
      return false
    }
    return super.shouldRetry(request: request, dueTo: error)
  }
}

/// Renews Navidrome sessions in place: a 401/403 on an /api request is
/// retried once after the re-login triggered by .sessionExpired, and requests
/// created meanwhile wait for the new token. Connection failures fall back to
/// ConnectionRetryPolicy. Subsonic requests, downloads and the login call
/// carry no X-ND-Authorization header and pass through untouched.
final class NDSessionInterceptor: RequestInterceptor {
  private let fallback = ConnectionRetryPolicy()
  private let renewalTimeout: TimeInterval = 15
  // Alamofire calls adapt and retry on its own queues.
  private let lock = NSLock()
  // The token a server rejected; requests carrying it wait for its successor.
  private var rejectedToken: String?
  // Requests already sent again with a renewed token: a second 401 is final.
  private let renewed = NSHashTable<Request>.weakObjects()

  struct RenewalFailed: LocalizedError {
    var errorDescription: String? { "The session could not be renewed" }
  }

  func adapt(
    _ urlRequest: URLRequest, for session: Session,
    completion: @escaping (Result<URLRequest, Error>) -> Void
  ) {
    guard Self.bearerToken(in: urlRequest) != nil else {
      completion(.success(urlRequest))
      return
    }
    let snapshot = AuthService.shared.sessionSnapshot()
    guard !snapshot.ndToken.isEmpty else {
      completion(.success(urlRequest))
      return
    }
    let rejected = lock.withLock { rejectedToken }
    guard rejected == snapshot.ndToken else {
      completion(.success(Self.applying(snapshot.ndToken, to: urlRequest)))
      return
    }
    AuthService.shared.waitForRenewedSession(after: snapshot, timeout: renewalTimeout) {
      [weak self] renewed in
      // Whatever came of it, later requests take the normal path again.
      self?.lock.withLock {
        if self?.rejectedToken == snapshot.ndToken { self?.rejectedToken = nil }
      }
      guard renewed else {
        completion(.failure(RenewalFailed()))
        return
      }
      completion(
        .success(Self.applying(AuthService.shared.sessionSnapshot().ndToken, to: urlRequest)))
    }
  }

  // Alamofire may ask twice for one failure (validation, then serialization),
  // so this answers right away; the waiting happens in adapt.
  func retry(
    _ request: Request, for session: Session, dueTo error: Error,
    completion: @escaping (RetryResult) -> Void
  ) {
    guard let status = request.response?.statusCode, status == 401 || status == 403,
      request is DataRequest, let sent = Self.bearerToken(in: request.request)
    else {
      fallback.retry(request, for: session, dueTo: error, completion: completion)
      return
    }
    let current = AuthService.shared.sessionSnapshot()
    // Not keyed off retryCount: a connection retry must not use up the renewal.
    let first = lock.withLock {
      guard !current.ndToken.isEmpty, !renewed.contains(request) else { return false }
      renewed.add(request)
      if sent == current.ndToken { rejectedToken = sent }
      return true
    }
    guard first else {
      fallback.retry(request, for: session, dueTo: error, completion: completion)
      return
    }
    if sent == current.ndToken {
      // AuthViewModel ignores the notice while a re-login is under way.
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: .sessionExpired, object: current)
      }
    }
    // Otherwise the token was already replaced while this request was out.
    debugLog("session rejected, retrying \(request.request?.url?.path ?? "") after re-login")
    completion(.retry)
  }

  private static func bearerToken(in request: URLRequest?) -> String? {
    guard var value = request?.headers.value(for: API.ndAuthHeader) else { return nil }
    if value.hasPrefix("Bearer ") { value.removeFirst("Bearer ".count) }
    return value.isEmpty ? nil : value
  }

  private static func applying(_ token: String, to request: URLRequest) -> URLRequest {
    var request = request
    request.headers.update(name: API.ndAuthHeader, value: "Bearer \(token)")
    return request
  }
}

extension APIManager {
  /// Posts .sessionExpired when the underlying HTTP response is 401/403.
  /// Covers Subsonic requests; NDSessionInterceptor covers /api.
  fileprivate static func notifyIfSessionExpired(
    response: HTTPURLResponse?, error: AFError?, authSession: AuthSessionSnapshot
  ) {
    let status = response?.statusCode ?? error?.responseCode
    guard let code = status, code == 401 || code == 403 else { return }
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: .sessionExpired, object: authSession)
    }
  }

  func login<T: Decodable>(
    endpoint: String, parameters: Parameters?
  ) async -> DataResponse<T, AFError> {
    await session.request(
      endpoint,
      method: .post,
      parameters: parameters,
      encoding: JSONEncoding.default,
      requestModifier: { request in
        request.timeoutInterval = 10
      }
    )
    .validate(statusCode: 200..<300)
    .serializingDecodable(T.self, automaticallyCancelling: false).response
  }
}

extension Notification.Name {
  static let sessionExpired = Notification.Name("flo.sessionExpired")
  static let didLogout = Notification.Name("flo.didLogout")
  /// A sign-in with the login screen's fields succeeded.
  static let didLogin = Notification.Name("flo.didLogin")
  /// The scrobble outbox delivered everything it held.
  static let scrobbleOutboxFlushed = Notification.Name("flo.scrobbleOutboxFlushed")
}

extension ParameterEncoder where Self == URLEncodedFormParameterEncoder {
  /// Repeated keys for a list, in the order given: sorted, a list of ids
  /// would lose its order.
  static var inOrder: URLEncodedFormParameterEncoder {
    URLEncodedFormParameterEncoder(
      encoder: URLEncodedFormEncoder(alphabetizeKeyValuePairs: false, arrayEncoding: .noBrackets))
  }
}
