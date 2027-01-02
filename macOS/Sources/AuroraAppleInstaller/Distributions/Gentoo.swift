extension DistributionDescriptor {
  /// The chooser entry is Aurora with a factual description; its startup volume
  /// is "Aurora Gentoo". Gentoo's guidelines allow the logo to identify a
  /// Gentoo-based product that claims no endorsement and links to gentoo.org.
  /// Developer mode only until a signed catalog is live in aurora-distributions
  /// and a Mac has passed; then make it `.everyone`.
  public static let gentoo = DistributionDescriptor(
    distribution: .gentoo, title: "Aurora, based on Gentoo", shortTitle: "Gentoo",
    desktops: [.kde, .gnome, .minimal],
    noticeMarkdown:
      "Aurora, based on Gentoo, is not provided or endorsed by the Gentoo project. "
      + "Official Gentoo is available at [gentoo.org](https://www.gentoo.org/). "
      + "Gentoo is a trademark of the Gentoo Foundation, Inc.",
    payloadLayouts: [.init("gentoo-btrfs-v1", filesystem: "btrfs")],
    availability: .developerOnly,
    summary: "Source-based, rolling", logo: "gentoo")
}
