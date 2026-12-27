#if os(macOS)
  import Darwin
  import Foundation
  import Security

  /// A system authorization. Only macOS can collect launch credentials.
  final class LaunchAuthorization: @unchecked Sendable {
    let reference: AuthorizationRef
    private let lock = NSLock()
    private var destroyRightsOnDeinit = false

    private init(_ reference: AuthorizationRef) { self.reference = reference }

    deinit {
      let flags: AuthorizationFlags = destroyRightsOnDeinit ? [.destroyRights] : []
      AuthorizationFree(reference, flags)
    }

    func markDestroyRightsOnDeinit() {
      lock.withLock { destroyRightsOnDeinit = true }
    }

    struct NotAuthorized: Error {
      let value: InstallerHelperBlessResult
    }

    static func create() -> LaunchAuthorization? {
      var reference: AuthorizationRef?
      guard AuthorizationCreate(nil, nil, [], &reference) == errAuthorizationSuccess,
        let reference
      else {
        return nil
      }
      return LaunchAuthorization(reference)
    }

    static func mapStatus(
      _ status: OSStatus, authorization: LaunchAuthorization
    ) -> Result<LaunchAuthorization, NotAuthorized> {
      switch status {
      case errAuthorizationSuccess:
        return .success(authorization)
      case errAuthorizationDenied, errAuthorizationInteractionNotAllowed:
        return .failure(NotAuthorized(value: .refused))
      case errAuthorizationCanceled:
        return .failure(NotAuthorized(value: .cancelled))
      default:
        return .failure(
          NotAuthorized(value: .failed("AuthorizationCopyRights returned \(status)")))
      }
    }

    func copyRights(_ rights: [String], allowingDialog: Bool) -> OSStatus {
      guard !rights.isEmpty else { return errAuthorizationInvalidSet }
      var flags: AuthorizationFlags = [.extendRights, .preAuthorize]
      if allowingDialog {
        flags.insert(.interactionAllowed)
      }
      var names = [UnsafeMutablePointer<CChar>]()
      names.reserveCapacity(rights.count)
      defer {
        for pointer in names { free(pointer) }
      }
      for right in rights {
        guard let duplicated = strdup(right) else {
          return errAuthorizationInternal
        }
        names.append(duplicated)
      }
      var items = names.map { pointer in
        AuthorizationItem(
          name: UnsafePointer(pointer), valueLength: 0, value: nil, flags: 0)
      }
      return items.withUnsafeMutableBufferPointer { itemPointer in
        var rightSet = AuthorizationRights(
          count: UInt32(itemPointer.count), items: itemPointer.baseAddress)
        return AuthorizationCopyRights(reference, &rightSet, nil, flags, nil)
      }
    }

    /// Exports this authorization as a 32-byte external form that the root
    /// helper can verify independently against `securityd`.
    func makeExternalForm() -> Data? {
      var form = AuthorizationExternalForm()
      guard AuthorizationMakeExternalForm(reference, &form) == errAuthorizationSuccess else {
        return nil
      }
      return withUnsafeBytes(of: &form) { Data($0) }
    }

  }

  /// Holds one opaque macOS `AuthorizationRef` for the open installer session
  /// so macOS's own `securityd` handles administrator verification (Touch ID,
  /// Apple Watch or system password dialog) without the app ever reading or
  /// storing raw passwords.
  public final class SessionAuthorization: @unchecked Sendable {
    public static let shared = SessionAuthorization()
    public static let adminRight = "system.privilege.admin"

    public enum AdminAuthorizationResult: Equatable, Sendable {
      case authorized(Data)
      case cancelled
      case refused
      case failed(String)
    }

    private let lock = NSLock()
    private var cached: LaunchAuthorization?

    public init() {}

    func authorize(
      rights: [String], allowingDialog: Bool
    ) -> Result<LaunchAuthorization, LaunchAuthorization.NotAuthorized> {
      guard let authorization = currentOrCreate() else {
        return .failure(.init(value: .failed("AuthorizationCreate failed")))
      }
      var active = authorization
      var status = active.copyRights(
        rights, allowingDialog: allowingDialog)
      if status == errAuthorizationInvalidRef {
        replaceIfCurrent(active)
        guard let fresh = currentOrCreate() else {
          return .failure(.init(value: .failed("AuthorizationCreate failed")))
        }
        active = fresh
        status = active.copyRights(rights, allowingDialog: allowingDialog)
      }
      return LaunchAuthorization.mapStatus(status, authorization: active)
    }

    /// Obtains a 32-byte `AuthorizationExternalForm` holding
    /// `system.privilege.admin` for this session. Within `securityd`'s standard
    /// credential timeout no second prompt appears; after timeout, macOS prompts
    /// again according to system policy.
    public func authorizeAdminExternalForm(
      allowingDialog: Bool = true
    ) -> AdminAuthorizationResult {
      switch authorize(rights: [Self.adminRight], allowingDialog: allowingDialog) {
      case .success(let authorization):
        guard let externalForm = authorization.makeExternalForm() else {
          return .failed("AuthorizationMakeExternalForm failed")
        }
        return .authorized(externalForm)
      case .failure(let error):
        switch error.value {
        case .cancelled:
          return .cancelled
        case .refused:
          return .refused
        default:
          return .failed(String(describing: error.value))
        }
      }
    }

    /// Revokes the session's cached rights in `securityd` and drops the handle.
    public func reset() {
      let existing = lock.withLock { () -> LaunchAuthorization? in
        defer { cached = nil }
        return cached
      }
      existing?.markDestroyRightsOnDeinit()
    }

    /// Verifies in the root helper that a 32-byte external form is currently
    /// authorized for `system.privilege.admin` in `securityd`, strictly without
    /// allowing UI interaction.
    public static func verifyAdmin(externalForm: Data) -> Bool {
      guard externalForm.count == MemoryLayout<AuthorizationExternalForm>.size else {
        return false
      }
      var form = AuthorizationExternalForm()
      withUnsafeMutableBytes(of: &form) { destination in
        _ = externalForm.copyBytes(to: destination)
      }
      var reference: AuthorizationRef?
      guard AuthorizationCreateFromExternalForm(&form, &reference) == errAuthorizationSuccess,
        let reference
      else {
        return false
      }
      defer { AuthorizationFree(reference, []) }
      let status = adminRight.withCString { rightName in
        var item = AuthorizationItem(name: rightName, valueLength: 0, value: nil, flags: 0)
        return withUnsafeMutablePointer(to: &item) { itemPointer in
          var rights = AuthorizationRights(count: 1, items: itemPointer)
          return AuthorizationCopyRights(reference, &rights, nil, [.extendRights], nil)
        }
      }
      return status == errAuthorizationSuccess
    }

    private func currentOrCreate() -> LaunchAuthorization? {
      lock.withLock {
        if let cached { return cached }
        guard let created = LaunchAuthorization.create() else { return nil }
        cached = created
        return created
      }
    }

    private func replaceIfCurrent(_ stale: LaunchAuthorization) {
      lock.withLock {
        if cached === stale { cached = nil }
      }
    }
  }
#endif
