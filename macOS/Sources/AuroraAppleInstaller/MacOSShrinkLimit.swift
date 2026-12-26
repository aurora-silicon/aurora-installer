#if os(macOS)
  import Foundation

  /// Recognizes a macOS container that APFS won't shrink at all, and says
  /// roughly how much has to be freed before it does.
  ///
  /// The installer never goes below APFS's preferred minimum. While that
  /// minimum is below the container's size, every byte freed lowers it and the
  /// ordinary shortfall is right. At the container's size it is cut off: the
  /// first bytes freed change nothing, so the ordinary shortfall is too small.
  public enum MacOSShrinkLimit {
    /// An estimate, used only in the message and never to plan a resize. On
    /// the Macs we measured, the preferred minimum was the used space plus
    /// 7.1 to 7.8 percent of it, plus 10 GiB.
    static let minimumPercentOfUsed: UInt64 = 108
    static let preferredExtraBytes: UInt64 = 10 << 30

    /// `error` unchanged, unless it is a size refusal for the macOS container
    /// and APFS currently allows no shrinking of it.
    public static func explaining(
      _ error: InstallerAllocationRecommendationError, inventory: ValidatedEngineInventory,
      target: InstallerPlanTarget? = nil, storage: APFSStorageInspection, reservedBytes: UInt64
    ) -> InstallerAllocationRecommendationError {
      guard case .insufficientSpace(let required, let available) = error,
        storage.minimumPreferredSizeBytes == storage.containerSizeBytes
      else { return error }
      // Files deleted in macOS help only a shrink of macOS itself.
      let candidates = inventory.candidates.filter {
        ["free", "resize"].contains($0.kind) && (target?.matches($0) ?? true)
      }
      guard candidates.count == 1, let candidate = candidates.first, candidate.kind == "resize",
        candidate.sourceIdentifier == storage.physicalStoreIdentifier
      else { return error }

      var remaining = storage.containerSizeBytes
      for bytes in [candidate.minimumInstallBytes, reservedBytes, preferredExtraBytes] {
        guard remaining > bytes else { return error }
        remaining -= bytes
      }
      let used = storage.containerSizeBytes - storage.containerFreeBytes
      let allowedUse = remaining / minimumPercentOfUsed * 100
      let shortfall = required - min(required, available)
      let estimate = used - min(used, allowedUse)
      // macOS's own reserve is the tighter limit: the exact number is right.
      guard estimate > shortfall else { return error }
      return .macOSCannotShrink(
        freeBytes: storage.containerFreeBytes, estimatedShortfallBytes: estimate)
    }
  }
#endif
