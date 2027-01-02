#if os(macOS)
  import Foundation

  /// Stage 1 board qualification for native Bootables/bootc payload metadata.
  /// Kept tiny because the shipping app carries this module; the Bootables and
  /// bootc image code lives in the separate AuroraBootc library.
  public enum NativeBootcQualification {
    public static func qualifiedMachines() throws -> [String: [String]] {
      let policy = try NativeInspectionPolicy.sealed()
      let t6050Boards: Set<String> = [
        "j714c", "j714s", "j716c", "j716s", "j775c", "j775d", "j873s",
        "k114c", "k114s", "k116c", "k116s",
      ]
      let ordinary = ["13.5", "14.8.3", "26.6", "26.6.2", "27.0", "27.2"]
      var machines: [String: [String]] = [:]
      for model in policy.devices.keys.sorted() {
        machines[model + "ap"] = t6050Boards.contains(model) ? ["27.2"] : ordinary
      }
      return machines
    }
  }
#endif
