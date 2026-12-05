#if os(macOS)
  import Foundation
  import XCTest

  @testable import AuroraAppleInstallerTrustCore

  /// Pins the registry to the values the per-distribution switches held
  /// before descriptors replaced them, byte for byte.
  final class DistributionRegistryTests: XCTestCase {
    private struct Expected {
      let id: String
      let title: String
      let shortTitle: String
      let tileSubtitle: String?
      let desktops: [String]
      let defaultDesktop: String
      let notice: String
      let legacyTitles: [String]
      let layouts: [String: String]
      let availability: DistributionDescriptor.Availability
      let supportsDesktop: Bool
      let targetFamily: DistributionDescriptor.TargetFamily
    }

    /// The package defines AURORA_ENABLE_OMARCHY for the library only, from
    /// the same environment variable.
    private static let omarchyAvailability: DistributionDescriptor.Availability =
      ProcessInfo.processInfo.environment["AURORA_ENABLE_OMARCHY"] == "1" ? .everyone : .hidden

    private static let expected = [
      Expected(
        id: "fedora", title: "Aurora Fedora Remix", shortTitle: "Fedora Remix", tileSubtitle: nil,
        desktops: ["kde", "gnome", "minimal"], defaultDesktop: "gnome",
        notice:
          "Aurora Fedora Remix contains modified Fedora® software and is not provided or "
          + "supported by the Fedora Project. Official Fedora is available at "
          + "[fedoraproject.org](https://fedoraproject.org/). Fedora is a registered trademark "
          + "of Red Hat, Inc., or its subsidiaries in the United States and other countries.",
        legacyTitles: ["Fedora Aurora Remix"], layouts: ["fedora-btrfs-v1": "btrfs"],
        availability: .everyone, supportsDesktop: true, targetFamily: .linux),
      Expected(
        id: "arch", title: "Aurora Alarm", shortTitle: "Arch Linux ARM", tileSubtitle: nil,
        desktops: ["kde", "gnome", "minimal"], defaultDesktop: "kde",
        notice:
          "Aurora Alarm is based on Arch Linux ARM and is not provided or endorsed by the "
          + "Arch Linux or Arch Linux ARM projects.",
        legacyTitles: ["Aurora ALARM"],
        layouts: ["alarm-ext4-v1": "ext4", "alarm-btrfs-v1": "btrfs"], availability: .everyone,
        supportsDesktop: true, targetFamily: .linux),
      Expected(
        id: "nixos", title: "Aurora NixOS", shortTitle: "NixOS", tileSubtitle: nil,
        desktops: ["kde", "gnome", "minimal"], defaultDesktop: "kde",
        notice:
          "Aurora NixOS is based on NixOS and is not provided or endorsed by the NixOS project.",
        legacyTitles: [], layouts: ["nixos-ext4-v1": "ext4", "nixos-btrfs-v1": "btrfs"],
        availability: .everyone, supportsDesktop: true, targetFamily: .linux),
      Expected(
        id: "windows11", title: "Windows 11", shortTitle: "Windows 11", tileSubtitle: "ARM64",
        desktops: ["arm64"], defaultDesktop: "arm64",
        notice:
          "Windows 11 support is an independent Aurora project and is not provided, supported or "
          + "endorsed by Microsoft. Microsoft and Windows are trademarks of the Microsoft group "
          + "of companies.",
        legacyTitles: [], layouts: [:], availability: .everyone, supportsDesktop: false,
        targetFamily: .windows),
      Expected(
        id: "debian", title: "Aurora, based on Debian testing", shortTitle: "Debian",
        tileSubtitle: "Testing", desktops: ["kde", "gnome", "minimal"], defaultDesktop: "kde",
        notice:
          "Aurora, based on Debian testing, is not provided or endorsed by the Debian project. "
          + "Debian is a registered trademark owned by Software in the Public Interest, Inc.",
        legacyTitles: [], layouts: ["debian-btrfs-v1": "btrfs"], availability: .developerOnly,
        supportsDesktop: true, targetFamily: .linux),
      Expected(
        id: "omarchy", title: "Omarchy Aurora", shortTitle: "Omarchy", tileSubtitle: nil,
        desktops: ["hyprland"], defaultDesktop: "hyprland",
        notice:
          "Omarchy Aurora combines Omarchy with Aurora's Arch Linux ARM hardware stack and is "
          + "not provided or endorsed by the Omarchy project.",
        legacyTitles: ["Omarchy"], layouts: ["alarm-btrfs-v1": "btrfs"],
        availability: omarchyAvailability, supportsDesktop: true, targetFamily: .linux),
    ]

    func testEveryDescriptorKeepsTheValuesTheSwitchesHeld() {
      XCTAssertEqual(DistributionRegistry.all.map(\.id), Self.expected.map(\.id))
      for (descriptor, expected) in zip(DistributionRegistry.all, Self.expected) {
        let id = expected.id
        XCTAssertEqual(Array(descriptor.title.utf8), Array(expected.title.utf8), id)
        XCTAssertEqual(Array(descriptor.shortTitle.utf8), Array(expected.shortTitle.utf8), id)
        XCTAssertEqual(descriptor.tileSubtitle, expected.tileSubtitle, id)
        XCTAssertEqual(descriptor.desktops.map(\.desktop.rawValue), expected.desktops, id)
        XCTAssertEqual(descriptor.defaultDesktop.rawValue, expected.defaultDesktop, id)
        XCTAssertEqual(Array(descriptor.noticeMarkdown.utf8), Array(expected.notice.utf8), id)
        XCTAssertEqual(descriptor.legacyTitles, expected.legacyTitles, id)
        XCTAssertEqual(
          Dictionary(
            uniqueKeysWithValues: descriptor.payloadLayouts.map { ($0.kind, $0.filesystem) }),
          expected.layouts, id)
        XCTAssertEqual(descriptor.availability, expected.availability, id)
        XCTAssertEqual(descriptor.targetFamily, expected.targetFamily, id)
        XCTAssertEqual(descriptor.profileIDs, expected.desktops.map { id + "-" + $0 }, id)
        XCTAssertEqual(descriptor.supportsDesktop, expected.supportsDesktop, id)
        XCTAssertEqual(descriptor.capabilities.contains(.requiresPortableGRUB), id == "nixos", id)
        // The id type's lookups give the same values.
        XCTAssertEqual(descriptor.distribution.title, expected.title)
        XCTAssertEqual(descriptor.distribution.shortTitle, expected.shortTitle)
        XCTAssertEqual(descriptor.distribution.tileSubtitle, expected.tileSubtitle)
        XCTAssertEqual(descriptor.distribution.availableDesktops.map(\.rawValue), expected.desktops)
        XCTAssertEqual(descriptor.distribution.defaultDesktop.rawValue, expected.defaultDesktop)
      }
    }

    func testDesktopsKeepTheirTitlesBlurbsAndPreviews() {
      let desktops = DistributionRegistry.desktops
      XCTAssertEqual(
        desktops.map(\.desktop.rawValue), ["kde", "gnome", "minimal", "arm64", "hyprland"])
      XCTAssertEqual(
        desktops.map(\.title), ["KDE Plasma", "GNOME", "Minimal (shell)", "ARM64", "Hyprland"])
      XCTAssertEqual(
        desktops.map { Array($0.blurb.utf8) },
        [
          "Familiar and customizable", "Clean and focused", "Lightweight shell",
          "Windows 11 for ARM64", "Omarchy\u{2019}s tiling desktop",
        ].map { Array($0.utf8) })
      XCTAssertEqual(desktops.map(\.screenshot), ["KDE-Desktop", "GNOME-Desktop", nil, nil, nil])
      XCTAssertEqual(desktops.map(\.illustration), [.panel, .topBar, .shell, .panel, .tiling])
      XCTAssertEqual(AuroraDesktop.allCases, [.kde, .gnome, .minimal, .arm64, .hyprland])
      for desktop in desktops {
        XCTAssertEqual(desktop.desktop.title, desktop.title)
      }
      // Every distribution shares one descriptor per desktop.
      for distribution in DistributionRegistry.all {
        for desktop in distribution.desktops {
          XCTAssertEqual(desktops.first { $0.desktop == desktop.desktop }, desktop)
        }
      }
    }

    func testPersistedIdsAndProfileIdsAreUnchanged() throws {
      XCTAssertEqual(
        AuroraDistribution.allCases.map(\.rawValue),
        ["fedora", "arch", "nixos", "windows11", "debian", "omarchy"])
      let optedIn = Self.omarchyAvailability == .everyone
      XCTAssertEqual(
        AuroraDistribution.installable,
        [.fedora, .arch, .nixos, .windows11, .debian] + (optedIn ? [.omarchy] : []))
      let encoder = JSONEncoder()
      encoder.outputFormatting = .sortedKeys
      let selection = AuroraInstallationSelection(distribution: .fedora, desktop: .gnome)
      let data = try encoder.encode(selection)
      XCTAssertEqual(
        String(decoding: data, as: UTF8.self), #"{"desktop":"gnome","distribution":"fedora"}"#)
      XCTAssertEqual(
        try JSONDecoder().decode(AuroraInstallationSelection.self, from: data), selection)
      XCTAssertEqual(
        String(decoding: try encoder.encode([AuroraDistribution.nixos]), as: UTF8.self),
        #"["nixos"]"#)
      // Unknown ids are refused, as the enum's raw values were.
      XCTAssertNil(AuroraDistribution(rawValue: "steamos"))
      XCTAssertNil(AuroraDesktop(rawValue: "gamemode"))
      XCTAssertEqual(AuroraDistribution(rawValue: "windows11"), .windows11)
      XCTAssertEqual(AuroraDesktop(rawValue: "arm64"), .arm64)
      XCTAssertEqual(AuroraDistribution(rawValue: "omarchy"), .omarchy)
      XCTAssertEqual(AuroraDesktop(rawValue: "hyprland"), .hyprland)
      for json in [
        #"{"desktop":"gnome","distribution":"steamos"}"#,
        #"{"desktop":"gamemode","distribution":"fedora"}"#,
      ] {
        XCTAssertThrowsError(
          try JSONDecoder().decode(AuroraInstallationSelection.self, from: Data(json.utf8)))
      }
      // Logs and labels interpolate the bare id, as the enum cases did.
      XCTAssertEqual("\(AuroraDistribution.debian)-\(AuroraDesktop.minimal)", "debian-minimal")
      XCTAssertEqual(AuroraInstallationSelection(distribution: .arch).profileID, "arch-kde")
      XCTAssertEqual(
        AuroraInstallationSelection(distribution: .windows11).profileID, "windows11-arm64")
      XCTAssertEqual(AuroraInstallationSelection().summary, "Aurora Fedora Remix · GNOME")
      XCTAssertEqual(AuroraInstallationSelection(distribution: .windows11).summary, "Windows 11")
    }

    func testRecognizedTitlesAndESPLabelsAreUnchanged() {
      let titles: Set<String> = [
        "Aurora Fedora Remix", "Aurora Alarm", "Aurora NixOS", "Windows 11", "Omarchy Aurora",
        "Aurora, based on Debian testing", "Fedora Aurora Remix", "Aurora ALARM", "Omarchy",
      ]
      XCTAssertEqual(NativeKnownInstallations.recognizedTitles, titles)
      // InstallConfESPLocator adds "EFI - OMARC" itself; "Omarchy" maps to it.
      let labels = Set(
        DistributionRegistry.recognizedTitles.map(NativeKnownInstallations.espLabel(for:)))
      XCTAssertEqual(
        labels.union([InstallConfESPLocator.volumeName]),
        Set(
          titles.subtracting(["Omarchy"]).map(NativeKnownInstallations.espLabel(for:))
            + ["EFI - OMARC"]))
    }

    func testPayloadLayoutsBindTheProfilesThePreflightTableDid() {
      // The table NativePayloadPreflight held: layout -> (distribution, filesystem),
      // each distribution's three desktops, and omarchy-hyprland on ALARM btrfs.
      let table = [
        "fedora-btrfs-v1": ("fedora", "btrfs"), "alarm-ext4-v1": ("arch", "ext4"),
        "alarm-btrfs-v1": ("arch", "btrfs"), "nixos-ext4-v1": ("nixos", "ext4"),
        "nixos-btrfs-v1": ("nixos", "btrfs"), "debian-btrfs-v1": ("debian", "btrfs"),
      ]
      let kinds = Set(DistributionRegistry.all.flatMap { $0.payloadLayouts.map(\.kind) })
      XCTAssertEqual(kinds, Set(table.keys))
      for (kind, contract) in table {
        let derived = DistributionRegistry.payloadLayout(kind)
        XCTAssertEqual(derived?.filesystem, contract.1, kind)
        XCTAssertEqual(
          derived?.profileIDs,
          Set(
            ["kde", "gnome", "minimal"].map { contract.0 + "-" + $0 }
              + (kind == "alarm-btrfs-v1" ? ["omarchy-hyprland"] : [])), kind)
      }
      XCTAssertNil(DistributionRegistry.payloadLayout("steamos-ab-v1"))
      for profile in ["nixos-kde", "nixos-gnome", "nixos-minimal", "nixos-other"] {
        XCTAssertTrue(DistributionRegistry.requiresPortableGRUB(profile), profile)
      }
      for profile in ["fedora-kde", "arch-gnome", "debian-minimal", "omarchy-hyprland", "nixos"] {
        XCTAssertFalse(DistributionRegistry.requiresPortableGRUB(profile), profile)
      }
      XCTAssertEqual(DistributionRegistry.targetFamily(forProfile: "windows11-arm64"), .windows)
      XCTAssertEqual(DistributionRegistry.targetFamily(forProfile: "fedora-gnome"), .linux)
      XCTAssertEqual(DistributionRegistry.targetFamily(forProfile: "arch-kde"), .linux)
      XCTAssertNil(DistributionRegistry.targetFamily(forProfile: "windows11-kde"))
      XCTAssertNil(DistributionRegistry.targetFamily(forProfile: "unknown-profile"))
    }

    func testLogosAreOnlyThoseTheProjectsTermsAllow() {
      // Fedora Remix, NixOS and Debian logos are licensed for identification;
      // Arch Linux ARM's logo is shown on the Arch Linux ARM choice only under
      // written permission (2026-12-02). BrandSources/manifest.json records
      // each asset's source, licence, and permission.
      XCTAssertEqual(
        Dictionary(uniqueKeysWithValues: DistributionRegistry.all.map { ($0.id, $0.logo) }),
        [
          "fedora": "fedora", "arch": "arch", "nixos": "nixos", "windows11": nil,
          "omarchy": "omarchy", "debian": "debian",
        ])
    }

    func testEveryEntryIsWellFormed() {
      XCTAssertEqual(Set(DistributionRegistry.all.map(\.id)).count, DistributionRegistry.all.count)
      for distribution in DistributionRegistry.all {
        let id = distribution.id
        XCTAssertFalse(distribution.desktops.isEmpty, id)
        XCTAssertNotNil(distribution.desktop(distribution.defaultDesktop), id)
        XCTAssertEqual(
          Set(distribution.desktops.map(\.desktop)).count, distribution.desktops.count, id)
        XCTAssertTrue(distribution.noticeMarkdown.contains("not provided"), id)
        XCTAssertFalse(distribution.title.isEmpty, id)
        XCTAssertLessThanOrEqual(distribution.tileSubtitle?.count ?? 0, 18, id)
        XCTAssertFalse(id.contains("-"), "\(id): profile ids split at the first hyphen")
      }
    }
  }
#endif
