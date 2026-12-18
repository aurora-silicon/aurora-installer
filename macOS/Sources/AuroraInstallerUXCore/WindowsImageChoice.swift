#if os(macOS)
  import AuroraAppleInstallerTrustCore
  import Foundation
  import Observation

  /// The Microsoft disc image the person picked for a Windows installation,
  /// and whether it is the one the signed release names.
  @MainActor @Observable
  public final class WindowsImageChoice {
    public static let shared = WindowsImageChoice()

    public enum State: Equatable, Sendable {
      case none
      case checking(Double)
      case ready
      case refused(String)
    }

    public nonisolated static let differentImage =
      "This isn’t the file this version of Aurora Installer works with, or it didn’t finish "
      + "downloading."
    public nonisolated static let unreadableImage = "The file couldn’t be read."

    /// What the plan's release installs; nil for every other system.
    public private(set) var contract: WindowsSetupContract?
    public private(set) var state = State.none
    public private(set) var image: URL?
    public var edition = 0
    private var check: Task<Void, Never>?

    public init() {}

    /// A plan's release replaces the last one. A checked file stays checked
    /// when the release still names it.
    public func use(_ contract: WindowsSetupContract?) {
      guard contract != self.contract else { return }
      let sameImage =
        contract != nil && contract?.imageDigest == self.contract?.imageDigest
      self.contract = contract
      if contract?.editions.contains(where: { $0.index == edition }) != true {
        edition = Self.preferredEdition(contract)
      }
      if !sameImage { clear() }
    }

    static func preferredEdition(_ contract: WindowsSetupContract?) -> Int {
      contract.map { contract in
        (contract.editions.first { $0.name.hasSuffix(" Pro") } ?? contract.editions[0]).index
      } ?? 0
    }

    public func clear() {
      check?.cancel()
      check = nil
      image = nil
      state = .none
    }

    /// Reads the whole file, off the main actor, against the release.
    public func choose(_ url: URL) {
      guard let contract else { return }
      clear()
      image = url
      state = .checking(0)
      let report: @Sendable (Double) -> Void = { fraction in
        Task { @MainActor [weak self] in
          guard let self, self.image == url, case .checking(let last) = self.state,
            fraction > last
          else { return }
          self.state = .checking(fraction)
        }
      }
      check = Task {
        let result = await Task.detached(priority: .userInitiated) { () -> State in
          do {
            var last = 0.0
            try WindowsDiscImage.verify(url, contract: contract) { fraction in
              guard fraction - last >= 0.01 else { return }
              last = fraction
              report(fraction)
            }
            return .ready
          } catch WindowsSetupError.differentImage {
            return .refused(Self.differentImage)
          } catch {
            return .refused(Self.unreadableImage)
          }
        }.value
        guard !Task.isCancelled, self.image == url else { return }
        self.state = result
      }
    }

    /// Whether the plan may go on: always for systems that need no image.
    public var isSatisfied: Bool { contract == nil || state == .ready }

    /// What the installation is started with.
    public var selection: WindowsSetupSelection? {
      guard contract != nil, state == .ready, let image else { return nil }
      return WindowsSetupSelection(image: image, edition: edition)
    }
  }
#endif
