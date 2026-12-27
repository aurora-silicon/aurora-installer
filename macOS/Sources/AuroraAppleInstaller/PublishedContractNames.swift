/// New payloads use Aurora names. Published images and previously staged
/// jobs retain their original, authenticated bytes.
public enum PublishedContractNames {
  /// Payload metadata: the `os_list` key that marks the full-OS template.
  public static let osTargetKey = "aurora_target"
  static let legacyTargetKey = "omarchy_target"

  static func fullOSTemplates(_ templates: [[String: Any]]) -> [[String: Any]] {
    guard templates.allSatisfy({ $0[osTargetKey] == nil || $0[legacyTargetKey] == nil })
    else { return [] }
    return templates.filter {
      ($0[osTargetKey] ?? $0[legacyTargetKey]) as? String == fullOSTarget
    }
  }

  /// Payload metadata: the only value `osTargetKey` may have.
  public static let fullOSTarget = "apple-silicon-full-os"
  /// Payload metadata: the `recovery_gui` value that selects the native
  /// Recovery app.
  public static let nativeRecoveryGUI = "aurora-native-v1"
  static let legacyRecoveryGUI = "omarchy-native-v1"
  /// The volume icon name payloads declared before per-distribution icons.
  public static let legacyVolumeIcon = "omarchy-volume.icns"
  /// The released Recovery app's executable.
  public static let recoveryExecutableName = "OmarchyRecovery"
  /// The Recovery app's executable, relative to its bundle.
  public static let recoveryExecutablePath = "Contents/MacOS/" + recoveryExecutableName
  /// The Recovery app's Info.plist marker for its build mode.
  public static let recoveryBuildModeKey = "OmarchyRecoveryBuildMode"
  /// The Recovery app's Info.plist marker for its install-data layout.
  public static let recoveryDataLayoutKey = "OmarchyRecoveryDataLayout"
  /// The Recovery app's inventory manifest, shipped beside it in payloads.
  public static let recoveryManifestName = "omarchy-recovery-app.json"
}
