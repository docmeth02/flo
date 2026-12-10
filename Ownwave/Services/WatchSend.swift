//
//  WatchSend.swift
//  Ownwave
//

import Foundation

/// Downloads the songs of albums going to the watch, at the watch's bitrate,
/// into an outbox of their own, with a small cover, and hands them to
/// `WatchLink` once they are here. A background URLSession keeps
/// downloading while the app is suspended. A job stays until its file was
/// handed over, so a relaunch hands over what arrived meanwhile.
@MainActor final class WatchSend: NSObject {
  static let shared = WatchSend()
  nonisolated static let identifier = "\(Bundle.main.bundleIdentifier ?? "flo").watch-sends"

  struct Job: Codable {
    let album: Album
    let song: Song
    let songCount: Int
    let kbps: Int
    var attempts = 0
    /// A server failure waits until then, also across launches.
    var retryAt: Date?
    /// Set once the song is in the outbox.
    var downloaded = false

    var id: String { "\(album.id):\(song.id)" }
    var suffix: String { kbps > 0 ? TranscodingSettings.targetFormat : song.suffix }
    var file: URL {
      WatchSend.outbox.appendingPathComponent(album.id).appendingPathComponent(
        "\(song.id).\(suffix)")
    }
  }

  private static let jobFile = JSONFile<[Job]>.jobs(
    at: URL.applicationSupportDirectory.appendingPathComponent("watch-sends.json"),
    label: "watch send jobs")
  fileprivate nonisolated static let outbox = URL.applicationSupportDirectory
    .appendingPathComponent("watch-outbox", isDirectory: true)

  private lazy var session = URLSession.background(identifier: Self.identifier, delegate: self)

  private var jobs: [Job]
  /// False while the job file is there but cannot be read (a launch before
  /// the device was first unlocked, or a file of another format): the
  /// session's tasks, the outbox and the file are then left alone and the
  /// file is read again at each resume. A send asked for meanwhile starts
  /// the list over.
  private var jobsKnown: Bool
  private var tasks: [String: URLSessionTask] = [:]
  private let backgroundEvents = BackgroundEventCompletions()

  override private init() {
    var stored: [Job]?
    do {
      stored = try Self.jobFile.read()
    } catch {
      RequestLog.shared.note("\(Self.jobFile.label) unreadable, transfers left alone: \(error)")
    }
    jobs = stored ?? []
    jobsKnown = stored != nil
    super.init()
    // Created at launch, so the events of a relaunch find their delegate.
    resume()
    NotificationCenter.default.addObserver(
      forName: AppPlatform.didBecomeActive, object: nil, queue: .main
    ) { _ in Task { @MainActor in WatchSend.shared.resume() } }
  }

  /// The albums with songs not handed over yet.
  var albums: [Album] {
    var seen = Set<String>()
    return jobs.map(\.album).filter { seen.insert($0.id).inserted }
  }

  /// Songs of the album not handed over yet.
  func pending(_ collectionId: String) -> Int {
    jobs.filter { $0.album.id == collectionId }.count
  }

  func songCount(_ collectionId: String) -> Int? {
    jobs.first { $0.album.id == collectionId }?.songCount
  }

  func enqueue(_ album: Album, songs: [Song], kbps: Int) {
    // Asked for while the stored jobs could not be read: the list is what
    // the file holds now, else starts over.
    if !readJobsIfUnknown() { jobsKnown = true }
    var bare = album
    bare.songs = []
    jobs += songs.map { Job(album: bare, song: $0, songCount: songs.count, kbps: kbps) }
    save()
    writeCover(of: bare)
    resume()
  }

  /// Hands the outbox to the link once it can take it: each album's cover,
  /// then the songs that arrived. A song leaves the jobs only after its
  /// transfer started, so a kill in between, or a transfer that could not
  /// start, hands it over again rather than never; what the system still
  /// transfers from before is not sent twice.
  func handOver() {
    let link = WatchLink.shared
    guard link.canTransfer else { return }
    // Lost between a crash and its save: fetched again.
    for job in jobs where job.downloaded && !FileManager.default.fileExists(atPath: job.file.path) {
      update(job.id) { $0.downloaded = false }
    }
    let outgoing = link.outgoing
    func isOutgoing(_ kind: Link.FileInfo.Kind, _ collectionId: String, _ song: Song?) -> Bool {
      outgoing.contains {
        $0.kind == kind && $0.collectionId == collectionId && $0.song?.id == song?.id
      }
    }
    for album in albums where !isOutgoing(.cover, album.id, nil) {
      let cover = Self.cover(of: album.id)
      guard FileManager.default.fileExists(atPath: cover.path), let songCount = songCount(album.id)
      else { continue }
      transfer(cover, .cover, album: album, songCount: songCount, suffix: "png", kbps: 0)
    }
    var handed: [Job] = []
    for job in jobs where job.downloaded {
      if isOutgoing(.song, job.album.id, job.song)
        || transfer(
          job.file, .song, album: job.album, song: job.song, songCount: job.songCount,
          suffix: job.suffix, kbps: job.kbps)
      {
        handed.append(job)
      }
    }
    if !handed.isEmpty {
      let ids = Set(handed.map(\.id))
      jobs.removeAll { ids.contains($0.id) }
      save()
      // Counted once now: out of the jobs, on its way.
      for collectionId in Set(handed.map(\.album.id)) { link.updateProgress(collectionId) }
    }
    resume()
  }

  func cancel(_ collectionId: String) {
    for job in jobs where job.album.id == collectionId {
      tasks.removeValue(forKey: job.id)?.cancel()
    }
    jobs.removeAll { $0.album.id == collectionId }
    save()
    try? FileManager.default.removeItem(at: Self.outbox.appendingPathComponent(collectionId))
  }

  /// A logout: the tasks of an earlier launch too, which carry the old
  /// credentials.
  func cancelAll() {
    tasks = [:]
    jobs = []
    jobsKnown = true
    save()
    try? FileManager.default.removeItem(at: Self.outbox)
    session.getAllTasks { $0.forEach { $0.cancel() } }
  }

  /// "Download on cellular" changed: running tasks start again with it.
  func cellularAccessChanged() {
    tasks = [:]
    session.getAllTasks { running in
      running.forEach { $0.cancel() }
      Task { @MainActor in self.resume() }
    }
  }

  /// The watch has the file, or will never get it: the outbox copy goes, and
  /// the album's folder once it is empty.
  func delivered(_ file: URL) {
    guard file.path.hasPrefix(Self.outbox.path) else { return }
    let manager = FileManager.default
    try? manager.removeItem(at: file)
    let folder = file.deletingLastPathComponent()
    if (try? manager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
      try? manager.removeItem(at: folder)
    }
  }

  func handleBackgroundEvents(completion: @escaping () -> Void) {
    backgroundEvents.hold(completion)
  }

  // MARK: - Private

  private static func cover(of collectionId: String) -> URL {
    outbox.appendingPathComponent(collectionId).appendingPathComponent("cover.png")
  }

  /// Adopts the session's running tasks and starts the jobs without one.
  /// Tasks created in the background are discretionary for good, so new ones
  /// only start while the app is in front.
  private func resume() {
    session.getAllTasks { running in
      Task { @MainActor in
        guard self.readJobsIfUnknown() else { return }
        self.adopt(running)
      }
    }
  }

  /// While the job file could not be read, reads it again; read now, the
  /// sends in it go on as after a launch. False while it still cannot be.
  private func readJobsIfUnknown() -> Bool {
    guard !jobsKnown else { return true }
    guard let stored = try? Self.jobFile.read() else { return false }
    jobs = stored
    jobsKnown = true
    if WatchLink.shared.canTransfer { WatchLink.shared.resumeSends() }
    return true
  }

  private func adopt(_ running: [URLSessionTask]) {
    // Finished and cancelled tasks are left to their delegate calls; a
    // finished one's delivery may still be queued behind this, so its job
    // waits for it rather than downloading again.
    var finishing = Set<String>()
    for task in running {
      guard let id = task.taskDescription,
        jobs.contains(where: { $0.id == id && !$0.downloaded })
      else {
        task.cancel()
        continue
      }
      switch task.state {
      case .running, .suspended: if tasks[id] == nil { tasks[id] = task }
      case .completed: finishing.insert(id)
      default: break
      }
    }
    guard !AppPlatform.isInBackground else { return }
    for job in jobs where !job.downloaded && tasks[job.id] == nil && !finishing.contains(job.id) {
      if let retryAt = job.retryAt, retryAt > Date() {
        retry(job, after: retryAt.timeIntervalSinceNow)
      } else {
        submit(job)
      }
    }
  }

  private func submit(_ job: Job) {
    guard
      var request = LibraryAPI.downloadRequest(mediaFileId: job.song.id, kbps: job.kbps)
    else { return failSend(job.album.id) }
    request.allowsCellularAccess = UserDefaultsManager.downloadOverCellular
    let task = session.downloadTask(with: request)
    task.taskDescription = job.id
    tasks[job.id] = task
    if job.retryAt != nil { update(job.id) { $0.retryAt = nil } }
    task.resume()
  }

  private func update(_ id: String, _ change: (inout Job) -> Void) {
    guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
    change(&jobs[index])
    save()
  }

  private func save() {
    // A file that could not be read is kept until it can be, or a send
    // starts the list over.
    guard jobsKnown else { return }
    Self.jobFile.save(jobs)
  }

  private func job(of task: URLSessionTask) -> Job? {
    jobs.first { $0.id == task.taskDescription }
  }

  /// Hands a file to the link, labelled for this account; false when it
  /// could not: without the account's key (its login unreadable) or the link.
  @discardableResult
  private func transfer(
    _ file: URL, _ kind: Link.FileInfo.Kind, album: Album, song: Song? = nil, songCount: Int,
    suffix: String, kbps: Int
  ) -> Bool {
    guard let key = AuthService.shared.accountKey else { return false }
    let info = Link.FileInfo(
      kind: kind, accountKey: key, collectionId: album.id, songCount: songCount, album: album,
      song: song, suffix: suffix, kbps: kbps)
    return WatchLink.shared.transfer(file, info)
  }

  private func failSend(_ collectionId: String) {
    WatchLink.shared.failSend(collectionId)
  }

  /// Retries the job after `delay` unless it is gone or running by then;
  /// in the background the next activation does.
  private func retry(_ job: Job, after delay: TimeInterval) {
    Task {
      try? await Task.sleep(for: .seconds(delay))
      guard let job = jobs.first(where: { $0.id == job.id }), !job.downloaded,
        tasks[job.id] == nil, (job.retryAt ?? .distantPast) <= Date(),
        !AppPlatform.isInBackground
      else { return }
      submit(job)
    }
  }

  /// Connection breaks wait and go again uncounted, so a dead zone never
  /// ends a send; server failures retry like DownloadSession's.
  private func failed(_ job: Job, _ failure: DownloadFailure) {
    tasks[job.id] = nil
    switch failure {
    case .connection:
      retry(job, after: DownloadRetry.connectionWait)
    case .counted:
      guard let delay = DownloadRetry.delay(afterAttempts: job.attempts) else {
        return failSend(job.album.id)
      }
      update(job.id) {
        $0.attempts += 1
        $0.retryAt = Date().addingTimeInterval(delay)
      }
      retry(job, after: delay)
    case .final:
      failSend(job.album.id)
    }
  }

  /// A downloaded song, kept aside by the delegate, goes into the outbox.
  private func finished(_ task: URLSessionTask, failure: DownloadFailure?, file: URL?) {
    // The job file may read by now, as after the first unlock.
    guard readJobsIfUnknown(), let job = job(of: task) else {
      if let file { try? FileManager.default.removeItem(at: file) }
      return
    }
    tasks[job.id] = nil
    if let failure { return failed(job, failure) }
    guard let file else { return failSend(job.album.id) }
    do {
      try LocalFileManager.shared.moveFile(source: file, target: job.file)
    } catch {
      return failSend(job.album.id)
    }
    update(job.id) { $0.downloaded = true }
    handOver()
  }

  /// The watch's covers are small: a 200 px PNG in the album's outbox
  /// folder, which `handOver` sends ahead of the songs.
  private func writeCover(of album: Album) {
    let target = Self.cover(of: album.id)
    let account = AuthService.shared.accountKey
    Task {
      guard let source = await CoverTint.coverFile(albumId: album.id),
        await Task.detached(
          priority: .utility,
          operation: {
            Thumbnail.write(URL(fileURLWithPath: source), to: target, pixels: 200, type: .png)
          }
        ).value
      else { return }
      LocalFileManager.shared.excludeFromBackup(target)
      // After a logout, or once every song went: the watch keeps the album
      // without it.
      guard AuthService.shared.accountKey == account, songCount(album.id) != nil else {
        return delivered(target)
      }
      handOver()
    }
  }
}

extension WatchSend: URLSessionDownloadDelegate {
  // The file is gone once this returns, so a good one is moved aside here,
  // before its job is looked up on the main actor.
  nonisolated func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo location: URL
  ) {
    let failure = DownloadFailure.check(
      downloadTask.response as? HTTPURLResponse, file: location,
      bytes: downloadTask.countOfBytesReceived
    ).failure
    var file: URL?
    if failure == nil {
      let aside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      if (try? FileManager.default.moveItem(at: location, to: aside)) != nil { file = aside }
    }
    Task { @MainActor [file] in self.finished(downloadTask, failure: failure, file: file) }
  }

  nonisolated func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
  ) {
    guard let error else { return }
    Task { @MainActor in
      // A task replaced since (a cancel and a new submit) has nothing to say.
      guard let job = self.job(of: task), self.tasks[job.id] == nil || self.tasks[job.id] === task
      else { return }
      self.failed(job, DownloadFailure.classify(error: error))
    }
  }

  nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
    Task { @MainActor in self.backgroundEvents.complete() }
  }
}
