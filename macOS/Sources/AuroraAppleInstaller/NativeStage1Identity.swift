#if os(macOS)
  import Foundation

  extension PreparedInstallerAssets {
    /// Only a network download benefits. Keep local payloads and existing
    /// downloads on the usual path, including their full verification.
    public var canCheckStage1Locally: Bool {
      guard VerifiedArtifactStager().requiresNetwork(for: payload.artifact),
        !FileManager.default.fileExists(atPath: payload.fileURL.path),
        let data = try? NativeInstallationMetadata.authenticatedData(metadata)
      else { return false }
      return NativeStage1Identity(metadata: data) != nil
    }
  }

  /// A match can only end an update without writing. The full verified
  /// payload remains the sole source of any files staged for Recovery.
  struct NativeStage1Identity {
    let digest: SHA256Digest

    init?(metadata: Data) {
      guard let template = try? NativePayloadPreflight.target(metadata),
        template["extras"] == nil, template["allowed_device_classes"] == nil,
        template["excluded_device_classes"] == nil,
        let boot = try? NativeBootChain.machODeclaration(template: template), boot.stage1,
        let identity = template["aurora_stage1_identity"] as? [String: String],
        Set(identity.keys) == ["kind", "sha256"], identity["kind"] == "macho-cfg01-v1",
        let hex = identity["sha256"], let digest = SHA256Digest(hexadecimal: hex)
      else { return nil }
      self.digest = digest
    }

    /// Match assemble-distribution-payload.py. Keep the version and every
    /// byte outside the v1 settings and their CRC. Check the personalized
    /// bytes separately by repeating the actual fill for this installation.
    static func normalizedDigest(_ object: Data) -> SHA256Digest? {
      let marker = Data("AURORA-S1-CFG01\0".utf8)
      guard let field = object.range(of: marker),
        object.range(of: marker, in: (field.lowerBound + 1)..<object.endIndex) == nil,
        object.endIndex - field.upperBound >= 244,
        object[field.upperBound...].prefix(4).elementsEqual([1, 0, 0, 0])
      else { return nil }
      var canonical = object
      canonical.resetBytes(in: (field.upperBound + 4)..<(field.upperBound + 244))
      return SHA256Digest(hashing: canonical)
    }

    func unchanged(
      staging: NativeStage1UpdateStaging, records: NativeStage1UpdateRecords,
      binding: NativeStage1UpdateBinding
    ) -> Bool {
      let directory = NativeStage1Update.installData + "/AuraPayloads/"
      let limit = NativeStage1UpdateCandidate.maximumBytes
      guard
        let object = try? staging.system.read(directory + "macho/aura-boot.macho", maximum: limit),
        Self.normalizedDigest(object) == digest,
        let raw = try? staging.system.read(directory + "raw/aura-raw.bin", maximum: limit),
        let candidate = try? NativeStage1UpdateCandidate(
          stage1: raw, machO: object, executeWindow: binding.executeWindow,
          windowMilliseconds: 0, legacy: false, espUUID: binding.espUUID),
        candidate.raw == raw, candidate.machO == object
      else { return false }
      return NativeStage1Update.decide(candidate, records: records) == .unchanged
    }
  }
#endif
