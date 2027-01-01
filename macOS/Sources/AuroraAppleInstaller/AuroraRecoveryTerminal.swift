#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// A foreground shell can go away during a resize. Split off before creating
/// a job, so neither this process nor a tool it starts belongs to that tty.
/// The GUI remains a child of the launcher, which still waits for normal exit.
enum AuroraRecoveryTerminal {
  static func detach() throws {
    guard setsid() >= 0 || (errno == EPERM && getsid(0) == getpid()) else {
      throw AuroraRecoveryError.unavailable
    }
    let tty = open("/dev/tty", O_RDONLY | O_NOCTTY | O_NONBLOCK)
    if tty >= 0 {
      close(tty)
      throw AuroraRecoveryError.unavailable
    }
    for number in [SIGHUP, SIGINT, SIGTERM] {
      signal(number, SIG_IGN)
    }
  }
}
