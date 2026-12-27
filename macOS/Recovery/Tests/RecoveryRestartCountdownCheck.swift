import Foundation

@main struct Check {
  static func main() {
    typealias Countdown = RecoveryRestartCountdown
    var countdown = Countdown(now: 100)
    precondition(
      countdown.step(now: 100)
        == .show(
          text: "Restarting in 15 seconds…",
          announcement: "Your Mac restarts in 15 seconds. Press Cancel to stay in Recovery."))
    precondition(countdown.step(now: 100) == .none)
    precondition(countdown.step(now: 100.9) == .none)
    precondition(
      countdown.step(now: 101) == .show(text: "Restarting in 14 seconds…", announcement: nil))
    // A late timer skips seconds without missing the reminder.
    precondition(
      countdown.step(now: 110.5)
        == .show(text: "Restarting in 5 seconds…", announcement: "Restarting in 5 seconds."))
    precondition(
      countdown.step(now: 111.2) == .show(text: "Restarting in 4 seconds…", announcement: nil))
    precondition(
      countdown.step(now: 114.5) == .show(text: "Restarting in 1 second…", announcement: nil))
    precondition(countdown.step(now: 115) == .restart)

    var late = Countdown(now: 0)
    _ = late.step(now: 0)
    precondition(
      late.step(now: 12.5)
        == .show(text: "Restarting in 3 seconds…", announcement: "Restarting in 3 seconds."))
    precondition(late.step(now: 60) == .restart)
    print("PASS Restart countdown wording, reminder and end")
  }
}
