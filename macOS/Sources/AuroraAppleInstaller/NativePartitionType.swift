#if os(macOS)
  import Foundation

  /// The partition types a signed layout may name. Every installation has
  /// three partitions after its startup container, named EFI, Boot and Root.
  enum NativePartitionType: String, CaseIterable, Sendable {
    case efi = "EFI"
    case linux = "Linux"
    /// Microsoft basic data: where Windows itself goes.
    case windows = "Windows"

    /// What `diskutil addPartition` takes between percent signs.
    var creationName: String {
      switch self {
      case .efi, .linux: rawValue
      case .windows: "EBD0A0A2-B9E5-4433-87C0-68B6B72699C7"
      }
    }

    /// What `diskutil` reports for a partition of this type.
    var reportedName: String {
      switch self {
      case .efi: "EFI"
      case .linux: "Linux Filesystem"
      case .windows: "Microsoft Basic Data"
      }
    }

    static func reported(forLayout type: String) -> String? {
      Self(rawValue: type)?.reportedName
    }

    static func linuxLayout(_ index: Int) -> String { index == 0 ? "EFI" : "Linux" }
    /// Windows starts from its own EFI partition, not Aurora's.
    static func windowsLayout(_ index: Int) -> String { index == 2 ? "Windows" : "EFI" }

    /// The types a template's three partitions must have, by its layout kind.
    static func expected(_ index: Int, template: [String: Any]) -> String {
      template["layout_kind"] as? String == WindowsSetupContract.layoutKind
        ? windowsLayout(index) : linuxLayout(index)
    }

    /// Whether the two partitions after Aurora's EFI partition are one
    /// system's: Linux's, or Windows' own EFI partition and its volume.
    static func isSystemPair(_ first: String, _ second: String) -> Bool {
      [(NativePartitionType.linux, NativePartitionType.linux), (.efi, .windows)].contains {
        $0.0.reportedName == first && $0.1.reportedName == second
      }
    }
  }
#endif
