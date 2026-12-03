extension DistributionDescriptor {
  /// Debian's marks may not be part of a product name, so the entry is
  /// Aurora with a factual description. The tile shows the Debian Open Use
  /// Logo only to say what the entry installs, never as Aurora's branding.
  /// Developer mode only until its signed
  /// catalog is live in aurora-distributions; then make it `.everyone`.
  public static let debian = DistributionDescriptor(
    distribution: .debian, title: "Aurora, based on Debian testing", shortTitle: "Debian",
    tileSubtitle: "Testing", desktops: [.kde, .gnome, .minimal],
    noticeMarkdown:
      "Aurora, based on Debian testing, is not provided or endorsed by the Debian project. "
      + "Debian is a registered trademark owned by Software in the Public Interest, Inc.",
    payloadLayouts: [.init("debian-btrfs-v1", filesystem: "btrfs")],
    availability: .developerOnly,
    summary: "Testing branch", logo: "debian")
}
