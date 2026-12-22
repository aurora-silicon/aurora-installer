extension DistributionDescriptor {
  /// Built only with AURORA_ENABLE_STEAMOS=1. Its payload's Boot holds the
  /// SteamOS first-boot installer; Root is a placeholder that first boot
  /// replaces with SteamOS's own A/B partitions in the same extent. When asked
  /// to encrypt, it asks for the password and encrypts home and both var
  /// partitions; the system partitions hold Valve's public files.
  public static let steamos = DistributionDescriptor(
    distribution: .steamos, title: "Aurora SteamOS", shortTitle: "SteamOS",
    desktops: [.gamemode],
    noticeMarkdown:
      "Aurora SteamOS is unofficial: it downloads Valve's SteamOS for ARM from Valve on first boot "
      + "and adds Aurora's hardware support. It is not provided, endorsed or supported by "
      + "Valve. SteamOS and Steam are trademarks of Valve Corporation.",
    payloadLayouts: [.init("steamos-ab-v1", filesystem: "ext4")],
    capabilities: [.desktopChoice, .encryption, .macNames, .macWireless],
    availability: steamOSAvailability)
}

#if AURORA_ENABLE_STEAMOS
  private let steamOSAvailability = DistributionDescriptor.Availability.everyone
#else
  private let steamOSAvailability = DistributionDescriptor.Availability.hidden
#endif
