//
//  PlayerViewModel+AudioSession.swift
//  Ownwave
//

import AVFoundation
import Combine

// Interruptions, route changes and the start the output setup may interrupt.
extension PlayerViewModel {
  func observeInterruptionNotifications() {
    NotificationCenter.default
      .publisher(for: AVAudioSession.interruptionNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] notification in
        self?.handleInterruptionNotification(notification)
      }
      .store(in: &interruptionObservation)

    // The system pauses the player when the headphones go away; the controls
    // and the server have to follow, or the next tap pauses again.
    NotificationCenter.default
      .publisher(for: AVAudioSession.routeChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] notification in
        guard let self,
          let value = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: value)
        else { return }
        let previous =
          (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
          as? AVAudioSessionRouteDescription)?.outputs.map(\.portType.rawValue)
          .joined(separator: ",") ?? "-"
        RequestLog.shared.note(
          "audio route \(reason.rawValue) outputs=\(self.routeOutputs) previous=\(previous)")

        // Part of the output setup that interrupted the start, the speaker
        // giving way to the headphones included. Headphones taken off end it.
        if self.startAttempt.settleWork != nil, reason != .oldDeviceUnavailable {
          self.armSettle()
          return
        }
        guard reason == .oldDeviceUnavailable else { return }
        // Headphones lost during a call: its end must not restart music
        // nobody hears.
        self.startAttempt.resumeAfterInterruption = false
        guard self.isPlaying else { return }
        self.pause()
      }
      .store(in: &interruptionObservation)
  }

  var routeOutputs: String {
    environment.routeOutputs().joined(separator: ",")
  }

  private var hasOutput: Bool {
    !environment.routeOutputs().isEmpty
  }

  /// (Re)starts the wait for the output setup to go quiet.
  func armSettle() {
    startAttempt.settleWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.resumeAfterSettle() }
    startAttempt.settleWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + environment.settleDelay, execute: work)
  }

  /// Starts an interrupted start again once nothing changed for
  /// `settleDelay`, if there is an output to play to and no activation is
  /// still under way. Without an output it waits another round, as often as
  /// it may resume, then shows Play.
  func resumeAfterSettle() {
    startAttempt.settleWork = nil
    // An activation still under way answers first; a second one on top of it
    // would discard it. Not logged: the wait can last as long as the device
    // list is up.
    if startAttempt.pending?.isActivating == true, startAttempt.resumeAfterInterruption {
      armSettle()
      return
    }
    RequestLog.shared.note(
      "audio settled resume=\(startAttempt.resumeAfterInterruption) playing=\(isPlaying)"
        + " outputs=\(self.routeOutputs)")
    guard startAttempt.resumeAfterInterruption, let start = startAttempt.pending,
      isPlaying || start.interruptedWhileActivating, player?.timeControlStatus != .playing
    else { return }
    guard start.resumes < Self.maxSettleResumes else {
      pause()
      // Like the cap in .began: a real interruption's end may still resume it.
      startAttempt.resumeAfterInterruption = true
      return
    }
    startAttempt.pending?.resumes += 1
    guard hasOutput else {
      armSettle()
      return
    }
    // play() begins a fresh start; this one carries on with its count and
    // its interruption, only its activation is new.
    let carried = startAttempt.pending
    play()
    startAttempt.pending = carried
    startAttempt.pending?.isActivating = true
  }

  /// A pause, or a logout, ends a start and anything waiting to resume it.
  func endStart() {
    finishStartWatch(.silent("start ended"))
    startAttempt.pending = nil
    startAttempt.cancelSettle()
    startAttempt.resumeAfterInterruption = false
  }

  /// Counts what a start has played; once it was heard, interruptions are
  /// treated as calls again.
  func countStartPlayed(_ step: Double) {
    guard startAttempt.pending != nil else { return }
    startAttempt.pending?.played += step
    guard let start = startAttempt.pending, start.played >= Self.startHeardAfter, hasOutput
    else { return }
    RequestLog.shared.note(
      "audio start heard resumes=\(start.resumes) outputs=\(self.routeOutputs)")
    startAttempt.pending = nil
  }

  /// Whether an interruption leaves a start under way alone. On the watch the
  /// output setup interrupts a start that plays or is still activating, and
  /// the settle resumes it a bounded number of times; the phone pauses on
  /// every interruption.
  static func keepsStart(
    _ start: PendingStart?, isPlaying: Bool, platformKeeps: Bool
  ) -> Bool {
    guard platformKeeps, let start else { return false }
    return (isPlaying || start.isActivating) && start.resumes < maxSettleResumes
  }

  private func handleInterruptionNotification(_ notification: Notification) {
    guard let userInfo = notification.userInfo,
      let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? Int,
      let type = AVAudioSession.InterruptionType(rawValue: UInt(typeValue))
    else {
      return
    }

    switch type {
    case .began:
      interruptionBegan(
        reason: (userInfo[AVAudioSessionInterruptionReasonKey] as? UInt).map(String.init) ?? "-",
        options: (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt).map(String.init) ?? "-")
    case .ended:
      let options = (userInfo[AVAudioSessionInterruptionOptionKey] as? Int)
        .map { AVAudioSession.InterruptionOptions(rawValue: UInt($0)) }
      interruptionEnded(shouldResume: options?.contains(.shouldResume) ?? false)
    @unknown default:
      break
    }
  }

  /// An interruption began; `reason` and `options` are the notification's,
  /// for the log.
  func interruptionBegan(reason: String, options: String) {
    let session = AVAudioSession.sharedInstance()
    RequestLog.shared.note(
      "audio interruption began reason=\(reason) options=\(options) playing=\(isPlaying)"
        + " start=\(startAttempt.pending.map { "\($0.resumes)" } ?? "none") outputs=\(self.routeOutputs)"
        + " otherAudio=\(session.isOtherAudioPlaying)"
        + " silenceHint=\(session.secondaryAudioShouldBeSilencedHint)")
    // The system already paused the player; the start stays wanted.
    if Self.keepsStart(
      startAttempt.pending, isPlaying: isPlaying,
      platformKeeps: environment.keepsStartThroughInterruptions)
    {
      if !isPlaying { startAttempt.pending?.interruptedWhileActivating = true }
      attached?.loadWatchdog?.cancel()
      startAttempt.resumeAfterInterruption = true
      armSettle()
      return
    }
    // Through pause() so a pending skip or Keep Playing mix does not start
    // playback during the call.
    let wasPlaying = isPlaying
    pause()
    startAttempt.resumeAfterInterruption = wasPlaying
  }

  /// The interruption ended; `shouldResume` is the system's word on whether
  /// what it interrupted may play on.
  func interruptionEnded(shouldResume: Bool) {
    RequestLog.shared.note(
      "audio interruption ended resume=\(startAttempt.resumeAfterInterruption)")
    // Music the user had paused before the call stays paused.
    let wasPlaying = self.startAttempt.resumeAfterInterruption
    self.startAttempt.resumeAfterInterruption = false
    if wasPlaying, shouldResume {
      self.play()
      return
    }
    // A start kept through the interruption stays paused when its end asks
    // not to resume, one kept while still activating too.
    if (isPlaying && player?.timeControlStatus != .playing)
      || (wasPlaying && startAttempt.pending?.isActivating == true)
    {
      pause()
    }
  }
}
