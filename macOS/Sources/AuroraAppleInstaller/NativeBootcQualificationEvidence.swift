#if os(macOS)
  import Foundation

  /// Board and firmware identifiers from the sealed inspection policy, exposed
  /// to the CLI-only AuroraBootc target so explicit Stage 1 qualification files
  /// can be checked against Apple board/SFR names without synthesizing a
  /// fleet-wide qualification map in the shipping app.
  public enum NativeBootcQualificationEvidence {
    public static func boardKeys() throws -> Set<String> {
      Set(try NativeInspectionPolicy.sealed().devices.keys.map { $0 + "ap" })
    }

    public static func firmwareVersions() throws -> Set<String> {
      Set(try NativeInspectionPolicy.sealed().firmware.map(\.version))
    }
  }
#endif
