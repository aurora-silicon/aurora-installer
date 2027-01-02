import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Kernel SELinux mode for the generated boot entry. Container layers normally
/// carry no `security.selinux` xattrs; booting them with SELinux enforcing
/// breaks early userspace, so disabling it is an explicit operator choice and
/// never silent.
public enum BootcSELinuxMode: String, Sendable, Equatable {
  case enforcing
  case disabled
}

public struct BootcPreparedImages: Codable, Sendable {
  public let rootImageURL: URL
  public let bootImageURL: URL
  public let espFiles: [String: Data]
  public let rootUUID: UUID
  public let bootUUID: UUID
  public let espUUID: String
  public let kernelVersion: String
  public let rootImageBytes: UInt64
  public let bootImageBytes: UInt64
}

public enum BootcImageBuildError: Error, CustomStringConvertible, Equatable, Sendable {
  case missingFile(String)
  case unsupportedFilesystem(String)
  case invalidImage(String)
  case unverifiedImageNotAllowed
  case failed(String)

  public var description: String {
    switch self {
    case .missingFile(let path): return "bootc image is missing \(path)"
    case .unsupportedFilesystem(let filesystem):
      return "bootc install only supports ext4 root filesystems for now (got \(filesystem))"
    case .invalidImage(let reason): return "invalid bootc image: \(reason)"
    case .unverifiedImageNotAllowed:
      return
        "image verification was not confirmed; pass allowUnverifiedImage: true only after verifying the image digest/signature"
    case .failed(let reason): return "bootc image preparation failed: \(reason)"
    }
  }
}

/// Prepares raw disk images and ESP files from an extracted bootc rootfs.
public final class BootcImageBuilder {
  public init() {}

  public func prepare(
    plan: BootcInstallPlan,
    rootfs: BootcExtractedRootfs,
    outputDirectory: URL,
    additionalRootFreeBytes: UInt64 = 512 << 20,
    selinuxMode: BootcSELinuxMode = .enforcing,
    allowUnverifiedImage: Bool = false,
    log: @Sendable (String) -> Void = { _ in }
  ) throws -> BootcPreparedImages {
    guard allowUnverifiedImage else { throw BootcImageBuildError.unverifiedImageNotAllowed }
    guard plan.rootFilesystem == "ext4" else {
      throw BootcImageBuildError.unsupportedFilesystem(plan.rootFilesystem)
    }
    try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    let root = rootfs.root
    guard let kernel = try findKernel(root) else {
      throw BootcImageBuildError.missingFile("/usr/lib/modules/<kver>/vmlinuz + initramfs.img")
    }
    let kernelVersion = kernel.version
    guard Self.isValidKernelVersion(kernelVersion) else {
      throw BootcImageBuildError.invalidImage(
        "kernel version contains unsafe characters: \(kernelVersion)")
    }
    log("kernel \(kernelVersion)")
    let dtbDir = lookupPath(root, ["usr", "lib", "modules", kernelVersion, "dtb", "apple"])
    let dtbNodes = dtbDir?.children.keys.sorted() ?? []
    let bootDtbs = dtbNodes.filter {
      $0.hasSuffix(".dtb") && ($0.hasPrefix("t6") || $0.hasPrefix("t81"))
    }
    let stage2Dtbs = bootDtbs.isEmpty ? dtbNodes.filter { $0.hasSuffix(".dtb") } : bootDtbs
    guard !stage2Dtbs.isEmpty else {
      throw BootcImageBuildError.missingFile("/usr/lib/modules/\(kernelVersion)/dtb/apple/*.dtb")
    }
    let stage2Base = try firstNode(
      root,
      [
        ["usr", "lib", "aurora-boot", "aura.bin"],
        ["usr", "lib64", "m1n1", "m1n1.bin"],
        ["usr", "lib", "m1n1", "m1n1.bin"],
        ["usr", "lib", "asahi-boot", "m1n1.bin"],
        ["usr", "lib", "asahi-boot", "aura.bin"],
      ], required: true, label: "Aura/m1n1 stage 2 payload")
    let uBoot = try firstNode(
      root,
      [
        ["usr", "lib", "aurora-boot", "u-boot-nodtb.bin"],
        ["usr", "share", "uboot", "apple_m1", "u-boot-nodtb.bin"],
        ["usr", "lib", "u-boot-asahi", "u-boot-nodtb.bin"],
        ["usr", "lib", "u-boot", "apple_m1", "u-boot-nodtb.bin"],
        ["usr", "lib", "asahi-boot", "u-boot-nodtb.bin"],
        ["usr", "lib", "asahi-boot", "u-boot.bin"],
      ], required: true, label: "U-Boot payload")
    let grubEFI = try findGRUBEFI(root)
    log("stage 2 from \(stage2Base.path) / \(uBoot.path), \(stage2Dtbs.count) DTBs")

    var stage2 = Data()
    stage2.append(try readNodeData(stage2Base.node))
    for name in stage2Dtbs {
      if let child = dtbDir?.children[name] {
        stage2.append(try readNodeData(child))
      }
    }
    stage2.append(try gzipData(try readNodeData(uBoot.node)))
    for path in [["etc", "aura.conf"], ["etc", "m1n1.conf"]] {
      if let config = lookupPath(root, path) {
        let data = try readNodeData(config, maximumBytes: 65_536)
        for line in data.split(separator: 10) {
          let text = String(decoding: line, as: UTF8.self)
          if text.isEmpty || text.hasPrefix("#") { continue }
          guard Self.isSafeStage2ConfigLine(text) else {
            throw BootcImageBuildError.invalidImage(
              "Stage 2 config contains an unsafe line: \(text.prefix(80))")
          }
          let key = text.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
          if key.hasPrefix("chosen.") || key == "display" || key == "mitigations" {
            stage2.append(Data(text.utf8))
            stage2.append(10)
          }
        }
        break
      }
    }

    let rootUUID = UUID()
    let bootUUID = UUID()
    let espSerial = UInt32.random(in: 0x1000...0xFFFF_FFFF)
    let espUUID = String(format: "%04X-%04X", espSerial >> 16, espSerial & 0xFFFF)

    // Prepare the root filesystem: fstab, machine-id and boot mountpoints.
    let etc = try ensureDirectory(root, ["etc"])
    let bootDir = try ensureDirectory(root, ["boot"])
    _ = try ensureDirectory(bootDir, ["efi"])
    let rootUUIDString = rootUUID.uuidString.lowercased()
    let bootUUIDString = bootUUID.uuidString.lowercased()
    let fstab = """
      UUID=\(rootUUIDString) / ext4 defaults 0 1
      UUID=\(bootUUIDString) /boot ext4 defaults 0 2
      UUID=\(espUUID) /boot/efi vfat umask=0077 0 2
      """
    let fstabData = Data((fstab + "\n").utf8)
    let fstabNode = Ext4Node(
      kind: .regular, permissions: 0o644, uid: 0, gid: 0,
      mtime: UInt32(Date().timeIntervalSince1970),
      inlineData: fstabData)
    etc.setChild("fstab", fstabNode)
    if let existing = etc.children["machine-id"],
      let data = try? readNodeData(existing), data.count >= 32
    {
      // Keep the image's machine-id if it is already populated.
    } else {
      let random = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
      let node = Ext4Node(
        kind: .regular, permissions: 0o444, uid: 0, gid: 0,
        mtime: UInt32(Date().timeIntervalSince1970), inlineData: Data(random.utf8))
      etc.setChild("machine-id", node)
      let varDir = try ensureDirectory(root, ["var", "lib", "dbus"])
      varDir.setChild(
        "machine-id",
        Ext4Node(
          kind: .regular, permissions: 0o444, uid: 0, gid: 0,
          mtime: UInt32(Date().timeIntervalSince1970), inlineData: Data(random.utf8)))
    }

    // Build the /boot image tree.
    let bootRoot = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
    let kernelNode = Ext4Node(
      kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: kernel.vmlinuz.mtime,
      source: kernel.vmlinuz.source, inlineData: kernel.vmlinuz.inlineData)
    let initrdNode = Ext4Node(
      kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: kernel.initramfs.mtime,
      source: kernel.initramfs.source, inlineData: kernel.initramfs.inlineData)
    bootRoot.setChild("vmlinuz-\(kernelVersion)", kernelNode)
    bootRoot.setChild("initramfs-\(kernelVersion).img", initrdNode)
    if let dtbDir {
      let bootDtbRoot = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
      bootRoot.setChild("dtb-\(kernelVersion)", bootDtbRoot)
      let apple = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
      bootDtbRoot.setChild("apple", apple)
      for name in dtbNodes {
        if let child = dtbDir.children[name], child.kind == .regular {
          apple.setChild(
            name,
            Ext4Node(
              kind: .regular, permissions: 0o644, uid: 0, gid: 0, mtime: child.mtime,
              source: child.source, inlineData: child.inlineData))
        }
      }
    }
    let loaderDir = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
    let entries = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
    loaderDir.setChild("entries", entries)
    bootRoot.setChild("loader", loaderDir)
    // Container image layers often carry no SELinux xattrs. Never disable
    // SELinux silently: require explicit operator opt-in for an unlabeled tree.
    let hasSELinuxLabels = rootHasSELinuxLabels(root)
    if !hasSELinuxLabels {
      guard selinuxMode == .disabled else {
        throw BootcImageBuildError.invalidImage(
          "rootfs has no security.selinux labels; refusing to silently disable SELinux (pass --selinux disabled to opt in)"
        )
      }
      log("rootfs has no SELinux labels; selinux=0 explicitly requested by operator")
    }
    let rootCmdline =
      "root=UUID=\(rootUUIDString) rw rootfstype=ext4 rootwait"
      + (hasSELinuxLabels ? "" : " selinux=0")
    let bls = """
      title Aurora bootc
      version \(kernelVersion)
      linux /vmlinuz-\(kernelVersion)
      initrd /initramfs-\(kernelVersion).img
      options \(rootCmdline)
      """
    entries.setChild(
      "aurora.conf",
      Ext4Node(
        kind: .regular, permissions: 0o600, uid: 0, gid: 0,
        mtime: UInt32(Date().timeIntervalSince1970), inlineData: Data((bls + "\n").utf8)))

    let grubConfig = """
      set timeout=1
      set default=0
      search --no-floppy --fs-uuid --set=root \(bootUUIDString)
      menuentry "Aurora bootc" {
        linux /vmlinuz-\(kernelVersion) \(rootCmdline)
        initrd /initramfs-\(kernelVersion).img
      }
      """
    let grubData = Data((grubConfig + "\n").utf8)
    var espFiles: [String: Data] = [
      "EFI/BOOT/BOOTAA64.EFI": try readNodeData(grubEFI),
      "m1n1/boot.bin": stage2,
    ]
    for prefix in ["EFI/BOOT", "EFI/fedora", "EFI/debian", "EFI/ubuntu", "EFI/arch"] {
      espFiles["\(prefix)/grub.cfg"] = grubData
    }
    if let stage1 = lookupPath(root, ["usr", "share", "aura", "stage1", "aura-raw.bin"])
      ?? lookupPath(root, ["usr", "share", "aura", "m1n1.bin"])
    {
      espFiles["aurora/stage1.bin"] = try readNodeData(stage1)
    }
    if let macho = lookupPath(root, ["usr", "share", "aura", "stage1", "aura-boot.macho"])
      ?? lookupPath(root, ["usr", "share", "aura", "m1n1.macho"])
    {
      espFiles["aurora/stage1.macho"] = try readNodeData(macho)
    }
    if let secure = lookupPath(root, ["usr", "share", "aura", "stage1", "aura-secure-boot.macho"]) {
      espFiles["aurora/stage1-secure.macho"] = try readNodeData(secure)
    }

    let rootURL = outputDirectory.appendingPathComponent("root.img")
    let bootURL = outputDirectory.appendingPathComponent("boot.img")
    log("writing root image")
    let rootWriter = Ext4ImageWriter(
      uuid: rootUUID, volumeName: "AURORA_ROOT", timestamp: UInt32(Date().timeIntervalSince1970))
    try rootWriter.write(root, to: rootURL, additionalFreeBytes: additionalRootFreeBytes)
    log("writing boot image")
    let bootWriter = Ext4ImageWriter(
      uuid: bootUUID, volumeName: "AURORA_BOOT", timestamp: UInt32(Date().timeIntervalSince1970))
    try bootWriter.write(bootRoot, to: bootURL, additionalFreeBytes: 16 << 20)
    let rootBytes =
      (try FileManager.default.attributesOfItem(atPath: rootURL.path)[.size] as? NSNumber)?
      .uint64Value ?? 0
    let bootBytes =
      (try FileManager.default.attributesOfItem(atPath: bootURL.path)[.size] as? NSNumber)?
      .uint64Value ?? 0
    return BootcPreparedImages(
      rootImageURL: rootURL, bootImageURL: bootURL, espFiles: espFiles,
      rootUUID: rootUUID, bootUUID: bootUUID, espUUID: espUUID,
      kernelVersion: kernelVersion, rootImageBytes: rootBytes, bootImageBytes: bootBytes)
  }

  // MARK: - Tree helpers

  private struct KernelFiles {
    let version: String
    let vmlinuz: Ext4Node
    let initramfs: Ext4Node
  }

  private func lookupPath(_ root: Ext4Node, _ components: [String]) -> Ext4Node? {
    var node = root
    for name in components {
      guard node.kind == .directory, let next = node.children[name] else { return nil }
      node = next
    }
    return node
  }

  private func ensureDirectory(_ node: Ext4Node, _ components: [String]) throws -> Ext4Node {
    var current = node
    for name in components {
      if let existing = current.children[name] {
        if existing.kind != .directory {
          throw BootcImageBuildError.failed("\(name) is not a directory")
        }
        current = existing
      } else {
        let created = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
        current.setChild(name, created)
        current = created
      }
    }
    return current
  }

  private func firstNode(
    _ root: Ext4Node, _ paths: [[String]], required: Bool, label: String
  ) throws -> (node: Ext4Node, path: String) {
    for path in paths {
      if let node = lookupPath(root, path) {
        if node.kind == .regular {
          return (node, path.joined(separator: "/"))
        }
      }
    }
    if required { throw BootcImageBuildError.missingFile(label) }
    throw BootcImageBuildError.missingFile(label)
  }

  private func findKernel(_ root: Ext4Node) throws -> KernelFiles? {
    if let modules = lookupPath(root, ["usr", "lib", "modules"]), modules.kind == .directory {
      var found: [KernelFiles] = []
      for name in modules.childOrder {
        guard let dir = modules.children[name], dir.kind == .directory else { continue }
        let kernel = dir.children["vmlinuz"] ?? dir.children["Image"] ?? dir.children["kernel.img"]
        let initrd =
          dir.children["initramfs.img"] ?? dir.children["initrd.img"]
          ?? dir.children["initramfs-linux.img"]
        if let kernel, kernel.kind == .regular, let initrd, initrd.kind == .regular {
          found.append(KernelFiles(version: name, vmlinuz: kernel, initramfs: initrd))
        }
      }
      if let last = found.sorted(by: { $0.version < $1.version }).last { return last }
    }
    // Some distributions carry the kernel and initramfs only in /boot.
    guard let boot = lookupPath(root, ["boot"]), boot.kind == .directory else { return nil }
    var found: [KernelFiles] = []
    for (name, kernel) in boot.children where kernel.kind == .regular {
      let version: String
      if name.hasPrefix("vmlinuz-") {
        version = String(name.dropFirst("vmlinuz-".count))
      } else if name.hasPrefix("Image-") {
        version = String(name.dropFirst("Image-".count))
      } else {
        continue
      }
      let candidates = [
        "initramfs-\(version).img", "initrd.img-\(version)", "initramfs-\(version).img.gz",
      ]
      if let initrd = candidates.lazy.compactMap({ boot.children[$0] }).first(where: {
        $0.kind == .regular
      }) {
        found.append(KernelFiles(version: version, vmlinuz: kernel, initramfs: initrd))
      }
    }
    return found.sorted(by: { $0.version < $1.version }).last
  }

  private func findGRUBEFI(_ root: Ext4Node) throws -> Ext4Node {
    if let direct = lookupPath(root, ["boot", "efi", "EFI", "BOOT", "BOOTAA64.EFI"]),
      direct.kind == .regular
    {
      return direct
    }
    var matches: [String] = []
    var visited = Set<ObjectIdentifier>()
    func walk(_ node: Ext4Node, _ path: [String]) {
      guard path.count <= 64 else { return }
      if node.kind == .directory {
        guard visited.insert(ObjectIdentifier(node)).inserted else { return }
        for name in node.childOrder.sorted() {
          if let child = node.children[name] { walk(child, path + [name]) }
        }
      } else if node.kind == .regular,
        path.last?.lowercased() == "grubaa64.efi",
        path.contains("grub2")
      {
        matches.append(path.joined(separator: "/"))
      }
    }
    if let efi = lookupPath(root, ["usr", "lib", "efi"]) { walk(efi, ["usr", "lib", "efi"]) }
    guard let chosen = matches.sorted().last,
      let node = lookupPath(root, chosen.split(separator: "/").map(String.init))
    else {
      throw BootcImageBuildError.missingFile(
        "EFI/BOOT/BOOTAA64.EFI or /usr/lib/efi/grub2/.../grubaa64.efi")
    }
    return node
  }

  private func rootHasSELinuxLabels(_ root: Ext4Node) -> Bool {
    var stack = [root]
    var visited = Set<ObjectIdentifier>()
    while let node = stack.popLast() {
      guard visited.insert(ObjectIdentifier(node)).inserted else { continue }
      if node.xattrs.keys.contains("security.selinux") { return true }
      stack.append(contentsOf: node.children.values)
    }
    return false
  }

  private static func isValidKernelVersion(_ value: String) -> Bool {
    guard !value.isEmpty, value.count <= 128, value != ".", value != ".." else { return false }
    return value.allSatisfy { ch in
      (ch >= "a" && ch <= "z") || (ch >= "A" && ch <= "Z") || (ch >= "0" && ch <= "9")
        || ch == "." || ch == "_" || ch == "+" || ch == "-"
    }
  }

  private static func isSafeStage2ConfigLine(_ line: String) -> Bool {
    guard !line.isEmpty, line.utf8.count <= 256,
      !line.contains(where: {
        $0.isNewline || $0.asciiValue.map({ $0 < 0x20 || $0 == 0x7F }) == true
      })
    else { return false }
    let chars = Array(line)
    guard let equals = chars.firstIndex(of: "="), equals > 0, equals < chars.count - 1 else {
      return false
    }
    let key = String(chars[..<equals])
    let value = String(chars[(equals + 1)...])
    let keyAllowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-".utf8)
    guard key.utf8.allSatisfy({ keyAllowed.contains($0) }) else { return false }
    guard key.hasPrefix("chosen.") || key == "display" || key == "mitigations" else {
      return false
    }
    let valueAllowed = Set(
      "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._=,:+-/".utf8)
    return value.utf8.allSatisfy({ valueAllowed.contains($0) })
  }

  private func readNodeData(_ node: Ext4Node, maximumBytes: UInt64 = 256 << 20) throws -> Data {
    guard node.dataLength <= maximumBytes else {
      throw BootcImageBuildError.invalidImage(
        "file is too large (\(node.dataLength) bytes, limit \(maximumBytes))")
    }
    if let inline = node.inlineData { return inline }
    guard let source = node.source else { return Data() }
    let handle = try FileHandle(forReadingFrom: source.url)
    defer { try? handle.close() }
    try handle.seek(toOffset: source.offset)
    var result = Data()
    result.reserveCapacity(Int(source.length))
    var remaining = source.length
    while remaining > 0 {
      let chunk = try handle.read(upToCount: Int(min(remaining, 1 << 20))) ?? Data()
      if chunk.isEmpty { break }
      result.append(chunk)
      remaining -= UInt64(chunk.count)
    }
    return result
  }

  private func gzipData(_ input: Data) throws -> Data {
    let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "aurora-gzip-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let inputURL = tempDir.appendingPathComponent("in")
    let inputFD = open(inputURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard inputFD >= 0 else { throw BootcImageBuildError.failed("cannot create gzip input") }
    let inputHandle = FileHandle(fileDescriptor: inputFD, closeOnDealloc: false)
    do {
      try inputHandle.write(contentsOf: input)
      try inputHandle.close()
    } catch {
      try? inputHandle.close()
      throw BootcImageBuildError.failed("cannot write gzip input")
    }
    let candidates = ["/usr/bin/gzip", "/bin/gzip"]
    guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else {
      throw BootcImageBuildError.failed("gzip executable not found")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-n", "-c", inputURL.path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      throw BootcImageBuildError.failed("gzip failed")
    }
    return output
  }
}
