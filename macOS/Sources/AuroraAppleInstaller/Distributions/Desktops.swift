/// The desktops distributions share. A distribution lists the ones it offers.
extension DesktopDescriptor {
  /// KDE Plasma default desktop capture on Fedora (wallpaper by the Fedora Design Team, CC BY-SA 4.0).
  public static let kde = DesktopDescriptor(
    .kde, title: "KDE Plasma", blurb: "Familiar and customizable", screenshot: "KDE-Desktop",
    illustration: .panel)
  /// GNOME default desktop capture on Fedora (wallpaper by the Fedora Design Team, CC BY-SA 4.0).
  public static let gnome = DesktopDescriptor(
    .gnome, title: "GNOME", blurb: "Clean and focused", screenshot: "GNOME-Desktop",
    illustration: .topBar)
  public static let minimal = DesktopDescriptor(
    .minimal, title: "Minimal (shell)", blurb: "Lightweight shell", illustration: .shell)
  public static let hyprland = DesktopDescriptor(
    .hyprland, title: "Hyprland", blurb: "Omarchy’s tiling desktop", screenshot: "Omarchy-Desktop",
    illustration: .tiling)
}
