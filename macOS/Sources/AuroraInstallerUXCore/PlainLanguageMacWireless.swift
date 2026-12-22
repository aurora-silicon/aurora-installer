#if os(macOS)
  extension PlainLanguage {
    public static let macWirelessTitle = "Use Wi-Fi and Bluetooth from macOS"
    /// `system` is the chosen system's name, such as "SteamOS".
    public static func macWirelessDetail(_ system: String) -> String {
      "\(system) copies the Wi-Fi passwords and Bluetooth pairings macOS keeps in this Mac’s startup memory, so you don’t set them up again. The installer doesn’t read them."
    }
  }
#endif
