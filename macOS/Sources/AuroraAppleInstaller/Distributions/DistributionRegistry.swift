/// The single list of distributions. Array order is chooser order; a
/// new distribution is one line here plus its descriptor file.
public enum DistributionRegistry {
  public static let all: [DistributionDescriptor] = [
    .fedora, .arch, .nixos, .debian, .ubuntu, .omarchy,
  ]

  /// What this build can install: every entry that is not hidden.
  public static var installable: [DistributionDescriptor] {
    all.filter { $0.availability != .hidden }
  }

  public static func descriptor(for distribution: AuroraDistribution) -> DistributionDescriptor? {
    all.first { $0.distribution == distribution }
  }

  /// Every full and earlier name, hidden entries included, for recognizing
  /// existing installations.
  public static var recognizedTitles: [String] {
    all.flatMap { [$0.title, $0.startupName] + $0.legacyTitles }
  }

  private static let recognizedTitleSet = Set(recognizedTitles)

  /// Returns the recognized base title when `title` is either a known title or
  /// a numbered copy (`"<title> N"`, with `N >= 2`) created when a
  /// distribution is installed beside an earlier copy of the same one.
  public static func recognizedBaseTitle(for title: String) -> String? {
    if recognizedTitleSet.contains(title) { return title }
    guard let space = title.lastIndex(of: " ") else { return nil }
    let suffix = title[title.index(after: space)...]
    guard let first = suffix.first, first != "0",
      suffix.allSatisfy({ $0.isASCII && $0.isNumber }),
      let number = Int(suffix), number >= 2
    else { return nil }
    let base = String(title[..<space])
    return recognizedTitleSet.contains(base) ? base : nil
  }

  /// Whether `title` names an installation made by this installer, including
  /// numbered copies such as "Aurora Fedora Remix 2" or "Aurora Fedora Remix 3".
  public static func isRecognizedTitle(_ title: String) -> Bool {
    recognizedBaseTitle(for: title) != nil
  }

  /// The name a new startup volume gets for a payload's `default_os_name`:
  /// the entry's startup name when the payload names the entry by its full
  /// name, and the payload's own name otherwise (earlier and unknown names
  /// stay as published).
  public static func startupVolumeName(forPayloadName name: String) -> String {
    guard let entry = all.first(where: { $0.title == name }) else { return name }
    return entry.startupName
  }

  /// A signed payload layout's filesystem and the profiles that may name
  /// it: every profile of every entry that declares the layout, hidden
  /// entries included (callers still require an installable profile).
  public static func payloadLayout(_ kind: String) -> (filesystem: String, profileIDs: Set<String>)?
  {
    let declaring = all.filter { distribution in
      distribution.payloadLayouts.contains { $0.kind == kind }
    }
    guard let layout = declaring.first?.payloadLayouts.first(where: { $0.kind == kind }) else {
      return nil
    }
    return (layout.filesystem, Set(declaring.flatMap(\.profileIDs)))
  }

  /// Whether a profile id, installable or not, belongs to an entry whose
  /// payload must carry a GRUB that finds Boot by filesystem UUID.
  public static func requiresPortableGRUB(_ profileID: String) -> Bool {
    all.contains {
      $0.capabilities.contains(.requiresPortableGRUB) && profileID.hasPrefix($0.id + "-")
    }
  }

  /// Every desktop any entry offers, first appearance first.
  static var desktops: [DesktopDescriptor] {
    var seen = Set<AuroraDesktop>()
    return all.flatMap(\.desktops).filter { seen.insert($0.desktop).inserted }
  }

  public static func desktop(for desktop: AuroraDesktop) -> DesktopDescriptor? {
    desktops.first { $0.desktop == desktop }
  }
}
