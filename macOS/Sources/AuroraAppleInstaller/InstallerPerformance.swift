#if os(macOS)
  import AuroraFirmware
  import Foundation
  import OSLog

  /// Logs each measured step and adds it to the current attempt's timing and
  /// to the Installer Log. Outermost steps are progress lines; the steps
  /// inside them are debug lines.
  enum InstallerPerformance {
    private static let logger = Logger(
      subsystem: InstallerProductIdentity.appIdentifier, category: "performance")
    @TaskLocal private static var depth = 0

    @discardableResult
    static func measure<T>(_ phase: String, _ action: () throws -> T) rethrows -> T {
      InstallerTimingRecorder.current?.begin(phase)
      let level = started(phase)
      let start = InstallerTimingRecorder.now()
      do {
        let result = try $depth.withValue(depth + 1) { try action() }
        finish(phase, start: start, failure: nil, level: level)
        return result
      } catch {
        finish(phase, start: start, failure: error, level: level)
        throw error
      }
    }

    @discardableResult
    static func measuring<T>(_ phase: String, _ action: () async throws -> T) async rethrows -> T {
      InstallerTimingRecorder.current?.begin(phase)
      let level = started(phase)
      let start = InstallerTimingRecorder.now()
      do {
        let result = try await $depth.withValue(depth + 1) { try await action() }
        finish(phase, start: start, failure: nil, level: level)
        return result
      } catch {
        finish(phase, start: start, failure: error, level: level)
        throw error
      }
    }

    private static func started(_ phase: String) -> InstallerLogLevel {
      let level: InstallerLogLevel = depth == 0 ? .progress : .debug
      let title = InstallerStepTitles.title(for: phase).map { " (\($0))" } ?? ""
      InstallerLog.record(level, "Started \(phase)\(title)")
      return level
    }

    private static func finish(
      _ phase: String, start: UInt64, failure: (any Error)?, level: InstallerLogLevel
    ) {
      let end = InstallerTimingRecorder.now()
      let seconds = Double(end - min(start, end)) / 1_000_000_000
      let completed = failure == nil
      logger.notice("phase=\(phase, privacy: .public) seconds=\(seconds) completed=\(completed)")
      InstallerTimingRecorder.current?.step(phase, start: start, end: end, completed: completed)
      let elapsed = InstallerLog.duration(nanoseconds: end - min(start, end))
      if let failure {
        InstallerLog.record(.error, "Stopped \(phase) after \(elapsed): \(reason(for: failure))")
      } else {
        InstallerLog.record(level, "Finished \(phase) in \(elapsed)")
      }
    }

    static func reason(for error: any Error) -> String {
      if error is CancellationError { return "cancelled" }
      if let failure = error as? RestoreFailure { return failure.message }
      if let localized = error as? any LocalizedError,
        let description = localized.errorDescription, !description.isEmpty
      {
        return description
      }
      return String(describing: error)
    }
  }

  /// Plain titles for the steps a person most often reads in the log.
  public enum InstallerStepTitles {
    public static func title(for step: String) -> String? {
      switch step {
      case "credential_validation": "checking the macOS account"
      case "helper_import": "importing the approved plan"
      case "app_handoff": "packaging the approved plan for the helper"
      case "recovery_template": "preparing the Recovery template"
      case "restore_helper_check": "checking the restore helper"
      case "source_owner": "checking the macOS volume owner"
      case "payload_preflight": "checking the installation images"
      case "firmware_preparation": "preparing firmware"
      case "peripheral_inputs": "preparing peripheral firmware"
      case "apfs_preflight": "preflight: APFS container"
      case "stub_files_preflight": "preflight: stub files"
      case "os_partitions_preflight": "preflight: OS partitions"
      case "payload_images_preflight": "preflight: payload images"
      case "esp_files_preflight": "preflight: ESP files"
      case "finishing_preflight": "preflight: finishing"
      case "staging_space": "checking free space on macOS"
      case "apfs_preparation": "changing the disk: APFS container"
      case "stub_files": "changing the disk: stub files"
      case "os_partitions": "changing the disk: OS partitions"
      case "payload_images": "changing the disk: payload images"
      case "esp_files": "changing the disk: ESP files"
      case "finishing": "publishing firmware and Recovery"
      case "recovery_handoff": "preparing the Recovery handoff"
      case "preserved_reinstall": "reinstalling, keeping Stage 1"
      default: nil
      }
    }
  }
#endif
