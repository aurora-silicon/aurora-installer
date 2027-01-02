import CryptoKit
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum BootcOCIError: Error, CustomStringConvertible, Equatable, Sendable {
  case invalidReference(String)
  case registryHTTP(Int, String)
  case invalidManifest
  case unsupportedArchitecture(String)
  case digestMismatch(String)
  case invalidLayer(String)
  case unsupportedCompression(String)
  case extractionFailed(String)
  case missingFile(String)
  case unsupportedLayout(String)

  public var description: String {
    switch self {
    case .invalidReference(let value): return "invalid OCI reference: \(value)"
    case .registryHTTP(let code, let what): return "OCI registry request failed (\(code)): \(what)"
    case .invalidManifest: return "invalid OCI manifest"
    case .unsupportedArchitecture(let arch):
      return "OCI image has no linux/arm64 manifest (found \(arch))"
    case .digestMismatch(let what): return "OCI digest mismatch: \(what)"
    case .invalidLayer(let what): return "invalid OCI layer: \(what)"
    case .unsupportedCompression(let what): return "unsupported OCI layer compression: \(what)"
    case .extractionFailed(let what): return "bootc rootfs extraction failed: \(what)"
    case .missingFile(let path): return "bootc image is missing required file: \(path)"
    case .unsupportedLayout(let what): return "unsupported bootc image layout: \(what)"
    }
  }
}

private struct OCIManifestDocument: Codable {
  struct Config: Codable {
    let digest: String
    let mediaType: String?
    let size: UInt64?
  }
  struct Layer: Codable {
    let mediaType: String?
    let digest: String
    let size: UInt64?
  }
  struct Platform: Codable {
    let architecture: String?
    let os: String?
  }
  struct Descriptor: Codable {
    let mediaType: String?
    let digest: String
    let size: UInt64?
    let platform: Platform?
  }
  let mediaType: String?
  let config: Config?
  let layers: [Layer]?
  let manifests: [Descriptor]?
}

private struct OCIAuthChallenge {
  let realm: String
  let service: String?
  let scope: String?
}

private struct OCIAuthResponse: Decodable {
  let token: String?
  let accessToken: String?
  enum CodingKeys: String, CodingKey {
    case token
    case accessToken = "access_token"
  }
}

private func sha256Hex(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

private func sha256Hex(file: URL) throws -> String {
  var hasher = SHA256()
  let handle = try FileHandle(forReadingFrom: file)
  defer { try? handle.close() }
  while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
    hasher.update(data: chunk)
  }
  return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

public final class BootcOCIClient: @unchecked Sendable {
  private let session: URLSession
  private let verifyDigests: Bool
  private var tokens: [String: String] = [:]

  public init(session: URLSession = .shared, verifyDigests: Bool = true) {
    self.session = session
    self.verifyDigests = verifyDigests
  }

  public func fetchRootfs(
    reference: String,
    workingDirectory: URL,
    log: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> BootcExtractedRootfs {
    guard let parsed = BootcImageReference(reference) else {
      throw BootcOCIError.invalidReference(reference)
    }
    let manifestRef = parsed.digest ?? parsed.tag ?? "latest"
    let indexURL = registryURL(parsed, path: "manifests/\(manifestRef)")
    let (manifestData, _) = try await getManifest(
      url: indexURL, repo: parsed.repository,
      accepted: [
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.v2+json",
      ])
    if let expected = parsed.digest, verifyDigests {
      guard "sha256:" + sha256Hex(manifestData) == expected else {
        throw BootcOCIError.digestMismatch("manifest \(parsed.canonical)")
      }
    }
    let manifest = try JSONDecoder().decode(OCIManifestDocument.self, from: manifestData)
    let resolved: OCIManifestDocument
    if let descriptors = manifest.manifests {
      let matching = descriptors.filter { d in
        d.platform?.os == "linux"
          && (d.platform?.architecture == "arm64" || d.platform?.architecture == "aarch64")
      }
      guard let chosen = matching.first else {
        let found = Array(Set(descriptors.compactMap { $0.platform?.architecture })).sorted()
          .joined(separator: ",")
        throw BootcOCIError.unsupportedArchitecture(found.isEmpty ? "unknown" : found)
      }
      let platformURL = registryURL(parsed, path: "manifests/\(chosen.digest)")
      let (body, _) = try await getManifest(
        url: platformURL, repo: parsed.repository,
        accepted: [
          "application/vnd.oci.image.manifest.v1+json",
          "application/vnd.docker.distribution.manifest.v2+json",
        ])
      if verifyDigests, "sha256:" + sha256Hex(body) != chosen.digest {
        throw BootcOCIError.digestMismatch("platform manifest \(chosen.digest)")
      }
      resolved = try JSONDecoder().decode(OCIManifestDocument.self, from: body)
    } else {
      resolved = manifest
    }
    guard let layers = resolved.layers, !layers.isEmpty else { throw BootcOCIError.invalidManifest }
    if let config = resolved.config {
      let configURL = registryURL(parsed, path: "blobs/\(config.digest)")
      let (data, response) = try await getData(url: configURL, repo: parsed.repository)
      _ = response
      if verifyDigests, "sha256:" + sha256Hex(data) != config.digest {
        throw BootcOCIError.digestMismatch("config \(config.digest)")
      }
      if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let arch = object["architecture"] as? String, arch != "arm64", arch != "aarch64"
      {
        throw BootcOCIError.unsupportedArchitecture(arch)
      }
    }

    let temp = workingDirectory.appendingPathComponent(
      "bootc-oci-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    let blobURL = temp.appendingPathComponent("blobs.bin")
    _ = FileManager.default.createFile(atPath: blobURL.path, contents: nil)
    let blobHandle = try FileHandle(forWritingTo: blobURL)
    var blobOffset: UInt64 = 0
    let root = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
    do {
      // Pull and decompress several layers at once; layers are applied to the
      // rootfs tree strictly in manifest order so whiteouts stay correct.
      let token = tokens[parsed.repository]
      let maxConcurrent = 4
      var downloaded = [URL?](repeating: nil, count: layers.count)
      try await withThrowingTaskGroup(of: (Int, URL).self) { group in
        var next = 0
        func add(_ index: Int) {
          let layer = layers[index]
          let destination = temp.appendingPathComponent("layer-\(index).blob")
          let tarDestination = temp.appendingPathComponent("layer-\(index).tar")
          let blobURL = registryURL(parsed, path: "blobs/\(layer.digest)")
          group.addTask {
            log("layer \(index + 1)/\(layers.count) \(layer.digest.prefix(19))")
            let layerSession = URLSession(configuration: self.session.configuration)
            defer { layerSession.finishTasksAndInvalidate() }
            try await Self.download(
              session: layerSession, url: blobURL, token: token, to: destination)
            if self.verifyDigests, try sha256Hex(file: destination) != layer.digest {
              throw BootcOCIError.digestMismatch("layer \(layer.digest)")
            }
            let mediaType = layer.mediaType ?? ""
            let tarURL: URL
            if mediaType.contains("zstd") {
              tarURL = try Self.decompressZstd(destination, to: tarDestination)
            } else if mediaType.contains("gzip") {
              tarURL = try Self.decompressGzip(destination, to: tarDestination)
            } else {
              let magic = try Self.magicBytes(destination)
              if magic.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) {
                tarURL = try Self.decompressZstd(destination, to: tarDestination)
              } else if magic.starts(with: [0x1F, 0x8B]) {
                tarURL = try Self.decompressGzip(destination, to: tarDestination)
              } else {
                tarURL = destination
              }
            }
            if tarURL != destination {
              try? FileManager.default.removeItem(at: destination)
            }
            return (index, tarURL)
          }
        }
        while next < maxConcurrent && next < layers.count {
          add(next)
          next += 1
        }
        while let (index, tarURL) = try await group.next() {
          downloaded[index] = tarURL
          if next < layers.count {
            add(next)
            next += 1
          }
        }
      }
      for (index, layer) in layers.enumerated() {
        guard let tarURL = downloaded[index] else {
          throw BootcOCIError.invalidLayer("layer \(layer.digest) was not downloaded")
        }
        let extractor = try TarLayerExtractor(
          root: root, blobURL: blobURL, blobHandle: blobHandle, startOffset: blobOffset)
        try extractor.extract(tarURL)
        blobOffset = extractor.blobOffset
        try? FileManager.default.removeItem(at: tarURL)
      }
      try blobHandle.close()
      return BootcExtractedRootfs(root: root, blobURL: blobURL, temporaryDirectory: temp)
    } catch {
      try? blobHandle.close()
      try? FileManager.default.removeItem(at: temp)
      throw error
    }
  }

  private func registryURL(_ reference: BootcImageReference, path: String) -> URL {
    URL(string: "https://\(reference.registry)/v2/\(reference.repository)/\(path)")!
  }

  private func parseChallenge(_ text: String) -> OCIAuthChallenge {
    var values: [String: String] = [:]
    for part in text.split(separator: ",") {
      let pieces = part.split(separator: "=", maxSplits: 1).map(String.init)
      if pieces.count == 2 {
        var value = pieces[1].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
          value.removeFirst()
          value.removeLast()
        }
        values[pieces[0].trimmingCharacters(in: .whitespaces).lowercased()] = value
      }
    }
    return OCIAuthChallenge(
      realm: values["realm"] ?? "", service: values["service"], scope: values["scope"])
  }

  private func authorize(_ request: inout URLRequest, response: HTTPURLResponse, repo: String)
    async throws
  {
    guard let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
      header.lowercased().hasPrefix("bearer ")
    else {
      throw BootcOCIError.registryHTTP(response.statusCode, request.url?.absoluteString ?? "")
    }
    let challenge = parseChallenge(String(header.dropFirst(7)))
    let authorization = try await fetchBearerToken(challenge: challenge, repo: repo)
    tokens[repo] = authorization
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
  }

  private func fetchBearerToken(challenge: OCIAuthChallenge, repo: String) async throws -> String {
    guard !challenge.realm.isEmpty, let url = URL(string: challenge.realm) else {
      throw BootcOCIError.registryHTTP(401, "unsupported auth challenge")
    }
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
    var items = components.queryItems ?? []
    if let service = challenge.service {
      items.append(URLQueryItem(name: "service", value: service))
    }
    items.append(URLQueryItem(name: "scope", value: challenge.scope ?? "repository:\(repo):pull"))
    components.queryItems = items
    var tokenRequest = URLRequest(url: components.url!)
    tokenRequest.timeoutInterval = 30
    let (data, response) = try await session.data(for: tokenRequest)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP((response as? HTTPURLResponse)?.statusCode ?? 0, "token")
    }
    let decoded = try JSONDecoder().decode(OCIAuthResponse.self, from: data)
    guard let token = decoded.token ?? decoded.accessToken else {
      throw BootcOCIError.registryHTTP(http.statusCode, "token response missing token")
    }
    return "Bearer \(token)"
  }

  private func getManifest(url: URL, repo: String, accepted: [String]) async throws -> (
    Data, String
  ) {
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.setValue(accepted.joined(separator: ", "), forHTTPHeaderField: "Accept")
    if let token = tokens[repo] { request.setValue(token, forHTTPHeaderField: "Authorization") }
    var (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw BootcOCIError.registryHTTP(0, url.absoluteString)
    }
    if http.statusCode == 401 {
      try await authorize(&request, response: http, repo: repo)
      (data, response) = try await session.data(for: request)
      guard let retry = response as? HTTPURLResponse, retry.statusCode == 200 else {
        throw BootcOCIError.registryHTTP(
          (response as? HTTPURLResponse)?.statusCode ?? 0, url.absoluteString)
      }
      return (data, retry.value(forHTTPHeaderField: "Content-Type") ?? "")
    }
    guard http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP(http.statusCode, url.absoluteString)
    }
    return (data, http.value(forHTTPHeaderField: "Content-Type") ?? "")
  }

  private func getData(url: URL, repo: String) async throws -> (Data, URLResponse) {
    var request = URLRequest(url: url)
    request.timeoutInterval = 60
    if let token = tokens[repo] { request.setValue(token, forHTTPHeaderField: "Authorization") }
    var (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw BootcOCIError.registryHTTP(0, url.absoluteString)
    }
    if http.statusCode == 401 {
      try await authorize(&request, response: http, repo: repo)
      (data, response) = try await session.data(for: request)
      guard let retry = response as? HTTPURLResponse, retry.statusCode == 200 else {
        throw BootcOCIError.registryHTTP(
          (response as? HTTPURLResponse)?.statusCode ?? 0, url.absoluteString)
      }
      return (data, retry)
    }
    guard http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP(http.statusCode, url.absoluteString)
    }
    return (data, http)
  }

  private static func download(
    session: URLSession, url: URL, token: String?, to destination: URL
  ) async throws {
    var request = URLRequest(url: url)
    request.timeoutInterval = 600
    if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
    let (fileURL, response) = try await session.download(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw BootcOCIError.registryHTTP(0, url.absoluteString)
    }
    guard http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP(http.statusCode, url.absoluteString)
    }
    try? FileManager.default.removeItem(at: destination)
    try FileManager.default.moveItem(at: fileURL, to: destination)
  }

  private static func magicBytes(_ url: URL) throws -> [UInt8] {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    return Array((try handle.read(upToCount: 8)) ?? Data())
  }

  static func decompressGzip(_ input: URL, to output: URL) throws -> URL {
    try? FileManager.default.removeItem(at: output)
    _ = FileManager.default.createFile(atPath: output.path, contents: nil)
    let candidates = ["/usr/bin/gzip", "/bin/gzip"]
    guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else {
      throw BootcOCIError.unsupportedCompression("gzip executable")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-dc"]
    process.standardInput = try FileHandle(forReadingFrom: input)
    process.standardOutput = try FileHandle(forWritingTo: output)
    process.standardError = Pipe()
    try process.run()
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
      throw BootcOCIError.invalidLayer("gzip decompression failed")
    }
    return output
  }

  static func decompressZstd(_ input: URL, to output: URL) throws -> URL {
    try? FileManager.default.removeItem(at: output)
    _ = FileManager.default.createFile(atPath: output.path, contents: nil)
    do {
      let decoder = try ZstdStreamDecoder()
      let inputHandle = try FileHandle(forReadingFrom: input)
      let outputHandle = try FileHandle(forWritingTo: output)
      defer {
        try? inputHandle.close()
        try? outputHandle.close()
      }
      try decoder.decodeStream(input: inputHandle, output: outputHandle)
      return output
    } catch let error as BootcOCIError {
      throw error
    } catch {
      let candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
      guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
      else {
        throw BootcOCIError.unsupportedCompression("zstd (\(error))")
      }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: path)
      process.arguments = ["-dc"]
      process.standardInput = try FileHandle(forReadingFrom: input)
      process.standardOutput = try FileHandle(forWritingTo: output)
      process.standardError = Pipe()
      try process.run()
      process.waitUntilExit()
      guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw BootcOCIError.invalidLayer("zstd decompression failed")
      }
      return output
    }
  }
}

public final class BootcExtractedRootfs: @unchecked Sendable {
  public let root: Ext4Node
  public let blobURL: URL
  public let temporaryDirectory: URL
  init(root: Ext4Node, blobURL: URL, temporaryDirectory: URL) {
    self.root = root
    self.blobURL = blobURL
    self.temporaryDirectory = temporaryDirectory
  }
  public func cleanup() { try? FileManager.default.removeItem(at: temporaryDirectory) }
}

// MARK: - Zstandard stream decoding

private struct ZSTDInBuffer {
  var src: UnsafeRawPointer?
  var size: Int
  var pos: Int
}
private struct ZSTDOutBuffer {
  var dst: UnsafeMutableRawPointer?
  var size: Int
  var pos: Int
}

private final class ZstdStreamDecoder {
  typealias CreateFn = @convention(c) () -> OpaquePointer?
  typealias FreeFn = @convention(c) (OpaquePointer?) -> Int
  typealias InitFn = @convention(c) (OpaquePointer?) -> Int
  typealias DecompressFn =
    @convention(c) (OpaquePointer?, UnsafeMutableRawPointer, UnsafeRawPointer) -> Int
  typealias IsErrorFn = @convention(c) (Int) -> UInt32

  private let stream: OpaquePointer
  private let freeFn: FreeFn
  private let initFn: InitFn
  private let decompressFn: DecompressFn
  private let isErrorFn: IsErrorFn

  init() throws {
    let candidates = [
      "libzstd.1.dylib", "/opt/homebrew/lib/libzstd.1.dylib", "/opt/homebrew/lib/libzstd.dylib",
      "/usr/local/lib/libzstd.1.dylib", "/usr/local/lib/libzstd.dylib", "/usr/lib/libzstd.1.dylib",
      "libzstd.so.1", "/usr/lib/x86_64-linux-gnu/libzstd.so.1",
    ]
    var handle: UnsafeMutableRawPointer?
    for candidate in candidates {
      handle = dlopen(candidate, RTLD_NOW)
      if handle != nil { break }
    }
    guard let library = handle else {
      throw BootcOCIError.unsupportedCompression("libzstd not found")
    }
    guard let createSym = dlsym(library, "ZSTD_createDStream"),
      let freeSym = dlsym(library, "ZSTD_freeDStream"),
      let initSym = dlsym(library, "ZSTD_initDStream"),
      let decompressSym = dlsym(library, "ZSTD_decompressStream"),
      let isErrorSym = dlsym(library, "ZSTD_isError")
    else { throw BootcOCIError.unsupportedCompression("libzstd symbols missing") }
    let createFn = unsafeBitCast(createSym, to: CreateFn.self)
    freeFn = unsafeBitCast(freeSym, to: FreeFn.self)
    initFn = unsafeBitCast(initSym, to: InitFn.self)
    decompressFn = unsafeBitCast(decompressSym, to: DecompressFn.self)
    isErrorFn = unsafeBitCast(isErrorSym, to: IsErrorFn.self)
    guard let created = createFn() else {
      throw BootcOCIError.unsupportedCompression("could not create zstd stream")
    }
    stream = created
    _ = initFn(stream)
  }

  deinit { _ = freeFn(stream) }

  func decodeStream(input: FileHandle, output: FileHandle) throws {
    let inBuffer = [UInt8](repeating: 0, count: 1 << 16)
    let outBuffer = [UInt8](repeating: 0, count: 1 << 17)
    var frameDone = false
    let outCapacity = outBuffer.count
    var sawData = false
    while let chunk = try input.read(upToCount: inBuffer.count), !chunk.isEmpty {
      sawData = true
      if frameDone {
        _ = initFn(stream)
        frameDone = false
      }
      try chunk.withUnsafeBytes { raw in
        var input = ZSTDInBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
        while input.pos < input.size {
          var outputData = Data()
          var result = 0
          var scratch = outBuffer
          scratch.withUnsafeMutableBytes { rawOut in
            var out = ZSTDOutBuffer(dst: rawOut.baseAddress, size: outCapacity, pos: 0)
            result = withUnsafeMutablePointer(to: &out) { outPtr in
              withUnsafePointer(to: &input) { inPtr in
                decompressFn(
                  stream, UnsafeMutableRawPointer(outPtr), UnsafeRawPointer(inPtr))
              }
            }
            if result >= 0, out.pos > 0, let base = rawOut.baseAddress {
              outputData = Data(bytes: base, count: out.pos)
            }
          }
          guard result >= 0, isErrorFn(result) == 0 else {
            throw BootcOCIError.invalidLayer("zstd decompression failed")
          }
          if !outputData.isEmpty { try output.write(contentsOf: outputData) }
          if result == 0 {
            frameDone = true
            if input.pos < input.size {
              _ = initFn(stream)
              frameDone = false
            }
          }
        }
      }
    }
    guard sawData, frameDone else {
      throw BootcOCIError.invalidLayer("truncated zstd stream")
    }
  }
}

// MARK: - Tar layer extraction

private struct TarHeader {
  let name: String
  let mode: UInt32
  let uid: UInt32
  let gid: UInt32
  let size: UInt64
  let mtime: UInt32
  let typeflag: UInt8
  let linkname: String
  let devMajor: Int
  let devMinor: Int

  init(_ data: Data) throws {
    guard data.count == 512 else { throw BootcOCIError.invalidLayer("short tar header") }
    let bytes = Array(data)
    func field(_ start: Int, _ length: Int) -> [UInt8] {
      var out = Array(bytes[start..<(start + length)])
      if let first = out.first, first & 0x80 != 0 {
        // GNU base-256 numeric field.
        let negative = first == 0xFF
        var value: UInt64 = 0
        for (i, b) in out.enumerated() {
          let byte = i == 0 ? (b & 0x7F) : b
          value = (value << 8) | UInt64(byte)
        }
        let signed =
          negative ? Int64(bitPattern: ~value & ((1 << (out.count * 8)) - 1)) : Int64(value)
        let clamped = max(0, signed)
        let text = String(clamped)
        return Array(text.utf8)
      }
      out = out.prefix { $0 != 0 && $0 != 32 }.map { $0 }
      return out
    }
    func octal(_ start: Int, _ length: Int) throws -> UInt64 {
      let f = field(start, length)
      guard !f.isEmpty else { return 0 }
      let text = String(decoding: f, as: UTF8.self).trimmingCharacters(in: .whitespaces)
      guard let value = UInt64(text, radix: 8) else {
        throw BootcOCIError.invalidLayer("bad tar numeric field \(text)")
      }
      return value
    }
    func string(_ start: Int, _ length: Int) -> String {
      let bytes = Array(bytes[start..<(start + length)]).prefix { $0 != 0 }
      return String(decoding: bytes, as: UTF8.self)
    }
    name = string(0, 100)
    mode = UInt32(try octal(100, 8))
    uid = UInt32(try octal(108, 8))
    gid = UInt32(try octal(116, 8))
    size = try octal(124, 12)
    mtime = UInt32(truncatingIfNeeded: try octal(136, 12))
    typeflag = bytes[156]
    linkname = string(157, 100)
    devMajor = Int(try octal(329, 8))
    devMinor = Int(try octal(337, 8))
  }
}

private func parsePax(_ data: Data) -> [String: Data] {
  var result: [String: Data] = [:]
  let bytes = Array(data)
  var index = 0
  while index < bytes.count {
    var length = 0
    var cursor = index
    while cursor < bytes.count, bytes[cursor] >= 48, bytes[cursor] <= 57 {
      length = length * 10 + Int(bytes[cursor] - 48)
      cursor += 1
    }
    guard length > 0, index + length <= bytes.count, cursor < bytes.count, bytes[cursor] == 32
    else { break }
    let recordEnd = index + length
    let contentStart = cursor + 1
    let contentEnd =
      recordEnd > contentStart && bytes[recordEnd - 1] == 10 ? recordEnd - 1 : recordEnd
    if contentStart <= contentEnd,
      let equals = bytes[contentStart..<contentEnd].firstIndex(of: 61)
    {
      let key = String(decoding: bytes[contentStart..<equals], as: UTF8.self)
      var value = Data(bytes[(equals + 1)..<contentEnd])
      if key.hasPrefix("LIBARCHIVE.xattr.") {
        let encodedName = String(key.dropFirst("LIBARCHIVE.xattr.".count))
        if let decodedName = Data(base64Encoded: encodedName).flatMap({
          String(data: $0, encoding: .utf8)
        }) {
          if let decodedValue = Data(base64Encoded: value) { value = decodedValue }
          result["SCHILY.xattr." + decodedName] = value
          index = recordEnd
          continue
        }
      }
      result[key] = value
    }
    index = recordEnd
  }
  return result
}

final class TarLayerExtractor {
  let root: Ext4Node
  private let blobURL: URL
  private let blobHandle: FileHandle
  private(set) var blobOffset: UInt64

  init(root: Ext4Node, blobURL: URL, blobHandle: FileHandle, startOffset: UInt64) throws {
    self.root = root
    self.blobURL = blobURL
    self.blobHandle = blobHandle
    self.blobOffset = startOffset
    try blobHandle.seek(toOffset: startOffset)
  }

  func extract(_ tarURL: URL) throws {
    let handle = try FileHandle(forReadingFrom: tarURL)
    defer { try? handle.close() }
    var pendingPax: [String: Data] = [:]
    var pendingLongName: Data?
    var pendingLongLink: Data?
    var pendingHardlinks: [(parent: Ext4Node, name: String, target: [String])] = []
    while true {
      guard let headerData = try handle.read(upToCount: 512), !headerData.isEmpty else { break }
      if headerData.count < 512 {
        throw BootcOCIError.invalidLayer("truncated tar header")
      }
      if headerData.allSatisfy({ $0 == 0 }) { break }
      let header = try TarHeader(headerData)
      let dataOffset = handle.offsetInFile
      var size = header.size
      if let paxSize = pendingPax["size"].flatMap({ String(data: $0, encoding: .utf8) }),
        let parsed = UInt64(paxSize)
      {
        size = parsed
      }
      switch header.typeflag {
      case UInt8(ascii: "x"):
        let body = try readExactly(handle, count: Int(header.size))
        for (k, v) in parsePax(body) { pendingPax[k] = v }
        try handle.seek(toOffset: dataOffset + padded(header.size))
        continue
      case UInt8(ascii: "g"):
        try handle.seek(toOffset: dataOffset + padded(header.size))
        continue
      case UInt8(ascii: "L"):
        let body = try readExactly(handle, count: Int(header.size))
        pendingLongName = Data(body.prefix { $0 != 0 })
        try handle.seek(toOffset: dataOffset + padded(header.size))
        continue
      case UInt8(ascii: "K"):
        let body = try readExactly(handle, count: Int(header.size))
        pendingLongLink = Data(body.prefix { $0 != 0 })
        try handle.seek(toOffset: dataOffset + padded(header.size))
        continue
      default:
        break
      }
      var pathData: Data = pendingPax["path"] ?? pendingLongName ?? Data(header.name.utf8)
      if let paxPath = pendingPax["path"] { pathData = paxPath }
      if let longName = pendingLongName { pathData = longName }
      var linkData: Data = pendingPax["linkpath"] ?? pendingLongLink ?? Data(header.linkname.utf8)
      if let paxLink = pendingPax["linkpath"] { linkData = paxLink }
      if let longLink = pendingLongLink { linkData = longLink }
      let pax = pendingPax
      pendingPax.removeAll()
      pendingLongName = nil
      pendingLongLink = nil

      var uid = header.uid
      if let text = pax["uid"].flatMap({ String(data: $0, encoding: .utf8) }), let v = UInt32(text)
      {
        uid = v
      }
      var gid = header.gid
      if let text = pax["gid"].flatMap({ String(data: $0, encoding: .utf8) }), let v = UInt32(text)
      {
        gid = v
      }
      var mtime = header.mtime
      if let text = pax["mtime"].flatMap({ String(data: $0, encoding: .utf8) }),
        let v = Double(text)
      {
        mtime = v > 0 && v < Double(UInt32.max) ? UInt32(v) : 0
      }
      var xattrs: [String: Data] = [:]
      for (key, value) in pax where key.hasPrefix("SCHILY.xattr.") {
        xattrs[String(key.dropFirst("SCHILY.xattr.".count))] = value
      }

      let components = try normalizePath(pathData)
      if components.isEmpty {
        try handle.seek(toOffset: dataOffset + padded(header.size))
        continue
      }
      let name = components.last!
      let parentComponents = Array(components.dropLast())
      if name == ".wh..wh..opq" {
        if let parent = lookup(parentComponents), parent.kind == .directory {
          parent.children.removeAll()
          parent.childOrder.removeAll()
        }
        try handle.seek(toOffset: dataOffset + padded(size))
        continue
      }
      if name.hasPrefix(".wh.") {
        if !name.hasPrefix(".wh..wh."), let parent = lookup(parentComponents),
          parent.kind == .directory
        {
          parent.removeChild(String(name.dropFirst(4)))
        }
        try handle.seek(toOffset: dataOffset + padded(size))
        continue
      }
      let parent = try ensureDirectory(parentComponents)
      switch header.typeflag {
      case 0, UInt8(ascii: "0"), UInt8(ascii: "7"):
        let node = Ext4Node(
          kind: .regular, permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid,
          mtime: mtime,
          xattrs: xattrs)
        node.source = Ext4FileSource(url: blobURL, offset: blobOffset, length: size)
        try streamToBlob(handle, count: Int(size))
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "1"):
        let target = try normalizePath(linkData)
        if let existing = lookup(target) {
          parent.setChild(name, existing)
        } else {
          pendingHardlinks.append((parent, name, target))
        }
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "2"):
        let target = String(decoding: linkData, as: UTF8.self)
        let node = Ext4Node(
          kind: .symlink, permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid,
          mtime: mtime,
          xattrs: xattrs, symlinkTarget: target)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "3"):
        let node = Ext4Node(
          kind: .character(device: encodedDevice(major: header.devMajor, minor: header.devMinor)),
          permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid, mtime: mtime,
          xattrs: xattrs)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "4"):
        let node = Ext4Node(
          kind: .block(device: encodedDevice(major: header.devMajor, minor: header.devMinor)),
          permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid, mtime: mtime,
          xattrs: xattrs)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "5"):
        if let existing = parent.children[name], existing.kind == .directory {
          existing.permissions = UInt16(header.mode & 0o7777)
          existing.uid = uid
          existing.gid = gid
          existing.mtime = mtime
          existing.xattrs = xattrs
        } else {
          let node = Ext4Node(
            kind: .directory, permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid,
            mtime: mtime,
            xattrs: xattrs)
          parent.setChild(name, node)
        }
        try handle.seek(toOffset: dataOffset + padded(size))
      case UInt8(ascii: "6"):
        let node = Ext4Node(
          kind: .fifo, permissions: UInt16(header.mode & 0o7777), uid: uid, gid: gid, mtime: mtime,
          xattrs: xattrs)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + padded(size))
      default:
        try handle.seek(toOffset: dataOffset + padded(size))
      }
    }
    for pending in pendingHardlinks {
      if let node = lookup(pending.target) {
        pending.parent.setChild(pending.name, node)
      } else {
        throw BootcOCIError.invalidLayer(
          "hardlink target missing \(pending.target.joined(separator: "/"))")
      }
    }
    try blobHandle.seek(toOffset: blobOffset)
  }

  private func encodedDevice(major: Int, minor: Int) -> UInt32 {
    if major < 256 && minor < 256 {
      return (UInt32(major) << 8) | UInt32(minor)
    }
    return (UInt32(minor & 0xFF)) | (UInt32(major) << 8)
      | (UInt32(minor & ~0xFF) << 12)
  }

  private func padded(_ size: UInt64) -> UInt64 { (size + 511) & ~511 }

  private func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
    var result = Data()
    result.reserveCapacity(count)
    while result.count < count {
      let chunk = try handle.read(upToCount: count - result.count) ?? Data()
      if chunk.isEmpty { throw BootcOCIError.invalidLayer("unexpected end of tar entry") }
      result.append(chunk)
    }
    return result
  }

  private func streamToBlob(_ handle: FileHandle, count: Int) throws {
    var remaining = count
    while remaining > 0 {
      let chunk = try handle.read(upToCount: min(remaining, 1 << 20)) ?? Data()
      if chunk.isEmpty { throw BootcOCIError.invalidLayer("unexpected end of file data") }
      try blobHandle.write(contentsOf: chunk)
      blobOffset += UInt64(chunk.count)
      remaining -= chunk.count
    }
  }

  private func normalizePath(_ data: Data) throws -> [String] {
    let raw = String(decoding: data, as: UTF8.self)
    var components: [String] = []
    for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." { throw BootcOCIError.invalidLayer("path escapes root: \(raw)") }
      if part.utf8.count > 255 { throw BootcOCIError.invalidLayer("name too long: \(raw)") }
      components.append(String(part))
    }
    return components
  }

  private func lookup(_ components: [String]) -> Ext4Node? {
    var node = root
    for name in components {
      guard node.kind == .directory, let next = node.children[name] else { return nil }
      node = next
    }
    return node
  }

  private func ensureDirectory(_ components: [String]) throws -> Ext4Node {
    var node = root
    for name in components {
      if let existing = node.children[name] {
        if existing.kind != .directory {
          let replacement = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
          node.setChild(name, replacement)
          node = replacement
        } else {
          node = existing
        }
      } else {
        let created = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
        node.setChild(name, created)
        node = created
      }
    }
    return node
  }
}
