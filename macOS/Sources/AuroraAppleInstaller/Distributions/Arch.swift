extension DistributionDescriptor {
  /// Uses the Aurora Alarm title, with the notice saying "based on".
  /// Shows the Arch Linux ARM logo on the Arch Linux ARM chooser chip only,
  /// under written permission from Arch Linux ARM (2026-12-02).
  public static let arch = DistributionDescriptor(
    distribution: .arch, title: "Aurora Alarm", shortTitle: "Arch Linux ARM",
    desktops: [.kde, .gnome, .minimal],
    noticeMarkdown:
      "Aurora Alarm is based on Arch Linux ARM and is not provided or endorsed by the "
      + "Arch Linux or Arch Linux ARM projects.",
    legacyTitles: ["Aurora ALARM"],
    payloadLayouts: [
      .init("alarm-ext4-v1", filesystem: "ext4"), .init("alarm-btrfs-v1", filesystem: "btrfs"),
    ],
    availability: .everyone,
    summary: "Rolling, hands on", logo: "arch")
}
