#if os(macOS)
  import AuroraAppleInstallerTrustCore

  /// Distributions that exist only in tests, built as a new distribution's
  /// file would build them. They prove the chooser needs no change per
  /// distribution. Their notices are placeholders, not reviewed wording.
  enum DistributionFixtures {
    /// One desktop that no registered distribution offers.
    static let steamOS = DistributionDescriptor(
      distribution: AuroraDistribution(id: "steamos"), title: "SteamOS for Aurora",
      shortTitle: "SteamOS",
      desktops: [
        DesktopDescriptor(
          AuroraDesktop(id: "gamemode"), title: "Game Mode", blurb: "Big-screen gaming",
          illustration: .shell)
      ],
      noticeMarkdown:
        "SteamOS for Aurora is a test fixture and is not provided or endorsed by Valve.",
      availability: .developerOnly)

    /// Like Omarchy, but with two tiling desktops, one of them new.
    static let omarchyNext = DistributionDescriptor(
      distribution: AuroraDistribution(id: "omarchynext"), title: "Omarchy Next Aurora",
      shortTitle: "Omarchy Next",
      desktops: [
        .hyprland,
        DesktopDescriptor(
          AuroraDesktop(id: "niri"), title: "niri", blurb: "Scrolling tiling",
          illustration: .tiling),
      ],
      noticeMarkdown:
        "Omarchy Next Aurora is a test fixture and is not provided or endorsed by the Omarchy "
        + "project. See [omarchy.org](https://omarchy.org/).",
      availability: .developerOnly)

    /// Today's four, then the two fixtures: a test-only registry.
    static let registry: [DistributionDescriptor] =
      [.fedora, .arch, .nixos, .debian, steamOS, omarchyNext]

    static let inventedExtras: [DistributionDescriptor] = [
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "solstice-test"), title: "Aurora Solstice",
        shortTitle: "Solstice", desktops: [.kde, .gnome, .minimal],
        noticeMarkdown: "Aurora Solstice is a test fixture.", availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "northstar-test"), title: "Aurora Northstar",
        shortTitle: "Northstar", desktops: [.gnome, .minimal],
        noticeMarkdown: "Aurora Northstar is a test fixture.", availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "cascade-test"), title: "Aurora Cascade",
        shortTitle: "Cascade", desktops: [.kde, .minimal],
        noticeMarkdown: "Aurora Cascade is a test fixture.", availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "boreal-test"), title: "Aurora Boreal",
        shortTitle: "Boreal", desktops: [.kde, .gnome, .minimal],
        noticeMarkdown: "Aurora Boreal is a test fixture.", availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "kestrel-test"), title: "Aurora Kestrel",
        shortTitle: "Kestrel",
        desktops: [
          DesktopDescriptor(
            AuroraDesktop(id: "kestrel-desktop"), title: "Kestrel",
            blurb: "Single-desktop system", illustration: .panel)
        ],
        noticeMarkdown: "Aurora Kestrel is a test fixture.", availability: .developerOnly),
      DistributionDescriptor(
        distribution: AuroraDistribution(id: "tundra-test"), title: "Aurora Tundra",
        shortTitle: "Tundra", desktops: [.gnome],
        noticeMarkdown: "Aurora Tundra is a test fixture.", availability: .developerOnly),
    ]

    /// Four total rows (3 installable + Omarchy link).
    static let fourEntries: [DistributionDescriptor] = [.fedora, .arch, .nixos]

    /// Nine total rows (5 installable + 3 invented + Omarchy link).
    static let nineEntries: [DistributionDescriptor] =
      [.fedora, .arch, .nixos, .debian, .ubuntu] + Array(inventedExtras.prefix(3))

    /// Twelve total rows (5 installable + 6 invented + Omarchy link).
    static let twelveEntries: [DistributionDescriptor] =
      [.fedora, .arch, .nixos, .debian, .ubuntu] + inventedExtras
  }
#endif
