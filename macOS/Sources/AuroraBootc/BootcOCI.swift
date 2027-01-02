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
  case invalidURL(String)
  case hostNotPublic(String)
  case verificationUnavailable
  case registryNotAllowed(String)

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
    case .invalidURL(let what): return "invalid or insecure OCI URL: \(what)"
    case .hostNotPublic(let host): return "OCI host resolves to a non-public address: \(host)"
    case .verificationUnavailable:
      return
        "image has no cosign signature policy to verify; pass allowUnverifiedImage: true only after explicit opt-in"
    case .registryNotAllowed(let host): return "OCI registry is not allowed: \(host)"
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
    let annotations: [String: String]?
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
    let artifactType: String?
    let annotations: [String: String]?
  }
  let mediaType: String?
  let artifactType: String?
  let config: Config?
  let layers: [Layer]?
  let manifests: [Descriptor]?
  let subject: Descriptor?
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

private let maximumManifestBytes = 16 << 20
private let maximumConfigBytes = 16 << 20
private let maximumTokenBytes = 1 << 20
private let maximumLayerCompressedBytes: UInt64 = 32 << 30
private let maximumLayerUncompressedBytes: UInt64 = 32 << 30
private let maximumLayerCount = 256
private let maximumTotalLayerBytes: UInt64 = 32 << 30

final class ByteBudget: @unchecked Sendable {
  private let lock = NSLock()
  private var remaining: UInt64

  init(limit: UInt64) { remaining = limit }

  func consume(_ count: UInt64) throws {
    lock.lock()
    defer { lock.unlock() }
    guard count <= remaining else {
      throw BootcOCIError.invalidLayer("aggregate layer size exceeds limit")
    }
    remaining -= count
  }
}

private func isValidSHA256Digest(_ value: String) -> Bool {
  BootablesCatalog.isValidDigest(value)
}

private func validateSecureURL(_ url: URL) throws -> URL {
  guard url.scheme == "https", let host = url.host, !host.isEmpty,
    url.user == nil, url.password == nil, url.fragment == nil,
    url.port == nil || url.port == 443
  else {
    throw BootcOCIError.invalidURL(url.absoluteString)
  }
  try validatePublicHost(host)
  return url
}

private final class RegistryRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable
{
  private let originalHost: String?
  private let allowedHosts: Set<String>?

  init(originalHost: String? = nil, allowedHosts: Set<String>? = nil) {
    self.originalHost = originalHost?.lowercased()
    self.allowedHosts = allowedHosts.map { Set($0.map { $0.lowercased() }) }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url,
      let validated = try? validateSecureURL(url), validated.host != nil
    else {
      completionHandler(nil)
      return
    }
    var redirected = request
    let newHost = url.host?.lowercased() ?? ""
    if let allowedHosts, !allowedHosts.contains(newHost) {
      completionHandler(nil)
      return
    }
    if let originalHost, newHost != originalHost {
      redirected.setValue(nil, forHTTPHeaderField: "Authorization")
    }
    completionHandler(redirected)
  }
}

private final class BoundedDownloadDelegate: NSObject, URLSessionDataDelegate,
  @unchecked Sendable
{
  private let handle: FileHandle
  private let maxBytes: UInt64
  private let expectedBytes: UInt64?
  private let originalHost: String?
  private var session: URLSession?
  private var task: URLSessionDataTask?
  private var continuation: CheckedContinuation<Void, Error>?
  private var total: UInt64 = 0
  private var failure: Error?
  private var finished = false
  private let lock = NSLock()

  init(handle: FileHandle, maxBytes: UInt64, expectedBytes: UInt64?, originalHost: String?) {
    self.handle = handle
    self.maxBytes = maxBytes
    self.expectedBytes = expectedBytes
    self.originalHost = originalHost?.lowercased()
  }

  func attach(continuation: CheckedContinuation<Void, Error>, session: URLSession) {
    lock.lock()
    self.continuation = continuation
    self.session = session
    lock.unlock()
  }

  func start(request: URLRequest) {
    lock.lock()
    if let failure {
      let continuation = self.continuation
      let session = self.session
      self.continuation = nil
      self.session = nil
      finished = true
      lock.unlock()
      session?.finishTasksAndInvalidate()
      continuation?.resume(throwing: failure)
      return
    }
    let dataTask = session?.dataTask(with: request)
    task = dataTask
    lock.unlock()
    dataTask?.resume()
  }

  func cancel() {
    fail(BootcOCIError.invalidLayer("layer download cancelled"))
  }

  private func fail(_ error: Error) {
    lock.lock()
    if failure == nil { failure = error }
    let task = self.task
    let alreadyFinished = finished
    lock.unlock()
    task?.cancel()
    if alreadyFinished { finishIfNeeded() }
  }

  private func finishIfNeeded() {
    lock.lock()
    guard !finished else {
      lock.unlock()
      return
    }
    finished = true
    let continuation = self.continuation
    let failure = self.failure
    let session = self.session
    self.continuation = nil
    self.session = nil
    lock.unlock()
    session?.finishTasksAndInvalidate()
    if let failure {
      continuation?.resume(throwing: failure)
    } else {
      continuation?.resume()
    }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      fail(BootcOCIError.registryHTTP(0, dataTask.originalRequest?.url?.absoluteString ?? ""))
      completionHandler(.cancel)
      return
    }
    guard http.statusCode == 200 else {
      fail(
        BootcOCIError.registryHTTP(
          http.statusCode, dataTask.originalRequest?.url?.absoluteString ?? ""))
      completionHandler(.cancel)
      return
    }
    if http.expectedContentLength > 0, UInt64(http.expectedContentLength) > maxBytes {
      fail(BootcOCIError.invalidLayer("layer download exceeds limit"))
      completionHandler(.cancel)
      return
    }
    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    total += UInt64(data.count)
    let overLimit = total > maxBytes
    let target = expectedBytes.map { total > $0 } ?? false
    lock.unlock()
    if overLimit {
      fail(BootcOCIError.invalidLayer("layer download exceeds limit"))
      return
    }
    if target {
      fail(BootcOCIError.digestMismatch("layer size"))
      return
    }
    do {
      try handle.write(contentsOf: data)
    } catch {
      fail(error)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    let addresses = metrics.transactionMetrics.compactMap(\.remoteAddress)
    guard !addresses.isEmpty,
      addresses.contains(where: { isPrivateIPAddressString($0) })
    else { return }
    lock.lock()
    if failure == nil, !finished {
      failure = BootcOCIError.hostNotPublic(task.originalRequest?.url?.host ?? "peer")
    }
    let task = self.task
    lock.unlock()
    task?.cancel()
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    if let error, failure == nil {
      failure = error
    } else if let expectedBytes, failure == nil, total != expectedBytes {
      failure = BootcOCIError.digestMismatch("layer size")
    }
    lock.unlock()
    finishIfNeeded()
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, let validated = try? validateSecureURL(url) else {
      completionHandler(nil)
      return
    }
    var redirected = request
    let newHost = validated.host?.lowercased() ?? ""
    if let originalHost, newHost != originalHost {
      redirected.setValue(nil, forHTTPHeaderField: "Authorization")
    }
    completionHandler(redirected)
  }
}

public final class BootcOCIClient: @unchecked Sendable {
  private let session: URLSession
  private let verifyDigests: Bool
  private let allowUnverifiedImage: Bool
  private let allowedRegistries: Set<String>?
  private let tokenLock = NSLock()
  private var tokens: [String: String] = [:]

  public init(
    session: URLSession = .shared,
    verifyDigests: Bool = true,
    allowUnverifiedImage: Bool = false,
    allowedRegistries: Set<String>? = nil
  ) {
    self.session = session
    self.verifyDigests = verifyDigests
    self.allowUnverifiedImage = allowUnverifiedImage
    self.allowedRegistries = allowedRegistries.map { Set($0.map { $0.lowercased() }) }
  }

  private func tokenKey(registry: String, repo: String) -> String {
    registry.lowercased() + "|" + repo.lowercased()
  }

  private func token(for registry: String, repo: String) -> String? {
    tokenLock.lock()
    defer { tokenLock.unlock() }
    return tokens[tokenKey(registry: registry, repo: repo)]
  }

  private func setToken(_ value: String, for registry: String, repo: String) {
    tokenLock.lock()
    tokens[tokenKey(registry: registry, repo: repo)] = value
    tokenLock.unlock()
  }

  static func isAllowedRealmHost(_ realmHost: String, registryHost: String) -> Bool {
    let realm = realmHost.lowercased()
    let registry = registryHost.lowercased()
    if realm == registry { return true }
    // Exact cross-host allowlist. Do not derive "last two labels": that would
    // trust sibling tenants on public suffixes like co.uk/amazonaws.com/pkg.dev.
    switch registry {
    case "registry-1.docker.io", "docker.io", "index.docker.io":
      return realm == "auth.docker.io"
    default:
      return false
    }
  }

  public func fetchRootfs(
    reference: String,
    expectedDigest: String? = nil,
    cosignPolicy: SigstoreCosignPolicy? = nil,
    workingDirectory: URL,
    log: @escaping @Sendable (String) -> Void = { _ in }
  ) async throws -> BootcExtractedRootfs {
    if cosignPolicy == nil && !allowUnverifiedImage {
      throw BootcOCIError.verificationUnavailable
    }
    guard let parsed = BootcImageReference(reference) else {
      throw BootcOCIError.invalidReference(reference)
    }
    if let allowedRegistries, !allowedRegistries.contains(parsed.registry.lowercased()) {
      throw BootcOCIError.registryNotAllowed(parsed.registry)
    }
    try validatePublicHost(parsed.registry)
    if let pinned = parsed.digest {
      guard isValidSHA256Digest(pinned) else {
        throw BootcOCIError.invalidReference(reference)
      }
      if let expectedDigest, expectedDigest != pinned {
        throw BootcOCIError.digestMismatch("manifest pin \(expectedDigest)")
      }
    }
    if let expectedDigest, !isValidSHA256Digest(expectedDigest) {
      throw BootcOCIError.digestMismatch("invalid expected digest \(expectedDigest)")
    }
    let manifestRef = parsed.digest ?? parsed.tag ?? "latest"
    let indexURL = try registryURL(parsed, path: "manifests/\(manifestRef)")
    let (manifestData, _) = try await getManifest(
      url: indexURL, repo: parsed.repository,
      accepted: [
        "application/vnd.oci.image.index.v1+json",
        "application/vnd.docker.distribution.manifest.list.v2+json",
        "application/vnd.oci.image.manifest.v1+json",
        "application/vnd.docker.distribution.manifest.v2+json",
      ], maxBytes: maximumManifestBytes)
    let manifestDigest = "sha256:" + sha256Hex(manifestData)
    let resolvedPin = parsed.digest ?? expectedDigest
    if let resolvedPin {
      guard manifestDigest == resolvedPin else {
        throw BootcOCIError.digestMismatch("manifest \(parsed.canonical)")
      }
    }
    if let cosignPolicy {
      log("verifying cosign signature for \(manifestDigest)")
      try await verifyCosignSignature(
        reference: parsed, digest: manifestDigest, policy: cosignPolicy, log: log)
      log("cosign signature verified")
    }
    let manifest = try JSONDecoder().decode(OCIManifestDocument.self, from: manifestData)
    let resolved: OCIManifestDocument
    if let descriptors = manifest.manifests, !descriptors.isEmpty {
      let matching = descriptors.filter { d in
        d.platform?.os == "linux"
          && (d.platform?.architecture == "arm64" || d.platform?.architecture == "aarch64")
      }
      guard let chosen = matching.first else {
        let found = Array(Set(descriptors.compactMap { $0.platform?.architecture })).sorted()
          .joined(separator: ",")
        throw BootcOCIError.unsupportedArchitecture(found.isEmpty ? "unknown" : found)
      }
      guard isValidSHA256Digest(chosen.digest) else {
        throw BootcOCIError.invalidManifest
      }
      let platformURL = try registryURL(parsed, path: "manifests/\(chosen.digest)")
      let (body, _) = try await getManifest(
        url: platformURL, repo: parsed.repository,
        accepted: [
          "application/vnd.oci.image.manifest.v1+json",
          "application/vnd.docker.distribution.manifest.v2+json",
        ], maxBytes: maximumManifestBytes)
      if verifyDigests, "sha256:" + sha256Hex(body) != chosen.digest {
        throw BootcOCIError.digestMismatch("platform manifest \(chosen.digest)")
      }
      resolved = try JSONDecoder().decode(OCIManifestDocument.self, from: body)
    } else {
      resolved = manifest
    }
    guard let layers = resolved.layers, !layers.isEmpty else { throw BootcOCIError.invalidManifest }
    guard layers.count <= maximumLayerCount else {
      throw BootcOCIError.invalidLayer("image has too many layers (\(layers.count))")
    }
    var totalCompressed: UInt64 = 0
    for layer in layers {
      guard isValidSHA256Digest(layer.digest) else {
        throw BootcOCIError.invalidLayer("invalid digest \(layer.digest)")
      }
      guard let size = layer.size else {
        throw BootcOCIError.invalidLayer("layer \(layer.digest) is missing its size")
      }
      guard size <= maximumLayerCompressedBytes else {
        throw BootcOCIError.invalidLayer("layer \(layer.digest) is too large")
      }
      let (sum, overflow) = totalCompressed.addingReportingOverflow(size)
      guard !overflow, sum <= maximumTotalLayerBytes else {
        throw BootcOCIError.invalidLayer("aggregate layer download exceeds limit")
      }
      totalCompressed = sum
    }
    if let config = resolved.config {
      guard isValidSHA256Digest(config.digest) else {
        throw BootcOCIError.invalidManifest
      }
      if let size = config.size, size > UInt64(maximumConfigBytes) {
        throw BootcOCIError.invalidManifest
      }
      let configURL = try registryURL(parsed, path: "blobs/\(config.digest)")
      let (data, _) = try await getData(
        url: configURL, repo: parsed.repository, maxBytes: maximumConfigBytes)
      if verifyDigests, "sha256:" + sha256Hex(data) != config.digest {
        throw BootcOCIError.digestMismatch("config \(config.digest)")
      }
      if let size = config.size, UInt64(data.count) != size {
        throw BootcOCIError.digestMismatch("config size \(config.digest)")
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
    let blobFD = open(blobURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard blobFD >= 0 else {
      try? FileManager.default.removeItem(at: temp)
      throw BootcOCIError.extractionFailed("cannot create blob store")
    }
    let blobHandle = FileHandle(fileDescriptor: blobFD, closeOnDealloc: false)
    var blobOffset: UInt64 = 0
    let root = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
    do {
      let token = self.token(for: parsed.registry, repo: parsed.repository)
      let outputBudget = ByteBudget(limit: maximumTotalLayerBytes)
      let maxConcurrent = 4
      var downloaded = [URL?](repeating: nil, count: layers.count)
      try await withThrowingTaskGroup(of: (Int, URL).self) { group in
        var next = 0
        func add(_ index: Int) {
          let layer = layers[index]
          let destination = temp.appendingPathComponent("layer-\(index).blob")
          let tarDestination = temp.appendingPathComponent("layer-\(index).tar")
          group.addTask {
            log("layer \(index + 1)/\(layers.count) \(layer.digest.prefix(19))")
            let blobURL = try self.registryURL(parsed, path: "blobs/\(layer.digest)")
            let maxBytes = min(
              layer.size ?? maximumLayerCompressedBytes, maximumLayerCompressedBytes)
            try await self.download(
              url: blobURL, repo: parsed.repository, token: token,
              to: destination, expectedBytes: layer.size, maxBytes: maxBytes)
            if self.verifyDigests,
              try BootcOCIClient.fileSHA256(destination) != layer.digest
            {
              throw BootcOCIError.digestMismatch("layer \(layer.digest)")
            }
            if let expected = layer.size {
              let actual = try Self.fileSize(destination)
              guard actual == expected else {
                throw BootcOCIError.digestMismatch("layer size \(layer.digest)")
              }
            }
            let mediaType = layer.mediaType ?? ""
            let tarURL: URL
            if mediaType.contains("zstd") {
              tarURL = try Self.decompressZstd(
                destination, to: tarDestination, maxBytes: maximumLayerUncompressedBytes,
                budget: outputBudget)
            } else if mediaType.contains("gzip") {
              tarURL = try Self.decompressGzip(
                destination, to: tarDestination, maxBytes: maximumLayerUncompressedBytes,
                budget: outputBudget)
            } else {
              let magic = try Self.magicBytes(destination)
              if magic.starts(with: [0x28, 0xB5, 0x2F, 0xFD]) {
                tarURL = try Self.decompressZstd(
                  destination, to: tarDestination, maxBytes: maximumLayerUncompressedBytes,
                  budget: outputBudget)
              } else if magic.starts(with: [0x1F, 0x8B]) {
                tarURL = try Self.decompressGzip(
                  destination, to: tarDestination, maxBytes: maximumLayerUncompressedBytes,
                  budget: outputBudget)
              } else {
                tarURL = destination
              }
            }
            if tarURL != destination {
              try? FileManager.default.removeItem(at: destination)
            }
            let size = try Self.fileSize(tarURL)
            guard size <= maximumLayerUncompressedBytes else {
              throw BootcOCIError.invalidLayer("decompressed layer exceeds limit")
            }
            if tarURL == destination { try outputBudget.consume(size) }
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

  static func fileSHA256(_ url: URL) throws -> String {
    "sha256:" + (try sha256Hex(file: url))
  }

  func verifyCosignSignature(
    reference: BootcImageReference,
    digest: String,
    policy: SigstoreCosignPolicy,
    log: @escaping @Sendable (String) -> Void
  ) async throws {
    let hex = digest.hasPrefix("sha256:") ? String(digest.dropFirst(7)) : digest
    guard hex.count == 64, hex.allSatisfy({ ($0 >= "a" && $0 <= "f") || ($0 >= "0" && $0 <= "9") })
    else {
      throw SigstoreVerificationError.invalidBundle("invalid target digest")
    }
    var publicKeyPEM: Data?
    if case .publicKey(let urlString) = policy.kind {
      publicKeyPEM = try await fetchCosignPublicKey(urlString)
    }
    var attempted = false
    var lastError: Error?
    let descriptors = await discoverBundleReferrers(reference: reference, digest: digest)
    for descriptor in descriptors {
      do {
        guard isValidSHA256Digest(descriptor.digest) else {
          throw SigstoreVerificationError.invalidBundle("invalid bundle manifest digest")
        }
        let manifestURL = try registryURL(reference, path: "manifests/\(descriptor.digest)")
        let (manifestData, _) = try await getManifest(
          url: manifestURL, repo: reference.repository,
          accepted: [
            "application/vnd.oci.image.manifest.v1+json",
            "application/vnd.oci.artifact.manifest.v1+json",
          ], maxBytes: maximumManifestBytes)
        if verifyDigests,
          "sha256:" + sha256Hex(manifestData) != descriptor.digest
        {
          throw SigstoreVerificationError.invalidBundle("bundle manifest digest mismatch")
        }
        let document = try JSONDecoder().decode(OCIManifestDocument.self, from: manifestData)
        guard document.subject?.digest == digest else {
          throw SigstoreVerificationError.invalidBundle(
            "bundle manifest subject does not match image digest")
        }
        for layer in document.layers ?? [] {
          let isBundleLayer =
            layer.mediaType?.hasPrefix("application/vnd.dev.sigstore.bundle.") == true
            || layer.annotations?["org.opencontainers.image.title"]?.hasSuffix(".sigstore.json")
              == true
          guard isBundleLayer, isValidSHA256Digest(layer.digest) else { continue }
          let blobURL = try registryURL(reference, path: "blobs/\(layer.digest)")
          let (blob, _) = try await getData(
            url: blobURL, repo: reference.repository, maxBytes: 4 << 20)
          if verifyDigests, "sha256:" + sha256Hex(blob) != layer.digest {
            throw SigstoreVerificationError.invalidBundle("bundle blob digest mismatch")
          }
          attempted = true
          do {
            try SigstoreCosignVerifier.verifyBundle(
              data: blob, targetDigest: digest, policy: policy, publicKeyPEM: publicKeyPEM)
            log("verified Sigstore bundle \(layer.digest.prefix(19))")
            return
          } catch {
            lastError = error
          }
        }
      } catch {
        lastError = error
      }
    }
    // Classic cosign simple-signing tag: sha256-<hex>.sig
    do {
      let signatureURL = try registryURL(reference, path: "manifests/sha256-\(hex).sig")
      let (manifestData, _) = try await getManifest(
        url: signatureURL, repo: reference.repository,
        accepted: [
          "application/vnd.oci.image.manifest.v1+json",
          "application/vnd.docker.distribution.manifest.v2+json",
        ], maxBytes: maximumManifestBytes)
      let document = try JSONDecoder().decode(OCIManifestDocument.self, from: manifestData)
      for layer in document.layers ?? [] {
        guard layer.mediaType == "application/vnd.dev.cosign.simplesigning.v1+json",
          let annotations = layer.annotations,
          let signature = annotations["dev.cosignproject.cosign/signature"],
          isValidSHA256Digest(layer.digest)
        else { continue }
        let blobURL = try registryURL(reference, path: "blobs/\(layer.digest)")
        let (payload, _) = try await getData(
          url: blobURL, repo: reference.repository, maxBytes: 4 << 20)
        if verifyDigests, "sha256:" + sha256Hex(payload) != layer.digest {
          throw SigstoreVerificationError.invalidBundle("simple-signing payload digest mismatch")
        }
        let certificatePEM = annotations["dev.sigstore.cosign/certificate"].map {
          Data($0.utf8)
        }
        let legacyBundle = annotations["dev.sigstore.cosign/bundle"]
        attempted = true
        do {
          try SigstoreCosignVerifier.verifyLegacySimpleSigning(
            payload: payload, signatureBase64: signature, certificatePEM: certificatePEM,
            legacyBundleAnnotation: legacyBundle, targetDigest: digest, policy: policy,
            publicKeyPEM: publicKeyPEM)
          log("verified classic cosign signature for \(digest.prefix(19))")
          return
        } catch {
          lastError = error
        }
      }
    } catch let error as BootcOCIError {
      if case .registryHTTP(404, _) = error {
        // No classic signature tag; only fail if no bundle candidate was attempted.
      } else if !attempted {
        lastError = error
      }
    } catch {
      if !attempted { lastError = error }
    }
    if let lastError, attempted { throw lastError }
    throw SigstoreVerificationError.noSignatureFound
  }

  private func discoverBundleReferrers(
    reference: BootcImageReference, digest: String
  ) async -> [OCIManifestDocument.Descriptor] {
    let filter: (OCIManifestDocument.Descriptor) -> Bool = { descriptor in
      descriptor.artifactType?.hasPrefix("application/vnd.dev.sigstore.bundle.") == true
    }
    // Prefer the OCI 1.1 referrers API.
    do {
      let url = try registryURL(reference, path: "referrers/\(digest)")
      let (data, _) = try await requestData(
        url: url, repo: reference.repository,
        accepted: ["application/vnd.oci.image.index.v1+json"], maxBytes: maximumManifestBytes,
        timeout: 30)
      let document = try JSONDecoder().decode(OCIManifestDocument.self, from: data)
      let matches = (document.manifests ?? []).filter(filter)
      if !matches.isEmpty { return matches }
    } catch {
      // Registries without the referrers API use the fallback tag below.
    }
    // OCI 1.1 referrers fallback tag: sha256-<hex> (no suffix).
    let hex = digest.hasPrefix("sha256:") ? String(digest.dropFirst(7)) : digest
    do {
      let url = try registryURL(reference, path: "manifests/sha256-\(hex)")
      let (data, _) = try await getManifest(
        url: url, repo: reference.repository,
        accepted: [
          "application/vnd.oci.image.index.v1+json",
          "application/vnd.oci.image.manifest.v1+json",
        ], maxBytes: maximumManifestBytes)
      let document = try JSONDecoder().decode(OCIManifestDocument.self, from: data)
      return (document.manifests ?? []).filter(filter)
    } catch {
      return []
    }
  }

  private func fetchCosignPublicKey(_ urlString: String) async throws -> Data {
    guard let url = URL(string: urlString), url.scheme == "https",
      let host = url.host?.lowercased(), host == "raw.githubusercontent.com",
      url.port == nil, url.user == nil, url.password == nil, url.query == nil,
      url.fragment == nil, url.path.hasPrefix("/")
    else {
      throw SigstoreVerificationError.publicKeyFetch("invalid pinned public key URL")
    }
    do {
      try validatePublicHost(host)
    } catch {
      throw SigstoreVerificationError.publicKeyFetch("public key host is not public")
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    let (data, response) = try await sendBounded(
      request, maxBytes: 64 << 10, originalHost: host, allowedHosts: [host])
    guard response.statusCode == 200 else {
      throw SigstoreVerificationError.publicKeyFetch(
        "HTTP \(response.statusCode) fetching public key")
    }
    return data
  }

  private func registryURL(_ reference: BootcImageReference, path: String) throws -> URL {
    guard let url = URL(string: "https://\(reference.registry)/v2/\(reference.repository)/\(path)")
    else {
      throw BootcOCIError.invalidReference(reference.canonical)
    }
    return try validateSecureURL(url)
  }

  private func parseChallenge(_ text: String) -> OCIAuthChallenge {
    var values: [String: String] = [:]
    let chars = Array(text)
    var index = 0
    func skipWhitespace() {
      while index < chars.count, chars[index] == " " || chars[index] == "\t" { index += 1 }
    }
    while index < chars.count {
      while index < chars.count, chars[index] == "," || chars[index] == " " || chars[index] == "\t"
      {
        index += 1
      }
      let keyStart = index
      while index < chars.count, chars[index] != "=", chars[index] != "," { index += 1 }
      let key = String(chars[keyStart..<index]).trimmingCharacters(in: .whitespaces).lowercased()
      guard index < chars.count, chars[index] == "=" else {
        if index < chars.count { index += 1 }
        continue
      }
      index += 1
      skipWhitespace()
      var value = ""
      if index < chars.count, chars[index] == "\"" {
        index += 1
        while index < chars.count, chars[index] != "\"" {
          if chars[index] == "\\", index + 1 < chars.count {
            index += 1
            value.append(chars[index])
          } else {
            value.append(chars[index])
          }
          index += 1
        }
        if index < chars.count { index += 1 }
        while index < chars.count, chars[index] != "," { index += 1 }
      } else {
        let valueStart = index
        while index < chars.count, chars[index] != "," { index += 1 }
        value = String(chars[valueStart..<index]).trimmingCharacters(in: .whitespaces)
      }
      if !key.isEmpty, value.count <= 4096 { values[key] = value }
      if index < chars.count, chars[index] == "," { index += 1 }
    }
    return OCIAuthChallenge(
      realm: values["realm"] ?? "", service: values["service"], scope: values["scope"])
  }

  private func authorize(
    _ request: inout URLRequest, response: HTTPURLResponse, repo: String, registryHost: String
  ) async throws {
    guard let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
      header.lowercased().hasPrefix("bearer ")
    else {
      throw BootcOCIError.registryHTTP(response.statusCode, request.url?.absoluteString ?? "")
    }
    let challenge = parseChallenge(String(header.dropFirst(7)))
    let authorization = try await fetchBearerToken(
      challenge: challenge, repo: repo, registryHost: registryHost)
    setToken(authorization, for: registryHost, repo: repo)
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
  }

  private func fetchBearerToken(
    challenge: OCIAuthChallenge, repo: String, registryHost: String
  ) async throws -> String {
    guard !challenge.realm.isEmpty, let url = URL(string: challenge.realm) else {
      throw BootcOCIError.registryHTTP(401, "unsupported auth challenge")
    }
    let validated = try validateSecureURL(url)
    guard let realmHost = validated.host?.lowercased(),
      Self.isAllowedRealmHost(realmHost, registryHost: registryHost)
    else {
      throw BootcOCIError.registryHTTP(401, "auth realm is not related to the registry")
    }
    guard var components = URLComponents(url: validated, resolvingAgainstBaseURL: false) else {
      throw BootcOCIError.registryHTTP(401, "unsupported auth challenge")
    }
    var items = (components.queryItems ?? []).filter {
      $0.name != "service" && $0.name != "scope"
    }
    if let service = challenge.service, service.utf8.count <= 200,
      !service.contains(where: { $0.isNewline || $0.asciiValue.map({ $0 < 0x20 }) == true })
    {
      items.append(URLQueryItem(name: "service", value: service))
    }
    let challengeScope = challenge.scope ?? "repository:\(repo):pull"
    guard challengeScope.utf8.count <= 512,
      !challengeScope.contains(where: { $0.isNewline || $0.asciiValue.map({ $0 < 0x20 }) == true })
    else {
      throw BootcOCIError.registryHTTP(401, "invalid auth scope")
    }
    items.append(URLQueryItem(name: "scope", value: challengeScope))
    components.queryItems = items
    guard let tokenURL = components.url else {
      throw BootcOCIError.registryHTTP(401, "invalid token URL")
    }
    var tokenRequest = URLRequest(url: tokenURL)
    tokenRequest.timeoutInterval = 30
    let (data, http) = try await sendBounded(
      tokenRequest, maxBytes: maximumTokenBytes, originalHost: validated.host,
      allowedHosts: [realmHost])
    guard http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP(http.statusCode, "token")
    }
    let decoded = try JSONDecoder().decode(OCIAuthResponse.self, from: data)
    guard let token = decoded.token ?? decoded.accessToken, !token.isEmpty,
      !token.contains(where: { $0.isNewline || $0.isWhitespace })
    else {
      throw BootcOCIError.registryHTTP(http.statusCode, "token response missing token")
    }
    return "Bearer \(token)"
  }

  private func sendBounded(
    _ request: URLRequest, maxBytes: Int, originalHost: String? = nil,
    allowedHosts: Set<String>? = nil
  ) async throws -> (Data, HTTPURLResponse) {
    guard let url = request.url else { throw BootcOCIError.invalidURL("") }
    let delegate = RegistryRedirectDelegate(
      originalHost: originalHost ?? url.host, allowedHosts: allowedHosts)
    let (bytes, response) = try await session.bytes(for: request, delegate: delegate)
    guard let http = response as? HTTPURLResponse else {
      throw BootcOCIError.registryHTTP(0, url.absoluteString)
    }
    if http.statusCode != 200 { return (Data(), http) }
    let expected = http.expectedContentLength
    if expected > Int64(maxBytes) {
      throw BootcOCIError.invalidLayer("response exceeds \(maxBytes) bytes")
    }
    var data = Data()
    if expected > 0 { data.reserveCapacity(Int(expected)) }
    for try await byte in bytes {
      guard data.count < maxBytes else {
        throw BootcOCIError.invalidLayer("response exceeds \(maxBytes) bytes")
      }
      data.append(byte)
    }
    return (data, http)
  }

  private func getManifest(url: URL, repo: String, accepted: [String], maxBytes: Int)
    async throws -> (Data, String)
  {
    let (data, response) = try await requestData(
      url: url, repo: repo, accepted: accepted, maxBytes: maxBytes, timeout: 30)
    return (data, response.value(forHTTPHeaderField: "Content-Type") ?? "")
  }

  private func getData(url: URL, repo: String, maxBytes: Int) async throws -> (Data, URLResponse) {
    let (data, response) = try await requestData(
      url: url, repo: repo, accepted: nil, maxBytes: maxBytes, timeout: 60)
    return (data, response)
  }

  private func requestData(
    url: URL, repo: String, accepted: [String]?, maxBytes: Int, timeout: TimeInterval
  ) async throws -> (Data, HTTPURLResponse) {
    var request = URLRequest(url: url)
    request.timeoutInterval = timeout
    if let accepted {
      request.setValue(accepted.joined(separator: ", "), forHTTPHeaderField: "Accept")
    }
    let registryHost = url.host ?? ""
    if let token = token(for: registryHost, repo: repo) {
      request.setValue(token, forHTTPHeaderField: "Authorization")
    }
    var (data, http) = try await sendBounded(
      request, maxBytes: maxBytes, originalHost: url.host)
    if http.statusCode == 401 {
      try await authorize(
        &request, response: http, repo: repo, registryHost: registryHost)
      (data, http) = try await sendBounded(
        request, maxBytes: maxBytes, originalHost: url.host)
    }
    guard http.statusCode == 200 else {
      throw BootcOCIError.registryHTTP(http.statusCode, url.absoluteString)
    }
    return (data, http)
  }

  private func download(
    url: URL, repo: String, token: String?, to destination: URL, expectedBytes: UInt64?,
    maxBytes: UInt64
  ) async throws {
    _ = repo
    var request = URLRequest(url: url)
    request.timeoutInterval = 600
    if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
    let fd = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw BootcOCIError.invalidLayer("cannot create layer destination")
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    do {
      let delegate = BoundedDownloadDelegate(
        handle: handle, maxBytes: maxBytes, expectedBytes: expectedBytes,
        originalHost: url.host)
      let tempSession = URLSession(
        configuration: session.configuration, delegate: delegate, delegateQueue: nil)
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation {
          (continuation: CheckedContinuation<Void, Error>) in
          delegate.attach(continuation: continuation, session: tempSession)
          delegate.start(request: request)
        }
      } onCancel: {
        delegate.cancel()
      }
      try handle.close()
    } catch {
      try? handle.close()
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  private static func fileSize(_ url: URL) throws -> UInt64 {
    let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true, let size = values.fileSize, size > 0 else {
      throw BootcOCIError.invalidLayer("empty downloaded file")
    }
    return UInt64(size)
  }

  private static func magicBytes(_ url: URL) throws -> [UInt8] {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    return Array((try handle.read(upToCount: 8)) ?? Data())
  }

  static func decompressGzip(
    _ input: URL, to output: URL, maxBytes: UInt64, budget: ByteBudget? = nil
  ) throws -> URL {
    try? FileManager.default.removeItem(at: output)
    let candidates = ["/usr/bin/gzip", "/bin/gzip"]
    guard let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else {
      throw BootcOCIError.unsupportedCompression("gzip executable")
    }
    let outputFD = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard outputFD >= 0 else {
      throw BootcOCIError.invalidLayer("cannot create decompressed layer")
    }
    let outputHandle = FileHandle(fileDescriptor: outputFD, closeOnDealloc: false)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-dc"]
    process.standardInput = try FileHandle(forReadingFrom: input)
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      var total: UInt64 = 0
      while true {
        let chunk = pipe.fileHandleForReading.readData(ofLength: 1 << 20)
        if chunk.isEmpty { break }
        total += UInt64(chunk.count)
        guard total <= maxBytes else {
          process.terminate()
          throw BootcOCIError.invalidLayer("decompressed layer exceeds limit")
        }
        if let budget { try budget.consume(UInt64(chunk.count)) }
        try outputHandle.write(contentsOf: chunk)
      }
      try outputHandle.close()
      process.waitUntilExit()
      guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw BootcOCIError.invalidLayer("gzip decompression failed")
      }
      return output
    } catch {
      try? outputHandle.close()
      if process.isRunning { process.terminate() }
      try? FileManager.default.removeItem(at: output)
      throw error
    }
  }

  static func decompressZstd(
    _ input: URL, to output: URL, maxBytes: UInt64, budget: ByteBudget? = nil
  ) throws -> URL {
    try? FileManager.default.removeItem(at: output)
    let outputFD = open(output.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard outputFD >= 0 else {
      throw BootcOCIError.invalidLayer("cannot create decompressed layer")
    }
    let outputHandle = FileHandle(fileDescriptor: outputFD, closeOnDealloc: false)
    do {
      let decoder = try ZstdStreamDecoder()
      let inputHandle = try FileHandle(forReadingFrom: input)
      defer {
        try? inputHandle.close()
        try? outputHandle.close()
      }
      try decoder.decodeStream(
        input: inputHandle, output: outputHandle, maxBytes: maxBytes, budget: budget)
      return output
    } catch let error as BootcOCIError {
      try? outputHandle.close()
      try? FileManager.default.removeItem(at: output)
      throw error
    } catch {
      try? outputHandle.close()
      try? FileManager.default.removeItem(at: output)
      throw BootcOCIError.unsupportedCompression("zstd (\(error))")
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
    // Only load system libraries from root-owned absolute paths. Never use a
    // relative soname (CWD / DYLD_* / LD_LIBRARY_PATH) or user-writable
    // Homebrew prefixes under sudo/root.
    #if os(macOS)
      let candidates = ["/usr/lib/libzstd.1.dylib", "/usr/lib/libzstd.dylib"]
    #else
      let candidates = [
        "/usr/lib/aarch64-linux-gnu/libzstd.so.1", "/usr/lib/x86_64-linux-gnu/libzstd.so.1",
        "/usr/lib/libzstd.so.1", "/lib/aarch64-linux-gnu/libzstd.so.1",
        "/lib/x86_64-linux-gnu/libzstd.so.1",
      ]
    #endif
    var handle: UnsafeMutableRawPointer?
    for candidate in candidates
    where candidate.hasPrefix("/usr/lib/") || candidate.hasPrefix("/lib/") {
      handle = dlopen(candidate, RTLD_NOW | RTLD_LOCAL)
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

  func decodeStream(
    input: FileHandle, output: FileHandle, maxBytes: UInt64, budget: ByteBudget? = nil
  ) throws {
    let inBuffer = [UInt8](repeating: 0, count: 1 << 16)
    let outBuffer = [UInt8](repeating: 0, count: 1 << 17)
    var frameDone = false
    let outCapacity = outBuffer.count
    var sawData = false
    var totalWritten: UInt64 = 0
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
          if !outputData.isEmpty {
            totalWritten += UInt64(outputData.count)
            guard totalWritten <= maxBytes else {
              throw BootcOCIError.invalidLayer("decompressed layer exceeds limit")
            }
            if let budget { try budget.consume(UInt64(outputData.count)) }
            try output.write(contentsOf: outputData)
          }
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
    if bytes.allSatisfy({ $0 == 0 }) {
      throw BootcOCIError.invalidLayer("empty tar header")
    }
    func numeric(_ start: Int, _ length: Int) throws -> UInt64 {
      let first = bytes[start]
      if first & 0x80 != 0 {
        // GNU base-256 numeric field. Negative values are invalid for sizes,
        // ids, modes and timestamps.
        // High bit marks base-256; bit 0x40 is the sign bit, so 0xC0...0xFF
        // are negative values.
        guard first & 0x40 == 0 else {
          throw BootcOCIError.invalidLayer("negative tar numeric field")
        }
        var value = UInt64(first & 0x7F)
        for index in 1..<length {
          guard value <= (UInt64.max >> 8) else {
            throw BootcOCIError.invalidLayer("tar numeric field overflow")
          }
          value = (value << 8) | UInt64(bytes[start + index])
        }
        return value
      }
      var value: UInt64 = 0
      var sawDigit = false
      var finished = false
      for index in 0..<length {
        let byte = bytes[start + index]
        if byte == 0 || byte == 32 {
          if sawDigit { finished = true }
          continue
        }
        if finished {
          throw BootcOCIError.invalidLayer("malformed tar octal field")
        }
        guard byte >= 48, byte <= 55 else {
          throw BootcOCIError.invalidLayer("malformed tar numeric field")
        }
        sawDigit = true
        guard value <= (UInt64.max >> 3) else {
          throw BootcOCIError.invalidLayer("tar numeric field overflow")
        }
        value = (value << 3) | UInt64(byte - 48)
      }
      return value
    }
    func numeric32(_ start: Int, _ length: Int) throws -> UInt32 {
      let value = try numeric(start, length)
      guard value <= UInt64(UInt32.max) else {
        throw BootcOCIError.invalidLayer("tar numeric field exceeds UInt32")
      }
      return UInt32(value)
    }
    func string(_ start: Int, _ length: Int) -> String {
      let raw = bytes[start..<(start + length)].prefix { $0 != 0 }
      return String(decoding: raw, as: UTF8.self)
    }
    let storedChecksum = try numeric(148, 8)
    var unsignedSum = 0
    var signedSum = 0
    for (index, byte) in bytes.enumerated() {
      let value = (index >= 148 && index < 156) ? 32 : Int(byte)
      unsignedSum += (index >= 148 && index < 156) ? 32 : Int(byte)
      signedSum += (index >= 148 && index < 156) ? 32 : Int(Int8(bitPattern: UInt8(value)))
    }
    let matchesUnsigned = storedChecksum == UInt64(unsignedSum)
    let matchesSigned = signedSum >= 0 && storedChecksum == UInt64(signedSum)
    guard matchesUnsigned || matchesSigned else {
      throw BootcOCIError.invalidLayer("tar header checksum mismatch")
    }
    let namePart = string(0, 100)
    let magic = Array(bytes[257..<263])
    let isUSTAR = magic == Array("ustar\0".utf8)
    let prefix = isUSTAR ? string(345, 155) : ""
    name = prefix.isEmpty ? namePart : prefix + "/" + namePart
    mode = try numeric32(100, 8)
    uid = try numeric32(108, 8)
    gid = try numeric32(116, 8)
    size = try numeric(124, 12)
    let mtimeValue = try numeric(136, 12)
    guard mtimeValue <= UInt64(UInt32.max) else {
      throw BootcOCIError.invalidLayer("tar mtime exceeds UInt32")
    }
    mtime = UInt32(mtimeValue)
    typeflag = bytes[156]
    linkname = string(157, 100)
    let major = try numeric(329, 8)
    let minor = try numeric(337, 8)
    guard major <= 0xFFFF, minor <= 0xFFFF else {
      throw BootcOCIError.invalidLayer("tar device number out of range")
    }
    devMajor = Int(major)
    devMinor = Int(minor)
  }
}

private let maximumTarMetadataBytes: UInt64 = 1 << 20
private let maximumTarEntryBytes: UInt64 = 32 << 30
private let maximumTarPathBytes = 4096

private func parsePax(_ data: Data) throws -> [String: Data] {
  var result: [String: Data] = [:]
  let bytes = Array(data)
  var index = 0
  while index < bytes.count {
    var length = 0
    var cursor = index
    while cursor < bytes.count, bytes[cursor] >= 48, bytes[cursor] <= 57 {
      guard length <= (Int.max - 9) / 10 else {
        throw BootcOCIError.invalidLayer("PAX record length overflow")
      }
      length = length * 10 + Int(bytes[cursor] - 48)
      cursor += 1
    }
    guard length > 0, cursor < bytes.count, bytes[cursor] == 32,
      index <= bytes.count - length
    else {
      throw BootcOCIError.invalidLayer("malformed PAX record")
    }
    let recordEnd = index + length
    let contentStart = cursor + 1
    let contentEnd =
      recordEnd > contentStart && bytes[recordEnd - 1] == 10 ? recordEnd - 1 : recordEnd
    guard contentStart < contentEnd,
      let equals = bytes[contentStart..<contentEnd].firstIndex(of: 61),
      equals > contentStart
    else {
      throw BootcOCIError.invalidLayer("malformed PAX key/value")
    }
    let keyBytes = bytes[contentStart..<equals]
    guard keyBytes.count <= 256, !keyBytes.contains(0),
      let key = String(bytes: keyBytes, encoding: .utf8)
    else {
      throw BootcOCIError.invalidLayer("invalid PAX key")
    }
    var value = Data(bytes[(equals + 1)..<contentEnd])
    if key.hasPrefix("LIBARCHIVE.xattr.") {
      let encodedName = String(key.dropFirst("LIBARCHIVE.xattr.".count))
      if let decodedName = Data(base64Encoded: encodedName).flatMap({
        String(data: $0, encoding: .utf8)
      }) {
        guard result.count < 4096 else {
          throw BootcOCIError.invalidLayer("too many PAX records")
        }
        if let decodedValue = Data(base64Encoded: value) { value = decodedValue }
        result["SCHILY.xattr." + decodedName] = value
        index = recordEnd
        continue
      }
    }
    guard result.count < 4096 else {
      throw BootcOCIError.invalidLayer("too many PAX records")
    }
    result[key] = value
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
    var entryCount = 0
    var nodeCount = 0
    while true {
      guard let headerData = try handle.read(upToCount: 512), !headerData.isEmpty else { break }
      if headerData.count < 512 {
        throw BootcOCIError.invalidLayer("truncated tar header")
      }
      if headerData.allSatisfy({ $0 == 0 }) { break }
      entryCount += 1
      guard entryCount <= 2_000_000 else {
        throw BootcOCIError.invalidLayer("tar archive has too many entries")
      }
      let header = try TarHeader(headerData)
      let dataOffset = handle.offsetInFile
      let headerPadded = try padded(header.size)
      guard dataOffset <= UInt64.max - headerPadded else {
        throw BootcOCIError.invalidLayer("tar offset overflow")
      }
      switch header.typeflag {
      case UInt8(ascii: "x"):
        guard header.size <= maximumTarMetadataBytes else {
          throw BootcOCIError.invalidLayer("PAX header too large")
        }
        let body = try readExactly(handle, count: Int(header.size))
        let parsed = try parsePax(body)
        let totalBytes =
          pendingPax.values.reduce(0) { $0 + $1.count }
          + parsed.values.reduce(0) { $0 + $1.count }
        guard pendingPax.count + parsed.count <= 4096, totalBytes <= 4 << 20 else {
          throw BootcOCIError.invalidLayer("PAX metadata exceeds limits")
        }
        for (k, v) in parsed { pendingPax[k] = v }
        try handle.seek(toOffset: dataOffset + headerPadded)
        continue
      case UInt8(ascii: "g"):
        guard header.size <= maximumTarMetadataBytes else {
          throw BootcOCIError.invalidLayer("global PAX header too large")
        }
        try handle.seek(toOffset: dataOffset + headerPadded)
        continue
      case UInt8(ascii: "L"):
        guard header.size <= maximumTarMetadataBytes else {
          throw BootcOCIError.invalidLayer("GNU long name too large")
        }
        let body = try readExactly(handle, count: Int(header.size))
        pendingLongName = Data(body.prefix { $0 != 0 })
        try handle.seek(toOffset: dataOffset + headerPadded)
        continue
      case UInt8(ascii: "K"):
        guard header.size <= maximumTarMetadataBytes else {
          throw BootcOCIError.invalidLayer("GNU long link too large")
        }
        let body = try readExactly(handle, count: Int(header.size))
        pendingLongLink = Data(body.prefix { $0 != 0 })
        try handle.seek(toOffset: dataOffset + headerPadded)
        continue
      default:
        break
      }
      var size = header.size
      if let rawSize = pendingPax["size"] {
        guard let paxSize = String(data: rawSize, encoding: .utf8),
          let parsed = UInt64(paxSize)
        else {
          throw BootcOCIError.invalidLayer("invalid PAX size")
        }
        size = parsed
      }
      guard size <= maximumTarEntryBytes else {
        throw BootcOCIError.invalidLayer("tar entry exceeds size limit")
      }
      let entryPadded = try padded(size)
      guard dataOffset <= UInt64.max - entryPadded else {
        throw BootcOCIError.invalidLayer("tar entry offset overflow")
      }
      var pathData: Data
      if let paxPath = pendingPax["path"] {
        pathData = paxPath
      } else if let longName = pendingLongName {
        pathData = longName
      } else {
        pathData = Data(header.name.utf8)
      }
      var linkData: Data
      if let paxLink = pendingPax["linkpath"] {
        linkData = paxLink
      } else if let longLink = pendingLongLink {
        linkData = longLink
      } else {
        linkData = Data(header.linkname.utf8)
      }
      let pax = pendingPax
      pendingPax.removeAll()
      pendingLongName = nil
      pendingLongLink = nil

      var uid = header.uid
      if let rawUID = pax["uid"] {
        guard let text = String(data: rawUID, encoding: .utf8), let value = UInt32(text) else {
          throw BootcOCIError.invalidLayer("invalid PAX uid")
        }
        uid = value
      }
      var gid = header.gid
      if let rawGID = pax["gid"] {
        guard let text = String(data: rawGID, encoding: .utf8), let value = UInt32(text) else {
          throw BootcOCIError.invalidLayer("invalid PAX gid")
        }
        gid = value
      }
      var mtime = header.mtime
      if let rawMTime = pax["mtime"] {
        guard let text = String(data: rawMTime, encoding: .utf8),
          let value = Double(text), value.isFinite, value >= 0, value <= Double(UInt32.max)
        else {
          throw BootcOCIError.invalidLayer("invalid PAX mtime")
        }
        mtime = UInt32(value)
      }
      var xattrs: [String: Data] = [:]
      var xattrBytes = 0
      for (key, value) in pax where key.hasPrefix("SCHILY.xattr.") {
        let name = String(key.dropFirst("SCHILY.xattr.".count))
        guard !name.isEmpty, !name.utf8.contains(0), value.count <= 65_536,
          xattrs.count < 64, xattrBytes + value.count <= 1 << 20
        else {
          throw BootcOCIError.invalidLayer("invalid xattr")
        }
        xattrBytes += value.count
        xattrs[name] = value
      }

      let components = try normalizePath(pathData)
      if components.isEmpty {
        try handle.seek(toOffset: dataOffset + entryPadded)
        continue
      }
      let name = components.last!
      let parentComponents = Array(components.dropLast())
      if name == ".wh..wh..opq" {
        let parent = try ensureDirectory(parentComponents)
        parent.children.removeAll()
        parent.childOrder.removeAll()
        try handle.seek(toOffset: dataOffset + entryPadded)
        continue
      }
      if name.hasPrefix(".wh.") {
        if !name.hasPrefix(".wh..wh.") {
          let parent = try ensureDirectory(parentComponents)
          parent.removeChild(String(name.dropFirst(4)))
        }
        try handle.seek(toOffset: dataOffset + entryPadded)
        continue
      }
      let parent = try ensureDirectory(parentComponents)
      var mode = header.mode & 0o7777
      if uid != 0 {
        // Untrusted non-root entries must not retain setuid/setgid bits.
        mode &= 0o1777
      }
      switch header.typeflag {
      case 0, UInt8(ascii: "0"), UInt8(ascii: "7"):
        nodeCount += 1
        guard nodeCount <= 2_000_000 else {
          throw BootcOCIError.invalidLayer("tar archive creates too many nodes")
        }
        let node = Ext4Node(
          kind: .regular, permissions: UInt16(mode), uid: uid, gid: gid, mtime: mtime,
          xattrs: xattrs)
        node.source = Ext4FileSource(url: blobURL, offset: blobOffset, length: size)
        try streamToBlob(handle, count: size)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + entryPadded)
      case UInt8(ascii: "1"):
        let target = try normalizePath(linkData)
        if let existing = lookup(target) {
          guard existing.kind != .directory else {
            throw BootcOCIError.invalidLayer("hard link target is a directory")
          }
          parent.setChild(name, existing)
        } else {
          guard pendingHardlinks.count < 100_000 else {
            throw BootcOCIError.invalidLayer("too many pending hard links")
          }
          pendingHardlinks.append((parent, name, target))
        }
        try handle.seek(toOffset: dataOffset + entryPadded)
      case UInt8(ascii: "2"):
        nodeCount += 1
        guard nodeCount <= 2_000_000 else {
          throw BootcOCIError.invalidLayer("tar archive creates too many nodes")
        }
        guard let target = String(data: linkData, encoding: .utf8), !target.utf8.contains(0),
          target.utf8.count <= maximumTarPathBytes
        else {
          throw BootcOCIError.invalidLayer("invalid symlink target")
        }
        let node = Ext4Node(
          kind: .symlink, permissions: UInt16(mode), uid: uid, gid: gid, mtime: mtime,
          xattrs: xattrs, symlinkTarget: target)
        parent.setChild(name, node)
        try handle.seek(toOffset: dataOffset + entryPadded)
      case UInt8(ascii: "3"), UInt8(ascii: "4"), UInt8(ascii: "6"), UInt8(ascii: "7"):
        // Device nodes, FIFOs and sockets from untrusted layers are not created.
        try handle.seek(toOffset: dataOffset + entryPadded)
      case UInt8(ascii: "5"):
        if let existing = parent.children[name] {
          guard existing.kind == .directory else {
            throw BootcOCIError.invalidLayer(
              "directory entry '\(components.joined(separator: "/"))' would replace a non-directory"
            )
          }
          existing.permissions = UInt16(mode)
          existing.uid = uid
          existing.gid = gid
          existing.mtime = mtime
          existing.xattrs = xattrs
        } else {
          nodeCount += 1
          guard nodeCount <= 2_000_000 else {
            throw BootcOCIError.invalidLayer("tar archive creates too many nodes")
          }
          let node = Ext4Node(
            kind: .directory, permissions: UInt16(mode), uid: uid, gid: gid, mtime: mtime,
            xattrs: xattrs)
          parent.setChild(name, node)
        }
        try handle.seek(toOffset: dataOffset + entryPadded)
      default:
        try handle.seek(toOffset: dataOffset + entryPadded)
      }
    }
    for pending in pendingHardlinks {
      if let node = lookup(pending.target), node.kind != .directory {
        pending.parent.setChild(pending.name, node)
      } else if lookup(pending.target)?.kind == .directory {
        throw BootcOCIError.invalidLayer("hard link target is a directory")
      } else {
        throw BootcOCIError.invalidLayer(
          "hardlink target missing \(pending.target.joined(separator: "/"))")
      }
    }
    try blobHandle.seek(toOffset: blobOffset)
  }

  private func padded(_ size: UInt64) throws -> UInt64 {
    let (sum, overflow) = size.addingReportingOverflow(511)
    guard !overflow else { throw BootcOCIError.invalidLayer("tar size overflow") }
    let result = sum & ~UInt64(511)
    guard result >= size else { throw BootcOCIError.invalidLayer("tar size overflow") }
    return result
  }

  private func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
    guard count >= 0, count <= 1 << 20 else {
      throw BootcOCIError.invalidLayer("tar metadata entry too large")
    }
    var result = Data()
    result.reserveCapacity(count)
    while result.count < count {
      let chunk = try handle.read(upToCount: count - result.count) ?? Data()
      if chunk.isEmpty { throw BootcOCIError.invalidLayer("unexpected end of tar entry") }
      result.append(chunk)
    }
    return result
  }

  private func streamToBlob(_ handle: FileHandle, count: UInt64) throws {
    var remaining = count
    guard blobOffset <= maximumTotalLayerBytes - count else {
      throw BootcOCIError.invalidLayer("rootfs content exceeds size limit")
    }
    while remaining > 0 {
      let chunk = try handle.read(upToCount: Int(min(remaining, UInt64(1 << 20)))) ?? Data()
      if chunk.isEmpty { throw BootcOCIError.invalidLayer("unexpected end of file data") }
      try blobHandle.write(contentsOf: chunk)
      blobOffset += UInt64(chunk.count)
      remaining -= UInt64(chunk.count)
    }
  }

  private func normalizePath(_ data: Data) throws -> [String] {
    guard data.count <= maximumTarPathBytes,
      let raw = String(data: data, encoding: .utf8), !raw.utf8.contains(0)
    else {
      throw BootcOCIError.invalidLayer("invalid path in tar archive")
    }
    var components: [String] = []
    for part in raw.split(separator: "/", omittingEmptySubsequences: true) {
      if part == "." { continue }
      if part == ".." { throw BootcOCIError.invalidLayer("path escapes root: \(raw)") }
      if part.utf8.count > 255 { throw BootcOCIError.invalidLayer("name too long: \(raw)") }
      guard components.count < 128 else {
        throw BootcOCIError.invalidLayer("path has too many components: \(raw)")
      }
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
    var queue = components
    var index = 0
    var symlinksFollowed = 0
    while index < queue.count {
      let name = queue[index]
      if name.isEmpty || name == "." {
        index += 1
        continue
      }
      if name == ".." { throw BootcOCIError.invalidLayer("path escapes root") }
      if let existing = node.children[name] {
        if existing.kind == .directory {
          node = existing
          index += 1
          continue
        }
        if existing.kind == .symlink {
          guard let target = existing.symlinkTarget else {
            throw BootcOCIError.invalidLayer(
              "symlink without target at \(components.joined(separator: "/"))")
          }
          symlinksFollowed += 1
          guard symlinksFollowed <= 40 else {
            throw BootcOCIError.invalidLayer("too many symlinks while resolving layer path")
          }
          var targetComponents: [String] = []
          for part in target.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." {
              throw BootcOCIError.invalidLayer("symlink target escapes root: \(target)")
            }
            guard part.utf8.count <= 255 else {
              throw BootcOCIError.invalidLayer("symlink target component too long")
            }
            targetComponents.append(String(part))
          }
          let remaining = Array(queue[(index + 1)...])
          if target.hasPrefix("/") { node = root }
          queue = targetComponents + remaining
          guard queue.count <= 512 else {
            throw BootcOCIError.invalidLayer("symlink expansion creates too many path components")
          }
          index = 0
          continue
        }
        throw BootcOCIError.invalidLayer(
          "path component '\(name)' is not a directory while extracting layer")
      }
      let created = Ext4Node(kind: .directory, permissions: 0o755, uid: 0, gid: 0, mtime: 0)
      node.setChild(name, created)
      node = created
      index += 1
    }
    return node
  }
}
