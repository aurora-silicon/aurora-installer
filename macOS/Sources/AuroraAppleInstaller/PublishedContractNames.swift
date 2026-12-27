/// Names fixed by artifacts that already exist outside this source tree: the
/// payload metadata the distribution repositories publish, the Recovery
/// templates already released, and the payloads assembled from them. They
/// predate the Aurora name, so each value is a published contract and must
/// stay byte-identical; only the Swift names are Aurora's.
public enum PublishedContractNames {
  /// Payload metadata: the `os_list` key that marks the full-OS template.
  public static let osTargetKey = "omarchy_target"
  /// Payload metadata: the only value `osTargetKey` may have.
  public static let fullOSTarget = "apple-silicon-full-os"
  /// Payload metadata: the `recovery_gui` value that selects the native
  /// Recovery app.
  public static let nativeRecoveryGUI = "omarchy-native-v1"
  /// The volume icon name payloads declared before per-distribution icons.
  public static let legacyVolumeIcon = "omarchy-volume.icns"
  public static let recoveryExecutableName = "AuroraRecovery"
  public static let recoveryExecutablePath = "Contents/MacOS/" + recoveryExecutableName
  public static let recoveryBuildModeKey = "AuroraRecoveryBuildMode"
  public static let recoveryDataLayoutKey = "AuroraRecoveryDataLayout"
  public static let recoveryManifestName = "aurora-recovery-app.json"
  static let legacyExecutableName = "OmarchyRecovery"
  static let legacyExecutablePath = "Contents/MacOS/" + legacyExecutableName

  /// The signed executable and both markers must describe the same build.
  static func recoveryPath(in info: [String: Any]) -> String? {
    guard let name = info["CFBundleExecutable"] as? String,
      name == recoveryExecutableName || name == legacyExecutableName,
      info[name + "BuildMode"] as? String == "recovery",
      info[name + "DataLayout"] as? String == "external-install-data-v1"
    else { return nil }
    let other = name == recoveryExecutableName ? legacyExecutableName : recoveryExecutableName
    guard info[other + "BuildMode"] == nil, info[other + "DataLayout"] == nil else { return nil }
    return "Contents/MacOS/" + name
  }
}
