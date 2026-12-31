#if os(macOS)
  import Foundation
  import IOKit.ps
  import notify

  /// The power source this Mac runs on, now and as it changes. Unlike the
  /// inspection's reading, it follows a cable that is pulled or plugged in
  /// while the installer waits for a download or for the person.
  public enum MacPowerSourceMonitor {
    /// Nil when macOS names neither the charger nor the battery.
    public static func current() -> MacPowerSource? {
      guard let sources = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
        let name = IOPSGetProvidingPowerSourceType(sources)?.takeUnretainedValue()
      else { return nil }
      return MacPowerSource(rawValue: name as String)
    }

    /// The current source, then each change until the reader stops.
    public static func updates() -> AsyncStream<MacPowerSource?> {
      AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
        // One serial queue, so an older reading never follows a newer one.
        let queue = DispatchQueue(label: "org.aurorasilicon.installer.power-source")
        var token = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, queue) { _ in
          continuation.yield(current())
        }
        if status == NOTIFY_STATUS_OK {
          let registration = token
          continuation.onTermination = { _ in notify_cancel(registration) }
        }
        queue.async {
          continuation.yield(current())
          // Without a registration no change will follow.
          if status != NOTIFY_STATUS_OK { continuation.finish() }
        }
      }
    }
  }
#endif
