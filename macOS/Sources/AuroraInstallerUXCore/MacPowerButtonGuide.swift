#if os(macOS)
  public enum MacPowerButtonGuide: String, Equatable, Sendable {
    case notebook, proTouchID, desktopRear, desktopUnderside, generic

    public init(deviceIdentifier: String, modelIdentifier: String) {
      // Apple's 2024+ Mac mini (M4 and later) moved its power button to the underside.
      // This is presentation metadata, not an installation support gate.
      if ["Mac16,10", "Mac16,11"].contains(modelIdentifier) {
        self = .desktopUnderside
        return
      }
      let entry = MacModelNames.entry(for: deviceIdentifier)
      switch (entry?.family, entry?.chipGeneration) {
      case ("MacBook Pro", _):
        // The two 13-inch Apple silicon Pros have a Touch Bar instead of a full-height row.
        self = entry?.hasTouchBar == true ? .notebook : .proTouchID
      case ("MacBook Air", _), ("MacBook Neo", _): self = .notebook
      case ("Mac mini", "M1"), ("Mac mini", "M2"): self = .desktopRear
      case ("Mac mini", _): self = .desktopUnderside
      case ("Mac Studio", _): self = .desktopRear
      default: self = .generic
      }
    }

    public var assetName: String? {
      switch self {
      case .notebook: "MacBookPowerButton"
      case .proTouchID: "MacBookProPowerButton"
      case .desktopRear: "MacDesktopPowerButton"
      case .desktopUnderside, .generic: nil
      }
    }

    public var location: String {
      switch self {
      case .notebook: "The power button is at the top right of the keyboard."
      case .proTouchID: "The Touch ID key at the top right of the keyboard is the power button."
      case .desktopRear: "The power button is on the back of your Mac."
      case .desktopUnderside: "The power button is on the underside of your Mac mini."
      case .generic: "Use the power button on your Mac."
      }
    }

    public var holdInstruction: String {
      switch self {
      case .desktopRear: "Hold the rear power button until startup options appear."
      case .desktopUnderside: "Hold the underside power button until startup options appear."
      case .proTouchID: "Hold the Touch ID key until startup options appear."
      case .notebook, .generic: "Hold the power button until startup options appear."
      }
    }
  }
#endif
