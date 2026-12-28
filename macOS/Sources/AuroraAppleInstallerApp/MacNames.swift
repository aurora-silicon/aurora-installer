import AuroraAppleInstallerTrustCore
import Foundation
import SystemConfiguration

/// The Mac's name and time zone, for the installed system's first boot
/// (`hostname=` and `timezone=` in install.conf). Either is nil when macOS
/// has none that install.conf can carry: the first boot then uses its own.
struct MacNames: Equatable {
  var hostname: String?
  var timeZone: String?

  /// macOS's local hostname ("Bobs-MacBook-Pro") is a DNS label already;
  /// Linux writes it in lower case.
  init(localHostName: String?, timeZone: String) {
    let name = localHostName?.lowercased()
    hostname = name.flatMap { InstallConf.isValidHostname($0) ? $0 : nil }
    self.timeZone = InstallConf.isValidTimeZone(timeZone) ? timeZone : nil
  }

  private init() {}

  /// What this installation hands over: nothing to a system whose first boot
  /// doesn't read it, nor for a Reset, which resumes after an interruption
  /// only with the same install.conf, and both can change meanwhile.
  static func handedOver(
    to distribution: DistributionDescriptor?, isReset: Bool, current: () -> MacNames = Self.current
  ) -> MacNames {
    guard let distribution, distribution.capabilities.contains(.macNames), !isReset else {
      return MacNames()
    }
    return current()
  }

  static func current() -> MacNames {
    MacNames(
      localHostName: SCDynamicStoreCopyLocalHostName(nil) as String?,
      timeZone: TimeZone.current.identifier)
  }
}
