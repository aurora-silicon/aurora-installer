extension DistributionDescriptor {
  /// Windows 11 on Arm, from the disc image the person downloads from
  /// Microsoft. Aurora supplies only what starts it on this Mac and the
  /// drivers. Microsoft's logo is not used.
  public static let windows = DistributionDescriptor(
    distribution: .windows, title: "Windows 11", shortTitle: "Windows 11",
    desktops: [.windows],
    noticeMarkdown:
      "Windows is a trademark of the Microsoft group of companies. Aurora Installer is not "
      + "provided or endorsed by Microsoft. You download Windows from Microsoft and need your "
      + "own license.",
    payloadLayouts: [.init(WindowsSetupContract.layoutKind, filesystem: "ntfs")],
    capabilities: [.microsoftImage], availability: .developerOnly, targetFamily: .windows,
    summary: "Experimental, from Microsoft’s image")
}
