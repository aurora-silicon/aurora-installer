import Foundation

/// The wait before a finished setup restarts by itself. Kept apart from the
/// window so its wording and timing can be tested without waiting.
struct RecoveryRestartCountdown: Equatable {
  static let length = 15
  /// VoiceOver hears the time left once more at this many seconds.
  static let reminder = 5

  private let deadline: TimeInterval
  private var shown: Int?

  init(now: TimeInterval) { deadline = now + TimeInterval(Self.length) }

  enum Step: Equatable {
    /// Nothing changed since the last step.
    case none
    /// Show `text`; `announcement` is for VoiceOver, when there is one.
    case show(text: String, announcement: String?)
    case restart
  }

  mutating func step(now: TimeInterval) -> Step {
    let left = Int((deadline - now).rounded(.up))
    guard left > 0 else { return .restart }
    guard left != shown else { return .none }
    // A late timer can pass the reminder's own second.
    let reminding = left <= Self.reminder && (shown ?? 0) > Self.reminder
    let announcement: String? =
      shown == nil
      ? "Your Mac restarts in \(Self.seconds(left)). Press Cancel to stay in Recovery."
      : reminding ? "Restarting in \(Self.seconds(left))." : nil
    shown = left
    return .show(text: "Restarting in \(Self.seconds(left))…", announcement: announcement)
  }

  static let cancelled = "Restart when you’re ready."

  private static func seconds(_ count: Int) -> String {
    count == 1 ? "1 second" : "\(count) seconds"
  }
}
