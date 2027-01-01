import Foundation
import zlib

#if canImport(Darwin)
  import Darwin
#else
  import Glibc
#endif

/// A release payload and the metadata that names it. The finalize stage reads
/// both from local files (or a drive attached in recoveryOS), verifies their
/// release pins, then writes the ESP payload, the signed Recovery app, its
/// InstallData and the boot-chain receipts.
struct FreshPayloadFile: Equatable {
  let source: String
  let size: UInt64
  let sha256: String
}

struct FreshPayloadImagePin: Equatable {
  let size: UInt64
  let sha256: String
}

struct FreshPayloadRequest: Equatable {
  let wholeDisk: FreshWholeDiskRequest
  let payload: FreshPayloadFile
  let metadata: FreshPayloadFile
  let boot: FreshPayloadImagePin
  let root: FreshPayloadImagePin
  let deviceIdentifier: String
  let firmware: String
  let chipID: UInt64
  let allowCustomBootArguments: Bool
  let payloadName: String
  let vendorFirmwareDirectory: String?

  init(
    wholeDisk: FreshWholeDiskRequest, payload: FreshPayloadFile, metadata: FreshPayloadFile,
    boot: FreshPayloadImagePin, root: FreshPayloadImagePin, deviceIdentifier: String,
    firmware: String, chipID: UInt64, allowCustomBootArguments: Bool, payloadName: String,
    vendorFirmwareDirectory: String? = nil
  ) {
    self.wholeDisk = wholeDisk
    self.payload = payload
    self.metadata = metadata
    self.boot = boot
    self.root = root
    self.deviceIdentifier = deviceIdentifier
    self.firmware = firmware
    self.chipID = chipID
    self.allowCustomBootArguments = allowCustomBootArguments
    self.payloadName = payloadName
    self.vendorFirmwareDirectory = vendorFirmwareDirectory
  }

  /// The request in an aurora-fresh-payload request file. `chipID` is this
  /// Mac's chip as its firmware reports it: a request never chooses the chip,
  /// and one that names another is refused by the caller's hardware check.
  /// Without it (disk-image tests) the request's chipID or executeWindow says
  /// which kind of chip to plan for. Nil when a field is missing.
  static func parse(
    _ object: [String: Any], vendorDirectory: String?, chipID hardwareChip: UInt64? = nil
  ) -> (disk: String, request: FreshPayloadRequest)? {
    func number(_ key: String) -> UInt64 {
      guard let value = object[key] as? NSNumber, value.int64Value > 0 else { return 0 }
      return value.uint64Value
    }
    func file(_ key: String) -> FreshPayloadFile? {
      guard let item = object[key] as? [String: Any],
        let source = item["source"] as? String, !source.isEmpty,
        let size = item["size"] as? NSNumber, size.int64Value > 0,
        let sha = item["sha256"] as? String, sha.count == 64
      else { return nil }
      return FreshPayloadFile(source: source, size: size.uint64Value, sha256: sha.lowercased())
    }
    func imagePin(_ key: String) -> FreshPayloadImagePin? {
      guard let item = object[key] as? [String: Any],
        let size = item["size"] as? NSNumber, size.int64Value > 0,
        let sha = item["sha256"] as? String, sha.count == 64
      else { return nil }
      return FreshPayloadImagePin(size: size.uint64Value, sha256: sha.lowercased())
    }
    guard let disk = object["disk"] as? String, !disk.isEmpty,
      let label = object["label"] as? String, !label.isEmpty,
      let payload = file("payload"), let metadata = file("metadata"),
      let boot = imagePin("boot"), let root = imagePin("root"),
      let deviceIdentifier = object["deviceIdentifier"] as? String, !deviceIdentifier.isEmpty,
      let firmware = object["firmware"] as? String, !firmware.isEmpty
    else { return nil }
    // This Mac's own chip decides which boot object is written. A request
    // that names another chip, or the other boot object, is not parsed, so
    // every stage given the same chip reads a request the same way.
    let declaredChip = (object["chipID"] as? NSNumber).flatMap {
      $0.int64Value > 0 ? $0.uint64Value : nil
    }
    let declaredWindow =
      object["executeWindow"] as? Bool ?? (object["executeWindow"] as? NSNumber)?.boolValue
    let chipID: UInt64
    if let hardwareChip {
      guard declaredChip == nil || declaredChip == hardwareChip,
        declaredWindow == nil
          || declaredWindow == AuraStage1Format.usesExecuteWindow(chipID: hardwareChip)
      else { return nil }
      chipID = hardwareChip
    } else if let declaredChip {
      chipID = declaredChip
    } else if let declaredWindow {
      chipID = declaredWindow ? 0x8132 : 0x8103
    } else {
      return nil
    }
    let allowCustomBootArguments =
      (object["allowCustomBootArguments"] as? Bool
        ?? (object["allowCustomBootArguments"] as? NSNumber)?.boolValue)
      ?? (deviceIdentifier == "apple,j700")
    let payloadName =
      object["payloadName"] as? String
      ?? URL(fileURLWithPath: payload.source).lastPathComponent
    let vendor: String?
    if let vendorDirectory {
      vendor = vendorDirectory
    } else if let raw = object["vendorFirmwareDirectory"] as? String {
      guard !raw.isEmpty else { return nil }
      vendor = raw
    } else {
      vendor = nil
    }
    let request = FreshPayloadRequest(
      wholeDisk: FreshWholeDiskRequest(
        stubBytes: number("stubBytes"), espBytes: number("espBytes"),
        bootBytes: number("bootBytes"), rootMinimumBytes: number("rootMinimumBytes"), label: label),
      payload: payload, metadata: metadata, boot: boot, root: root,
      deviceIdentifier: deviceIdentifier, firmware: firmware, chipID: chipID,
      allowCustomBootArguments: allowCustomBootArguments, payloadName: payloadName,
      vendorFirmwareDirectory: vendor)
    return (disk, request)
  }
}

struct FreshPayloadRefusal: Error, LocalizedError, Equatable {
  let message: String
  var errorDescription: String? { message }

  static func refuse(_ message: String) -> FreshPayloadRefusal {
    FreshPayloadRefusal(message: message)
  }
}

struct FreshPayloadTemplate: Equatable {
  let name: String
  let package: String
  let icon: String
  let layoutKind: String
  let installationProfile: String
  let board: String
  let boardWithoutAP: String
  let firmwareQualified: [String]
  let stage2: String
  let stage2Variants: Set<String>
  let commonStage1: Bool
  let declaredMachO: Bool
  let declaredConfined: Set<String>
  let executeWindow: Bool

  static let commonStage1Member = "esp/aurora/stage1.bin"
  static let commonStage1MachOMember = "esp/aurora/stage1.macho"
  static let secureStage1MachOMember = "esp/aurora/stage1-secure.macho"
  static let standardStage2Member = "esp/m1n1/boot.bin"
  static let standardStage2Path = "m1n1/boot.bin"
  static let confinedStage2Path = "m1n1/boot-ctxr.bin"

  /// Parses the signed metadata template and checks the same contract as the
  /// main installer's NativePayloadPreflight and NativeBootChain.
  static func parse(
    metadata: Data, payloadName: String, deviceIdentifier: String, firmware: String,
    chipID: UInt64
  ) throws -> FreshPayloadTemplate {
    guard !metadata.isEmpty, metadata.count <= 65536,
      let document = try? JSONSerialization.jsonObject(with: metadata) as? [String: Any],
      Set(document.keys) == ["os_list"],
      let templates = document["os_list"] as? [[String: Any]]
    else {
      throw FreshPayloadRefusal.refuse("The payload metadata isn’t a valid release descriptor.")
    }
    let matching = templates.filter {
      $0["omarchy_target"] as? String == "apple-silicon-full-os"
    }
    guard matching.count == 1, let template = matching.first else {
      throw FreshPayloadRefusal.refuse(
        "The payload metadata must name exactly one full OS template.")
    }
    guard let name = template["name"] as? String, !name.isEmpty,
      let package = template["package"] as? String, !package.isEmpty,
      let icon = template["icon"] as? String, !icon.isEmpty,
      let layoutKind = template["layout_kind"] as? String, !layoutKind.isEmpty,
      let profile = template["installation_profile"] as? String, !profile.isEmpty,
      template["recovery_gui"] as? String == "omarchy-native-v1",
      ["aura.bin", "m1n1.bin"].contains(template["boot_object"] as? String ?? ""),
      template["next_object"] as? String == "m1n1/boot.bin",
      package == payloadName
    else {
      throw FreshPayloadRefusal.refuse(
        "The release metadata doesn’t describe this payload or its full-OS layout.")
    }
    guard deviceIdentifier.hasPrefix("apple,"), deviceIdentifier.count > 6 else {
      throw FreshPayloadRefusal.refuse("The request doesn’t name a supported Apple Mac board.")
    }
    let boardWithoutAP = String(deviceIdentifier.dropFirst(6))
    let board = boardWithoutAP + "ap"
    for (key, allowed) in [("allowed_device_classes", true), ("excluded_device_classes", false)] {
      if let value = template[key] {
        if value is NSNull {
          guard allowed else {
            throw FreshPayloadRefusal.refuse("This release excludes this Mac’s board.")
          }
          continue
        }
        guard let values = value as? [String], values.contains(board) == allowed else {
          throw FreshPayloadRefusal.refuse("This release doesn’t admit this Mac’s board.")
        }
      }
    }
    guard let policy = template["aurora_stage1"] as? [String: Any],
      Set(policy.keys) == ["kind", "qualified_machines"],
      policy["kind"] as? String == "common-raw-v1",
      let machines = policy["qualified_machines"] as? [String: [String]]
    else {
      throw FreshPayloadRefusal.refuse(
        "The release metadata doesn’t state its Stage 1 qualification.")
    }
    let qualified = machines[board] ?? []
    guard qualified.contains(firmware) else {
      throw FreshPayloadRefusal.refuse(
        "This release’s startup software isn’t qualified for \(board) on firmware \(firmware).")
    }
    var stage2 = standardStage2Member
    var variants: Set<String> = []
    if let value = template["aurora_stage2"] {
      guard let values = value as? [String: Any],
        Set(values.keys) == ["kind", "board_members"],
        values["kind"] as? String == "board-file-v1",
        let members = values["board_members"] as? [String: String],
        !members.isEmpty,
        members.keys.allSatisfy({
          $0.range(of: #"\A[jk][0-9]+[a-z]*ap\z"#, options: .regularExpression) != nil
        }),
        members.values.allSatisfy({
          $0.hasPrefix("esp/m1n1/") && $0.hasSuffix(".bin")
            && RestoreImageDirectory.safeRelative(Array($0.utf8))
        }),
        Set(members.values).count == members.count
      else {
        throw FreshPayloadRefusal.refuse("The release metadata’s Stage 2 declaration is invalid.")
      }
      stage2 = members[board] ?? standardStage2Member
      variants = Set(members.values).union([standardStage2Member])
    }
    let declaredMachO: Bool
    var declaredConfined = Set<String>()
    if let value = template["aurora_macho_boot"] {
      guard let values = value as? [String: Any],
        Set(values.keys) == ["kind", "stage1_member", "confined_members"],
        values["kind"] as? String == "padded-ctxr-v1",
        let confined = values["confined_members"] as? [String],
        confined.allSatisfy({
          $0.range(
            of: #"\Aesp/m1n1/boot-ctxr(-[a-z0-9]+)?\.bin\z"#, options: .regularExpression) != nil
        }),
        Set(confined).count == confined.count
      else {
        throw FreshPayloadRefusal.refuse(
          "The release metadata’s Mach-O Stage 1 declaration is invalid.")
      }
      switch values["stage1_member"] {
      case let member as String where member == commonStage1MachOMember:
        declaredMachO = true
      case is NSNull:
        declaredMachO = false
      default:
        throw FreshPayloadRefusal.refuse("The release metadata names another Stage 1 object.")
      }
      declaredConfined = Set(confined)
    } else {
      declaredMachO = false
    }
    let executeWindow = AuraStage1Format.usesExecuteWindow(chipID: chipID)
    let templateValue = Self(
      name: name, package: package, icon: icon, layoutKind: layoutKind,
      installationProfile: profile, board: board, boardWithoutAP: boardWithoutAP,
      firmwareQualified: qualified, stage2: stage2, stage2Variants: variants,
      commonStage1: true, declaredMachO: declaredMachO, declaredConfined: declaredConfined,
      executeWindow: executeWindow)
    try templateValue.validatePartitions(template)
    return templateValue
  }

  private func validatePartitions(_ template: [String: Any]) throws {
    guard let partitions = template["partitions"] as? [[String: Any]], partitions.count == 3 else {
      throw FreshPayloadRefusal.refuse(
        "The release metadata must declare EFI, Boot and Root partitions.")
    }
    for (index, partition) in partitions.enumerated() {
      let expectedName = ["EFI", "Boot", "Root"][index]
      let expectedType = index == 0 ? "EFI" : "Linux"
      guard partition["name"] as? String == expectedName,
        partition["type"] as? String == expectedType
      else {
        throw FreshPayloadRefusal.refuse("The release metadata’s partition layout is invalid.")
      }
      if index == 0 {
        guard partition["format"] as? String == "fat",
          partition["source"] as? String == "esp",
          partition["copy_firmware"] as? Bool == true,
          partition["copy_installer_data"] as? Bool == true,
          partition["image"] == nil
        else {
          throw FreshPayloadRefusal.refuse("The release metadata’s EFI partition is invalid.")
        }
      } else {
        let image = index == 1 ? "boot.img" : "root.img"
        guard partition["image"] as? String == image,
          partition["source"] == nil,
          partition["format"] == nil,
          (partition["expand"] as? Bool ?? false) == (index == 2),
          partition["expand"] == nil || partition["expand"] is Bool
        else {
          throw FreshPayloadRefusal.refuse(
            "The release metadata’s \(expectedName) partition is invalid.")
        }
      }
    }
  }
}

/// One selected member copied into the ESP at `path`.
struct FreshESPFile: Equatable {
  let member: String
  let path: String
}

/// One signed Recovery app member copied under the System volume's app bundle.
struct FreshRecoveryAppFile: Equatable {
  let member: String
  let path: String
}

struct FreshVendorFile: Equatable {
  let path: String
  let member: String?
  let sourcePath: String?
  let size: Int
  let sha256: String
}

struct FreshPayloadPlan {
  let template: FreshPayloadTemplate
  let directory: RestoreImageDirectory
  let espLayout: [String: String]
  let espFiles: [FreshESPFile]
  let appFiles: [FreshRecoveryAppFile]
  let manifestMember: String
  let icon: String
  let vendorFiles: [FreshVendorFile]
  let stage1Member: String
  let stage1MachOMember: String
  let secureStage1Member: String?
  let selectedStage2Member: String
  let stage2Path: String
  let bootMode: String
  let planDigest: String

  static let recoveryDirectory = "esp/aurora/recovery"
  static let appBundleName = "Aurora Installer.app"
  static let manifestName = "omarchy-recovery-app.json"
  static let recoveryExecutablePath = "Contents/MacOS/OmarchyRecovery"
  static let requiredVendorPaths = [
    "vendorfw/firmware.tar", "vendorfw/firmware.cpio", "vendorfw/manifest.txt",
  ]
  static let optionalVendorPath = "vendorfw/u-boot/asmedia/asm2214a-apple.bin"
  static let requiredVendorFiles = requiredVendorPaths.map { "esp/" + $0 }
  static let optionalVendorFile = "esp/" + optionalVendorPath

  static func vendorLimit(for path: String) -> Int {
    if path == "vendorfw/manifest.txt" { return 1 << 20 }
    return path == optionalVendorPath ? 16 << 20 : 256 << 20
  }

  /// Reads and validates the payload's central directory and every selected
  /// member's metadata. File bodies are checked when copied.
  static func make(
    request: FreshPayloadRequest, payloadArchiveSize: Int, metadata: Data,
    directory: RestoreImageDirectory, read: RestoreImageDirectory.Read
  ) throws -> FreshPayloadPlan {
    let template = try FreshPayloadTemplate.parse(
      metadata: metadata, payloadName: request.payloadName,
      deviceIdentifier: request.deviceIdentifier, firmware: request.firmware,
      chipID: request.chipID)
    let entries = Dictionary(uniqueKeysWithValues: directory.entries.map { ($0.name, $0) })
    guard entries.count == directory.entries.count else {
      throw FreshPayloadRefusal.refuse("The payload contains duplicate member names.")
    }
    for entry in directory.entries {
      guard !entry.isSymbolicLink else {
        throw FreshPayloadRefusal.refuse("The payload contains a symbolic link: \(entry.name).")
      }
      _ = try? directory.dataOffset(entry, read: read)
      if !entry.isDirectory {
        _ = try directory.dataOffset(entry, read: read)
      }
    }
    let members = Set(
      directory.entries.filter { !$0.isDirectory && $0.name.hasPrefix("esp/") }.map(\.name))
    let common = members.contains(FreshPayloadTemplate.commonStage1Member)
    guard common, let stage1Entry = entries[FreshPayloadTemplate.commonStage1Member],
      !stage1Entry.isDirectory,
      let stage1MachOEntry = entries[FreshPayloadTemplate.commonStage1MachOMember],
      !stage1MachOEntry.isDirectory
    else {
      throw FreshPayloadRefusal.refuse(
        "This release payload has no common Stage 1 and Mach-O boot object for this Mac.")
    }
    let hasConfined = Set(
      directory.entries.filter {
        !$0.isDirectory
          && $0.name.range(
            of: #"\Aesp/m1n1/boot-ctxr(-[a-z0-9]+)?\.bin\z"#, options: .regularExpression) != nil
      }.map(\.name))
    if template.declaredMachO
      != (entries[FreshPayloadTemplate.commonStage1MachOMember]?.isDirectory == false)
      || template.declaredConfined != hasConfined
    {
      throw FreshPayloadRefusal.refuse(
        "The release metadata’s Mach-O files don’t match this payload.")
    }
    guard let selected = entries[template.stage2], !selected.isDirectory else {
      throw FreshPayloadRefusal.refuse("This payload has no Stage 2 file for this Mac.")
    }
    guard members.contains(FreshPayloadTemplate.standardStage2Member) else {
      throw FreshPayloadRefusal.refuse("This payload has no standard Stage 2 file.")
    }
    let confined: String?
    if template.executeWindow {
      let preferred = "esp/m1n1/boot-ctxr-\(template.boardWithoutAP).bin"
      guard
        let name = [preferred, "esp/m1n1/boot-ctxr.bin"].first(where: { members.contains($0) }),
        let entry = entries[name], !entry.isDirectory, UInt64(entry.size) <= ExecuteWindow.auraSlot
      else {
        throw FreshPayloadRefusal.refuse(
          "This release payload has no confined Stage 2 file that fits this Mac’s execute window.")
      }
      confined = name
    } else {
      confined = nil
    }
    var layout = [String: String]()
    for member in members.sorted() {
      if member == template.stage2 {
        layout[member] = "m1n1/boot.bin"
      } else if member == confined {
        layout[member] = FreshPayloadTemplate.confinedStage2Path
      } else if [
        FreshPayloadTemplate.commonStage1Member,
        FreshPayloadTemplate.commonStage1MachOMember,
        FreshPayloadTemplate.secureStage1MachOMember,
      ].contains(member) || template.stage2Variants.contains(member)
        || (template.stage2 != FreshPayloadTemplate.standardStage2Member
          && member == FreshPayloadTemplate.standardStage2Member)
        || (member.hasPrefix("esp/m1n1/boot-") && member.hasSuffix(".bin"))
        || ["esp/aurora/stage1-j700.bin", "esp/aurora/stage1-j613.bin"].contains(member)
      {
        continue
      } else if request.vendorFirmwareDirectory != nil && member.hasPrefix("esp/vendorfw/") {
        continue
      } else {
        layout[member] = String(member.dropFirst(4))
      }
    }
    guard layout.count == Set(layout.values).count,
      layout["esp/EFI/BOOT/BOOTAA64.EFI"] == "EFI/BOOT/BOOTAA64.EFI",
      layout[template.stage2] == "m1n1/boot.bin"
    else {
      throw FreshPayloadRefusal.refuse("The payload’s ESP files are missing or overlap.")
    }
    let espFiles = layout.keys.sorted().map { FreshESPFile(member: $0, path: layout[$0]!) }
    guard Set(layout.values).count == espFiles.count else {
      throw FreshPayloadRefusal.refuse("The payload’s ESP destination paths overlap.")
    }

    let manifestMember = recoveryDirectory + "/" + manifestName
    guard let manifestEntry = entries[manifestMember], !manifestEntry.isDirectory else {
      throw FreshPayloadRefusal.refuse("The payload has no signed native Recovery app inventory.")
    }
    let manifestData = try readMember(
      manifestEntry, directory: directory, read: read, maximum: 1 << 20)
    guard let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
      Set(manifest.keys) == ["schema", "buildMode", "files"],
      manifest["schema"] as? Int == 1, manifest["buildMode"] as? String == "recovery",
      let files = manifest["files"] as? [String: [String: Any]], !files.isEmpty,
      files.count <= 10000
    else {
      throw FreshPayloadRefusal.refuse("The payload’s native Recovery app inventory is invalid.")
    }
    let appPrefix = recoveryDirectory + "/" + appBundleName + "/"
    let appEntries = directory.entries.filter {
      $0.name.hasPrefix(appPrefix) && !$0.isDirectory
    }
    let actual = Set(appEntries.map { String($0.name.dropFirst(appPrefix.count)) })
    guard actual == Set(files.keys) else {
      throw FreshPayloadRefusal.refuse(
        "The payload’s Recovery app files don’t match its inventory.")
    }
    var appFiles = [FreshRecoveryAppFile]()
    for entry in appEntries.sorted(by: { $0.name < $1.name }) {
      let relative = String(entry.name.dropFirst(appPrefix.count))
      guard RestoreImageDirectory.safeRelative(Array(relative.utf8)),
        let expected = files[relative], let bytes = expected["bytes"] as? Int,
        let sha = expected["sha256"] as? String, bytes >= 0, sha.count == 64
      else {
        throw FreshPayloadRefusal.refuse("The payload’s Recovery app inventory is invalid.")
      }
      let data = try readMember(entry, directory: directory, read: read, maximum: 64 << 20)
      guard data.count == bytes, RecoveryDigest.sha256(data) == sha.lowercased() else {
        throw FreshPayloadRefusal.refuse(
          "The Recovery app file \(relative) doesn’t match its inventory.")
      }
      appFiles.append(FreshRecoveryAppFile(member: entry.name, path: relative))
    }
    guard let infoEntry = entries[appPrefix + "Contents/Info.plist"], !infoEntry.isDirectory,
      let executable = entries[appPrefix + recoveryExecutablePath], !executable.isDirectory
    else {
      throw FreshPayloadRefusal.refuse("The Recovery app bundle is incomplete.")
    }
    let infoData = try readMember(infoEntry, directory: directory, read: read, maximum: 1 << 20)
    guard
      let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil)
        as? [String: Any],
      info["CFBundleExecutable"] as? String == "OmarchyRecovery",
      info["OmarchyRecoveryBuildMode"] as? String == "recovery",
      info["OmarchyRecoveryDataLayout"] as? String == "external-install-data-v1",
      let display = info["CFBundleDisplayName"] as? String, !display.isEmpty
    else {
      throw FreshPayloadRefusal.refuse(
        "The payload’s Recovery app isn’t a native recovery build with external install data.")
    }
    guard let iconEntry = entries[template.icon], !iconEntry.isDirectory else {
      throw FreshPayloadRefusal.refuse("The payload has no startup volume icon.")
    }
    var vendorFiles = [FreshVendorFile]()
    if let vendorDir = request.vendorFirmwareDirectory {
      for path in requiredVendorPaths {
        let relative = String(path.dropFirst("vendorfw/".count))
        guard
          let loaded = try readVendorFile(
            relative: relative, in: vendorDir, maximum: vendorLimit(for: path), required: true)
        else {
          throw FreshPayloadRefusal.refuse(
            "The vendor firmware directory is missing \(relative).")
        }
        vendorFiles.append(
          FreshVendorFile(
            path: path, member: nil, sourcePath: loaded.path, size: loaded.data.count,
            sha256: RecoveryDigest.sha256(loaded.data)))
      }
      let optionalRelative = String(optionalVendorPath.dropFirst("vendorfw/".count))
      if let loaded = try readVendorFile(
        relative: optionalRelative, in: vendorDir,
        maximum: vendorLimit(for: optionalVendorPath), required: false)
      {
        vendorFiles.append(
          FreshVendorFile(
            path: optionalVendorPath, member: nil, sourcePath: loaded.path,
            size: loaded.data.count, sha256: RecoveryDigest.sha256(loaded.data)))
      }
    } else {
      for path in requiredVendorPaths {
        let member = "esp/" + path
        guard let entry = entries[member], !entry.isDirectory else {
          throw FreshPayloadRefusal.refuse(
            "No vendor firmware directory was provided (--vendorfw-dir) and the payload has no vendor firmware file \(member)."
          )
        }
        let data = try readMember(
          entry, directory: directory, read: read, maximum: vendorLimit(for: path))
        guard !data.isEmpty else {
          throw FreshPayloadRefusal.refuse("The payload’s vendor firmware file \(member) is empty.")
        }
        vendorFiles.append(
          FreshVendorFile(
            path: path, member: member, sourcePath: nil, size: data.count,
            sha256: RecoveryDigest.sha256(data)))
      }
      if let entry = entries[optionalVendorFile], !entry.isDirectory {
        let data = try readMember(
          entry, directory: directory, read: read,
          maximum: vendorLimit(for: optionalVendorPath))
        if !data.isEmpty {
          vendorFiles.append(
            FreshVendorFile(
              path: optionalVendorPath, member: optionalVendorFile, sourcePath: nil,
              size: data.count, sha256: RecoveryDigest.sha256(data)))
        }
      }
    }
    let secure =
      entries[FreshPayloadTemplate.secureStage1MachOMember] == nil
      ? nil : FreshPayloadTemplate.secureStage1MachOMember
    let stage2Path =
      template.executeWindow
      ? FreshPayloadTemplate.confinedStage2Path : FreshPayloadTemplate.standardStage2Path
    let bootMode = template.executeWindow ? "macho" : "macho-standard"
    let digestObject: [String: Any] = [
      "payload": [
        "size": request.payload.size, "sha256": request.payload.sha256.lowercased(),
      ],
      "metadata": [
        "size": request.metadata.size, "sha256": request.metadata.sha256.lowercased(),
      ],
      "package": template.package, "board": template.board, "firmware": request.firmware,
      "chipID": request.chipID, "bootMode": bootMode, "stage2Path": stage2Path,
      "espLayout": layout, "app": appFiles.map(\.path),
      "vendor": vendorFiles.map { ["path": $0.path, "size": $0.size, "sha256": $0.sha256] },
    ]
    let digestData =
      (try? JSONSerialization.data(withJSONObject: digestObject, options: [.sortedKeys])) ?? Data()
    let digest = RecoveryDigest.sha256(digestData)
    return FreshPayloadPlan(
      template: template, directory: directory, espLayout: layout,
      espFiles: espFiles, appFiles: appFiles, manifestMember: manifestMember,
      icon: template.icon, vendorFiles: vendorFiles,
      stage1Member: FreshPayloadTemplate.commonStage1Member,
      stage1MachOMember: FreshPayloadTemplate.commonStage1MachOMember,
      secureStage1Member: secure, selectedStage2Member: template.stage2,
      stage2Path: stage2Path, bootMode: bootMode, planDigest: digest)
  }

  /// Reads one vendor firmware file beneath `directory`, rejecting symlinks,
  /// non-regular files, empty files, and files over `maximum` bytes.
  static func readVendorFile(
    relative: String, in directory: String, maximum: Int, required: Bool
  ) throws -> (path: String, data: Data)? {
    let parts = relative.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
      throw FreshPayloadRefusal.refuse("Invalid vendor firmware path \(relative).")
    }
    var dirFD = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard dirFD >= 0 else {
      throw FreshPayloadRefusal.refuse(
        "The vendor firmware directory \(directory) can’t be opened.")
    }
    defer { close(dirFD) }
    for component in parts.dropLast() {
      let nextFD = openat(dirFD, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      if nextFD < 0 {
        if !required && errno == ENOENT { return nil }
        throw FreshPayloadRefusal.refuse(
          "The vendor firmware directory is missing or cannot traverse \(relative).")
      }
      close(dirFD)
      dirFD = nextFD
    }
    let leaf = parts.last!
    let fd = openat(dirFD, leaf, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 {
      if !required && errno == ENOENT { return nil }
      throw FreshPayloadRefusal.refuse("The vendor firmware file \(relative) can’t be read.")
    }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0,
      info.st_size <= Int64(maximum)
    else {
      throw FreshPayloadRefusal.refuse(
        "The vendor firmware file \(relative) isn’t a valid non-empty regular file within size limits."
      )
    }
    let expected = Int(info.st_size)
    var data = Data()
    data.reserveCapacity(expected)
    var buffer = [UInt8](repeating: 0, count: min(1 << 20, expected))
    while true {
      let count = buffer.withUnsafeMutableBytes { ptr -> Int in
        read(fd, ptr.baseAddress!, ptr.count)
      }
      if count < 0 {
        if errno == EINTR { continue }
        throw FreshPayloadRefusal.refuse("The vendor firmware file \(relative) couldn’t be read.")
      }
      if count == 0 { break }
      guard data.count + count <= maximum else {
        throw FreshPayloadRefusal.refuse(
          "The vendor firmware file \(relative) is larger than allowed.")
      }
      data.append(contentsOf: buffer[0..<count])
    }
    guard data.count == expected else {
      throw FreshPayloadRefusal.refuse(
        "The vendor firmware file \(relative) changed while reading.")
    }
    let fullPath = URL(fileURLWithPath: directory).appendingPathComponent(relative).path
    return (fullPath, data)
  }

  /// Reads one selected member with a bounded output and verifies its ZIP CRC.
  static func readMember(
    _ entry: RestoreImageDirectory.Entry, directory: RestoreImageDirectory,
    read: RestoreImageDirectory.Read, maximum: Int
  ) throws -> Data {
    guard !entry.isDirectory, entry.size >= 0, entry.size <= maximum else {
      throw FreshPayloadRefusal.refuse("The payload member \(entry.name) is too large or missing.")
    }
    var data = Data()
    data.reserveCapacity(entry.size)
    do {
      try directory.stream(entry, chunkBytes: min(1 << 20, max(1, entry.size)), read: read) {
        chunk in
        guard data.count + chunk.count <= maximum else {
          throw FreshPayloadRefusal.refuse(
            "The payload member \(entry.name) is larger than allowed.")
        }
        data.append(chunk)
      }
    } catch let refusal as FreshPayloadRefusal {
      throw refusal
    } catch {
      throw FreshPayloadRefusal.refuse("The payload member \(entry.name) didn’t verify.")
    }
    guard data.count == entry.size else {
      throw FreshPayloadRefusal.refuse("The payload member \(entry.name) has the wrong length.")
    }
    return data
  }

  /// The release's boot/root images, verified against the disk-stage pins.
  static func verifyImages(
    _ request: FreshPayloadRequest, directory: RestoreImageDirectory,
    read: RestoreImageDirectory.Read
  ) throws {
    let entries = Dictionary(uniqueKeysWithValues: directory.entries.map { ($0.name, $0) })
    for (name, pin) in [("boot.img", request.boot), ("root.img", request.root)] {
      guard let entry = entries[name], !entry.isDirectory,
        UInt64(entry.size) == pin.size
      else {
        throw FreshPayloadRefusal.refuse(
          "The payload’s \(name) doesn’t match the disk-stage image pin.")
      }
      let limit = max(1, max(entry.size, entry.compressedSize))
      var digest = FreshWholeDiskSHA256()
      var count: UInt64 = 0
      do {
        try directory.stream(
          entry, chunkBytes: 1 << 20, maximumInput: limit, maximumSize: limit, read: read
        ) { chunk in
          digest.update(chunk)
          count += UInt64(chunk.count)
        }
      } catch {
        throw FreshPayloadRefusal.refuse("The payload’s \(name) couldn’t be verified.")
      }
      guard count == pin.size, digest.finish() == pin.sha256.lowercased() else {
        throw FreshPayloadRefusal.refuse(
          "The payload’s \(name) doesn’t match the disk-stage image pin.")
      }
    }
  }
}

/// Fills the Stage 1 configuration block the payload ships. This is the same
/// byte layout as the main installer's NativeBootChain.fillStage1, kept here
/// because recoveryOS cannot load the installer's framework.
enum FreshStage1 {
  private static let magic = Data("AURORA-S1-CFG01\0".utf8)

  static func fill(
    _ image: Data, uuid: String, path: String, windowMilliseconds: UInt32
  ) throws -> Data {
    let blockBytes = magic.count + 240 + 4
    guard
      uuid.range(
        of: #"\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z"#,
        options: .regularExpression) != nil,
      RestoreImageDirectory.safeRelative(Array(path.utf8)),
      path.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7f && $0 != 0x3b }),
      path.utf8.count + 1 < 192, windowMilliseconds <= 99999,
      image.suffix(8) == Data("STACKBOT".utf8),
      let range = image.range(of: magic),
      image.range(of: magic, in: (range.lowerBound + 1)..<image.endIndex) == nil,
      range.lowerBound <= image.count - 8 - blockBytes
    else {
      throw FreshPayloadRefusal.refuse("The payload’s Stage 1 configuration block is invalid.")
    }
    let offset = range.upperBound
    guard image[offset..<(offset + 4)].elementsEqual([1, 0, 0, 0]) else {
      throw FreshPayloadRefusal.refuse(
        "The payload’s Stage 1 configuration version isn’t supported.")
    }
    var body = Data([1, 0, 0, 0])
    body.append(
      contentsOf: (0..<4).map {
        UInt8(truncatingIfNeeded: windowMilliseconds >> ($0 * 8))
      })
    body.append(Data(uuid.utf8))
    body.append(Data(repeating: 0, count: 4))
    let encoded = Data((";" + path).utf8)
    body.append(encoded)
    body.append(Data(repeating: 0, count: 192 - encoded.count))
    let crc = body.withUnsafeBytes {
      UInt32(zlib.crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt(body.count)))
    }
    body.append(contentsOf: (0..<4).map { UInt8(truncatingIfNeeded: crc >> ($0 * 8)) })
    var result = Data(image.prefix(range.lowerBound))
    result.append(magic)
    result.append(body)
    result.append(image.suffix(from: range.lowerBound + blockBytes))
    return result
  }
}
