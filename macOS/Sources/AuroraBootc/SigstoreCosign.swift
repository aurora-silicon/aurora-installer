import CryptoKit
import Foundation

/// Expected publisher identity for a cosign-signed image.
public struct SigstoreCosignPolicy: Sendable, Equatable {
  public enum Kind: Sendable, Equatable {
    case keyless(issuer: String, identityRegexp: String)
    case publicKey(url: String)
  }

  public let kind: Kind

  public init(kind: Kind) {
    self.kind = kind
  }

  public static func from(plan: BootcInstallPlan) -> SigstoreCosignPolicy? {
    if let issuer = plan.cosignIssuer, let identity = plan.cosignIdentityRegexp {
      return SigstoreCosignPolicy(
        kind: .keyless(issuer: issuer, identityRegexp: identity))
    }
    if let key = plan.cosignPublicKey {
      return SigstoreCosignPolicy(kind: .publicKey(url: key))
    }
    return nil
  }
}

struct SigstoreTrustedRoot: Sendable {
  struct Tlog: Sendable {
    let baseURL: String?
    let keyIDBase64: String
    let publicKey: SigstorePublicKey
    let keyDetails: String
    let hash: SigstoreHash?
    let validStart: Date?
    let validEnd: Date?

    func isValid(at date: Date) -> Bool {
      if let validStart, date < validStart { return false }
      if let validEnd, date > validEnd { return false }
      return true
    }

    func verify(signature: Data, message: Data) -> Bool {
      publicKey.verify(signature: signature, message: message, hash: hash)
    }
  }

  struct CertificateAuthority: Sendable {
    let certificates: [SigstoreCertificate]
    let validStart: Date?
    let validEnd: Date?

    func isValid(at date: Date) -> Bool {
      if let validStart, date < validStart { return false }
      if let validEnd, date > validEnd { return false }
      return true
    }
  }

  let tlogs: [Tlog]
  let certificateAuthorities: [CertificateAuthority]

  static func load() throws -> SigstoreTrustedRoot {
    let data = Data(SigstoreTrustedRootData.json.utf8)
    let document: TrustedRootDocument
    do {
      document = try JSONDecoder().decode(TrustedRootDocument.self, from: data)
    } catch {
      throw SigstoreVerificationError.transparencyLog("embedded trusted root is invalid: \(error)")
    }
    let tlogs = try (document.tlogs ?? []).map { entry -> Tlog in
      guard let rawBytes = entry.publicKey.rawBytes,
        let spki = Data(base64Encoded: rawBytes)
      else {
        throw SigstoreVerificationError.transparencyLog("trusted log key missing public key")
      }
      let key = try SigstorePublicKey.parseSPKI(spki)
      return Tlog(
        baseURL: entry.baseUrl,
        keyIDBase64: entry.logId.keyId,
        publicKey: key,
        keyDetails: entry.publicKey.keyDetails ?? "",
        hash: hashAlgorithm(entry.publicKey.keyDetails),
        validStart: parseDate(entry.publicKey.validFor?.start),
        validEnd: parseDate(entry.publicKey.validFor?.end))
    }
    guard !tlogs.isEmpty else {
      throw SigstoreVerificationError.transparencyLog("trusted root has no transparency logs")
    }
    let cas = try (document.certificateAuthorities ?? []).map { authority -> CertificateAuthority in
      var certificates: [SigstoreCertificate] = []
      for cert in authority.certChain.certificates {
        guard let raw = cert.rawBytes, let der = Data(base64Encoded: raw) else {
          throw SigstoreVerificationError.certificateChain("trusted CA certificate is invalid")
        }
        certificates.append(try SigstoreCertificate(der: der))
      }
      return CertificateAuthority(
        certificates: certificates,
        validStart: parseDate(authority.validFor?.start),
        validEnd: parseDate(authority.validFor?.end))
    }
    guard !cas.isEmpty else {
      throw SigstoreVerificationError.certificateChain(
        "trusted root has no certificate authorities")
    }
    return SigstoreTrustedRoot(tlogs: tlogs, certificateAuthorities: cas)
  }

  private static func hashAlgorithm(_ details: String?) -> SigstoreHash? {
    switch details ?? "" {
    case "PKIX_ECDSA_P256_SHA_256": return .sha256
    case "PKIX_ECDSA_P384_SHA_384": return .sha384
    case "PKIX_ECDSA_P521_SHA_512": return .sha512
    case "PKIX_ED25519": return nil
    default: return nil
    }
  }

  private static func parseDate(_ value: String?) -> Date? {
    guard let value, !value.isEmpty else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }

  private struct TrustedRootDocument: Decodable {
    let tlogs: [TlogDocument]?
    let certificateAuthorities: [AuthorityDocument]?
  }

  private struct TlogDocument: Decodable {
    let baseUrl: String?
    let publicKey: KeyDocument
    let logId: LogIDDocument
  }

  private struct AuthorityDocument: Decodable {
    let certChain: CertChainDocument
    let validFor: ValidityDocument?
  }

  private struct CertChainDocument: Decodable {
    let certificates: [RawBytesDocument]
  }

  private struct RawBytesDocument: Decodable {
    let rawBytes: String?
  }

  private struct KeyDocument: Decodable {
    let rawBytes: String?
    let keyDetails: String?
    let validFor: ValidityDocument?
  }

  private struct ValidityDocument: Decodable {
    let start: String?
    let end: String?
  }

  private struct LogIDDocument: Decodable {
    let keyId: String
  }
}

private struct SigstoreFlexibleInt: Decodable {
  let value: Int64

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) {
      guard let parsed = Int64(text) else {
        throw SigstoreVerificationError.invalidBundle("invalid integer value '\(text)'")
      }
      value = parsed
      return
    }
    if let parsed = try? container.decode(Int64.self) {
      value = parsed
      return
    }
    throw SigstoreVerificationError.invalidBundle("invalid integer value")
  }
}

private struct SigstoreBundleDocument: Decodable {
  let mediaType: String?
  let verificationMaterial: SigstoreVerificationMaterial?
  let dsseEnvelope: SigstoreDSSEEnvelope?
}

private struct SigstoreVerificationMaterial: Decodable {
  let certificate: SigstoreCertificateMaterial?
  let publicKey: SigstorePublicKeyMaterial?
  let tlogEntries: [SigstoreTlogEntry]?
}

private struct SigstoreCertificateMaterial: Decodable {
  let rawBytes: String?
}

private struct SigstorePublicKeyMaterial: Decodable {
  let rawBytes: String?
  let hint: String?
}

private struct SigstoreDSSEEnvelope: Decodable {
  let payload: String
  let payloadType: String
  let signatures: [SigstoreDSSESignature]
}

private struct SigstoreDSSESignature: Decodable {
  let sig: String
  let keyid: String?
}

private struct SigstoreTlogEntry: Decodable {
  let logIndex: SigstoreFlexibleInt?
  let logId: SigstoreLogID
  let kindVersion: SigstoreKindVersion?
  let integratedTime: SigstoreFlexibleInt?
  let inclusionPromise: SigstoreInclusionPromise?
  let inclusionProof: SigstoreInclusionProof?
  let canonicalizedBody: String
}

private struct SigstoreLogID: Decodable {
  let keyId: String
}

private struct SigstoreKindVersion: Decodable {
  let kind: String?
  let version: String?
}

private struct SigstoreInclusionPromise: Decodable {
  let signedEntryTimestamp: String?
}

private struct SigstoreInclusionProof: Decodable {
  let logIndex: SigstoreFlexibleInt?
  let rootHash: String?
  let treeSize: SigstoreFlexibleInt?
  let hashes: [String]?
  let checkpoint: SigstoreCheckpoint?
}

private struct SigstoreCheckpoint: Decodable {
  let envelope: String?
}

private struct SigstoreLegacyBundle: Decodable {
  let signedEntryTimestamp: String?
  let payload: SigstoreLegacyPayload?

  enum CodingKeys: String, CodingKey {
    case signedEntryTimestamp = "SignedEntryTimestamp"
    case payload = "Payload"
  }
}

private struct SigstoreLegacyPayload: Decodable {
  let body: String
  let integratedTime: SigstoreFlexibleInt
  let logIndex: SigstoreFlexibleInt
  let logID: String
}

enum SigstoreCosignVerifier {
  static func verifyBundle(
    data: Data,
    targetDigest: String,
    policy: SigstoreCosignPolicy,
    publicKeyPEM: Data? = nil
  ) throws {
    let bundle: SigstoreBundleDocument
    do {
      bundle = try JSONDecoder().decode(SigstoreBundleDocument.self, from: data)
    } catch {
      throw SigstoreVerificationError.invalidBundle("cannot decode bundle JSON")
    }
    if let mediaType = bundle.mediaType,
      !mediaType.hasPrefix("application/vnd.dev.sigstore.bundle.")
    {
      throw SigstoreVerificationError.invalidBundle("unexpected media type \(mediaType)")
    }
    guard let envelope = bundle.dsseEnvelope else {
      throw SigstoreVerificationError.invalidBundle("bundle has no DSSE envelope")
    }
    guard let payload = Data(base64Encoded: envelope.payload) else {
      throw SigstoreVerificationError.invalidBundle("DSSE payload is not base64")
    }
    try verifyStatement(payload: payload, targetDigest: targetDigest)
    let pae = dssePAE(payloadType: envelope.payloadType, payload: payload)

    let trustedRoot = try SigstoreTrustedRoot.load()
    var certificate: SigstoreCertificate?
    var verificationKey: SigstorePublicKey
    var expectedVerifier: Data
    switch policy.kind {
    case .keyless(let issuer, let identityRegexp):
      guard let rawCertificate = bundle.verificationMaterial?.certificate?.rawBytes,
        let der = Data(base64Encoded: rawCertificate),
        let parsedCertificate = try? SigstoreCertificate(der: der)
      else {
        throw SigstoreVerificationError.invalidBundle("keyless bundle has no certificate")
      }
      guard parsedCertificate.fulcioIssuer == issuer else {
        throw SigstoreVerificationError.certificateIdentity(
          "Fulcio issuer '\(parsedCertificate.fulcioIssuer ?? "missing")' does not match '\(issuer)'"
        )
      }
      guard parsedCertificate.sanURIs.contains(where: { regexMatches(identityRegexp, $0) }) else {
        throw SigstoreVerificationError.certificateIdentity(
          "certificate SAN does not match expected identity")
      }
      certificate = parsedCertificate
      verificationKey = parsedCertificate.publicKey
      expectedVerifier = parsedCertificate.raw
    case .publicKey:
      guard let pem = publicKeyPEM else {
        throw SigstoreVerificationError.publicKeyFetch("public key was not provided")
      }
      let parsed = try sigstoreParsePublicKeyPEM(pem)
      if let bundleKey = bundle.verificationMaterial?.publicKey?.rawBytes,
        let bundleKeyDER = Data(base64Encoded: bundleKey)
      {
        if let bundleKey = try? SigstorePublicKey.parseSPKI(bundleKeyDER) {
          guard try samePublicKey(bundleKey, parsed.key) else {
            throw SigstoreVerificationError.invalidPublicKey(
              "bundle public key does not match pinned cosign key")
          }
        }
      }
      verificationKey = parsed.key
      expectedVerifier = parsed.spki
    }

    var validSignatures: [Data] = []
    for signature in envelope.signatures {
      guard let signatureData = Data(base64Encoded: signature.sig) else { continue }
      if verificationKey.verifyDefault(signature: signatureData, message: pae) {
        validSignatures.append(signatureData)
      }
    }
    guard !validSignatures.isEmpty else {
      throw SigstoreVerificationError.signatureInvalid
    }

    guard let entries = bundle.verificationMaterial?.tlogEntries, !entries.isEmpty else {
      throw SigstoreVerificationError.transparencyLog("bundle has no transparency log entries")
    }
    var verifiedTime: Date?
    var lastError: Error?
    for entry in entries {
      do {
        let time = try verifyTlogEntry(
          entry,
          payload: payload,
          validSignatures: validSignatures,
          expectedVerifier: expectedVerifier,
          verifierIsCertificate: certificate != nil,
          trustedRoot: trustedRoot)
        verifiedTime = time
        break
      } catch {
        lastError = error
      }
    }
    guard let integratedTime = verifiedTime else {
      throw lastError ?? SigstoreVerificationError.transparencyLog("no valid log entry")
    }
    if let certificate {
      guard integratedTime >= certificate.notBefore, integratedTime <= certificate.notAfter else {
        throw SigstoreVerificationError.certificateChain(
          "Rekor integrated time is outside certificate validity")
      }
      try verifyCertificateChain(certificate, at: integratedTime, trustedRoot: trustedRoot)
    }
  }

  static func verifyLegacySimpleSigning(
    payload: Data,
    signatureBase64: String,
    certificatePEM: Data?,
    legacyBundleAnnotation: String?,
    targetDigest: String,
    policy: SigstoreCosignPolicy,
    publicKeyPEM: Data?
  ) throws {
    guard let payloadObject = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
      let critical = payloadObject["critical"] as? [String: Any],
      let image = critical["image"] as? [String: Any],
      let digest = image["docker-manifest-digest"] as? String,
      digest.lowercased() == targetDigest.lowercased()
    else {
      throw SigstoreVerificationError.invalidBundle(
        "simple-signing payload does not bind the target digest")
    }
    if let type = critical["type"] as? String,
      type != "cosign container image signature"
    {
      throw SigstoreVerificationError.invalidBundle("unexpected simple-signing payload type")
    }
    guard let signature = Data(base64Encoded: signatureBase64) else {
      throw SigstoreVerificationError.invalidBundle("simple-signing signature is not base64")
    }

    var certificate: SigstoreCertificate?
    var verificationKey: SigstorePublicKey
    var expectedVerifier: Data
    switch policy.kind {
    case .keyless(let issuer, let identityRegexp):
      guard let pem = certificatePEM,
        let der = sigstoreParsePEM(pem, label: "CERTIFICATE"),
        let parsed = try? SigstoreCertificate(der: der)
      else {
        throw SigstoreVerificationError.invalidBundle(
          "classic keyless signature has no certificate")
      }
      guard parsed.fulcioIssuer == issuer else {
        throw SigstoreVerificationError.certificateIdentity(
          "Fulcio issuer does not match expected issuer")
      }
      guard parsed.sanURIs.contains(where: { regexMatches(identityRegexp, $0) }) else {
        throw SigstoreVerificationError.certificateIdentity(
          "certificate SAN does not match expected identity")
      }
      certificate = parsed
      verificationKey = parsed.publicKey
      expectedVerifier = parsed.raw
    case .publicKey:
      guard let pem = publicKeyPEM else {
        throw SigstoreVerificationError.publicKeyFetch("public key was not provided")
      }
      let parsed = try sigstoreParsePublicKeyPEM(pem)
      verificationKey = parsed.key
      expectedVerifier = parsed.spki
    }
    guard verificationKey.verifyDefault(signature: signature, message: payload) else {
      throw SigstoreVerificationError.signatureInvalid
    }

    guard let annotation = legacyBundleAnnotation, !annotation.isEmpty else {
      throw SigstoreVerificationError.transparencyLog(
        "classic signature has no Rekor bundle annotation")
    }
    guard let annotationData = annotation.data(using: .utf8) else {
      throw SigstoreVerificationError.transparencyLog("invalid Rekor bundle annotation")
    }
    let legacy: SigstoreLegacyBundle
    do {
      legacy = try JSONDecoder().decode(SigstoreLegacyBundle.self, from: annotationData)
    } catch {
      throw SigstoreVerificationError.transparencyLog("cannot decode Rekor bundle annotation")
    }
    guard let setBase64 = legacy.signedEntryTimestamp,
      let setSignature = Data(base64Encoded: setBase64),
      let logPayload = legacy.payload
    else {
      throw SigstoreVerificationError.transparencyLog("incomplete Rekor bundle annotation")
    }
    let trustedRoot = try SigstoreTrustedRoot.load()
    let integratedTime = try verifyLegacyTlog(
      bodyBase64: logPayload.body,
      integratedTime: logPayload.integratedTime.value,
      logIndex: logPayload.logIndex.value,
      logIDHex: logPayload.logID,
      setSignature: setSignature,
      payload: payload,
      signature: signature,
      expectedVerifier: expectedVerifier,
      verifierIsCertificate: certificate != nil,
      trustedRoot: trustedRoot)
    if let certificate {
      guard integratedTime >= certificate.notBefore, integratedTime <= certificate.notAfter else {
        throw SigstoreVerificationError.certificateChain(
          "Rekor integrated time is outside certificate validity")
      }
      try verifyCertificateChain(certificate, at: integratedTime, trustedRoot: trustedRoot)
    }
  }

  private static func verifyStatement(payload: Data, targetDigest: String) throws {
    guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
      throw SigstoreVerificationError.invalidBundle("DSSE payload is not a JSON statement")
    }
    if let type = object["_type"] as? String,
      type != "https://in-toto.io/Statement/v1"
    {
      throw SigstoreVerificationError.invalidBundle("unexpected in-toto statement type")
    }
    guard let predicateType = object["predicateType"] as? String,
      predicateType == "https://sigstore.dev/cosign/sign/v1"
    else {
      throw SigstoreVerificationError.invalidBundle(
        "DSSE statement is not a cosign image signature")
    }
    let digestHex =
      targetDigest.lowercased().hasPrefix("sha256:")
      ? String(targetDigest.dropFirst("sha256:".count)).lowercased()
      : targetDigest.lowercased()
    guard let subjects = object["subject"] as? [[String: Any]],
      subjects.contains(where: { subject in
        guard let digest = subject["digest"] as? [String: Any],
          let sha = digest["sha256"] as? String
        else { return false }
        return sha.lowercased() == digestHex
      })
    else {
      throw SigstoreVerificationError.invalidBundle(
        "statement subject does not match target digest")
    }
  }

  private static func dssePAE(payloadType: String, payload: Data) -> Data {
    var data = Data("DSSEv1 ".utf8)
    data.append(Data("\(payloadType.utf8.count) ".utf8))
    data.append(Data(payloadType.utf8))
    data.append(Data(" \(payload.count) ".utf8))
    data.append(payload)
    return data
  }

  private static func regexMatches(_ pattern: String, _ value: String) -> Bool {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
    let range = NSRange(location: 0, length: (value as NSString).length)
    guard let match = regex.firstMatch(in: value, options: [], range: range) else { return false }
    return match.range == range
  }

  private static func samePublicKey(_ lhs: SigstorePublicKey, _ rhs: SigstorePublicKey) throws
    -> Bool
  {
    let lhsData = try canonicalSPKI(lhs)
    let rhsData = try canonicalSPKI(rhs)
    return lhsData == rhsData
  }

  private static func canonicalSPKI(_ key: SigstorePublicKey) throws -> Data {
    switch key {
    case .p256(let key):
      return try makeSPKI(
        algorithmOID: [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01],
        curveOID: [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07],
        point: key.x963Representation)
    case .p384(let key):
      return try makeSPKI(
        algorithmOID: [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01],
        curveOID: [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22], point: key.x963Representation)
    case .p521(let key):
      return try makeSPKI(
        algorithmOID: [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01],
        curveOID: [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x23], point: key.x963Representation)
    case .ed25519(let key):
      return try makeSPKI(
        algorithmOID: [0x06, 0x03, 0x2B, 0x65, 0x70], curveOID: nil, point: key.rawRepresentation)
    }
  }

  private static func makeSPKI(algorithmOID: [UInt8], curveOID: [UInt8]?, point: Data) throws
    -> Data
  {
    var algorithmContent = Data(algorithmOID)
    if let curveOID { algorithmContent.append(Data(curveOID)) }
    let algorithm = derWrap(tag: 0x30, content: algorithmContent)
    var bitStringContent = Data([0])
    bitStringContent.append(point)
    let bitString = derWrap(tag: 0x03, content: bitStringContent)
    return derWrap(tag: 0x30, content: algorithm + bitString)
  }

  private static func derWrap(tag: UInt8, content: Data) -> Data {
    var result = Data([tag])
    if content.count < 0x80 {
      result.append(UInt8(content.count))
    } else if content.count <= 0xFF {
      result.append(0x81)
      result.append(UInt8(content.count))
    } else {
      result.append(0x82)
      result.append(UInt8((content.count >> 8) & 0xFF))
      result.append(UInt8(content.count & 0xFF))
    }
    result.append(content)
    return result
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func sha256Data(_ data: Data) -> Data {
    Data(SHA256.hash(data: data))
  }

  private static func verifyCertificateChain(
    _ leaf: SigstoreCertificate, at date: Date, trustedRoot: SigstoreTrustedRoot
  ) throws {
    guard !leaf.isCA else {
      throw SigstoreVerificationError.certificateChain("leaf certificate is marked as a CA")
    }
    for authority in trustedRoot.certificateAuthorities where authority.isValid(at: date) {
      if verifyChain(leaf, within: authority.certificates, at: date, depth: 0) {
        return
      }
    }
    throw SigstoreVerificationError.certificateChain("no trusted Fulcio chain at signing time")
  }

  private static func verifyChain(
    _ certificate: SigstoreCertificate, within trusted: [SigstoreCertificate], at date: Date,
    depth: Int
  ) -> Bool {
    guard depth <= 4, date >= certificate.notBefore, date <= certificate.notAfter else {
      return false
    }
    if certificate.issuerRaw == certificate.subjectRaw {
      guard trusted.contains(where: { $0.raw == certificate.raw }) else { return false }
      return certificate.verifySigned(by: certificate)
    }
    for issuer in trusted where issuer.subjectRaw == certificate.issuerRaw && issuer.isCA {
      guard certificate.verifySigned(by: issuer) else { continue }
      if verifyChain(issuer, within: trusted, at: date, depth: depth + 1) {
        return true
      }
    }
    return false
  }

  private static func findTlog(
    keyIDBase64: String, trustedRoot: SigstoreTrustedRoot
  ) throws -> SigstoreTrustedRoot.Tlog {
    guard let wanted = Data(base64Encoded: keyIDBase64) else {
      throw SigstoreVerificationError.transparencyLog("invalid log ID")
    }
    guard
      let tlog = trustedRoot.tlogs.first(where: {
        Data(base64Encoded: $0.keyIDBase64) == wanted
      })
    else {
      throw SigstoreVerificationError.transparencyLog("log key is not in the pinned trusted root")
    }
    return tlog
  }

  private static func verifyTlogEntry(
    _ entry: SigstoreTlogEntry,
    payload: Data,
    validSignatures: [Data],
    expectedVerifier: Data,
    verifierIsCertificate: Bool,
    trustedRoot: SigstoreTrustedRoot
  ) throws -> Date {
    guard let adjustedBody = Data(base64Encoded: entry.canonicalizedBody),
      let bodyObject = try? JSONSerialization.jsonObject(with: adjustedBody) as? [String: Any]
    else {
      throw SigstoreVerificationError.transparencyLog("invalid canonicalized log body")
    }
    guard let kind = bodyObject["kind"] as? String, kind == "dsse",
      let spec = bodyObject["spec"] as? [String: Any]
    else {
      throw SigstoreVerificationError.transparencyLog("log entry is not a DSSE event")
    }
    guard let payloadHash = spec["payloadHash"] as? [String: Any],
      (payloadHash["algorithm"] as? String)?.lowercased() == "sha256",
      let storedHash = payloadHash["value"] as? String,
      storedHash.lowercased() == sha256Hex(payload)
    else {
      throw SigstoreVerificationError.transparencyLog("log entry payload hash does not match")
    }
    guard let signatures = spec["signatures"] as? [[String: Any]] else {
      throw SigstoreVerificationError.transparencyLog("log entry has no signatures")
    }
    var matched = false
    for item in signatures {
      guard let signatureText = item["signature"] as? String,
        let signature = Data(base64Encoded: signatureText),
        validSignatures.contains(signature),
        let verifierText = item["verifier"] as? String,
        let verifierPEMBase64 = Data(base64Encoded: verifierText),
        let verifierPEM = String(data: verifierPEMBase64, encoding: .utf8),
        let verifierDER = decodeTlogVerifier(
          verifierPEM, verifierIsCertificate: verifierIsCertificate)
      else { continue }
      if verifierDER == expectedVerifier {
        matched = true
        break
      }
    }
    guard matched else {
      throw SigstoreVerificationError.transparencyLog(
        "log entry signature or verifier does not match the bundle")
    }

    guard let tlog = try? findTlog(keyIDBase64: entry.logId.keyId, trustedRoot: trustedRoot),
      let integratedSeconds = entry.integratedTime?.value,
      let logIndex = entry.logIndex?.value,
      let setBase64 = entry.inclusionPromise?.signedEntryTimestamp,
      let setSignature = Data(base64Encoded: setBase64)
    else {
      throw SigstoreVerificationError.transparencyLog("missing Rekor SET or time fields")
    }
    let integratedTime = Date(timeIntervalSince1970: TimeInterval(integratedSeconds))
    guard tlog.isValid(at: integratedTime) else {
      throw SigstoreVerificationError.transparencyLog("log key was not valid at integrated time")
    }
    let message = try signedEntryTimestampMessage(
      bodyBase64: entry.canonicalizedBody,
      integratedTime: integratedSeconds,
      logIDHex: hexString(Data(base64Encoded: entry.logId.keyId) ?? Data()),
      logIndex: logIndex)
    guard tlog.verify(signature: setSignature, message: message) else {
      throw SigstoreVerificationError.transparencyLog("Rekor SET signature is invalid")
    }

    if let proof = entry.inclusionProof {
      try verifyInclusionProof(proof, body: adjustedBody, tlog: tlog)
    }
    return integratedTime
  }

  private static func verifyLegacyTlog(
    bodyBase64: String,
    integratedTime: Int64,
    logIndex: Int64,
    logIDHex: String,
    setSignature: Data,
    payload: Data,
    signature: Data,
    expectedVerifier: Data,
    verifierIsCertificate: Bool,
    trustedRoot: SigstoreTrustedRoot
  ) throws -> Date {
    let date = Date(timeIntervalSince1970: TimeInterval(integratedTime))
    guard let logBytes = Data(hexString: logIDHex) else {
      throw SigstoreVerificationError.transparencyLog("invalid legacy log ID")
    }
    guard
      let tlog = trustedRoot.tlogs.first(where: {
        Data(base64Encoded: $0.keyIDBase64) == logBytes
      })
    else {
      throw SigstoreVerificationError.transparencyLog("legacy log key is not trusted")
    }
    guard tlog.isValid(at: date) else {
      throw SigstoreVerificationError.transparencyLog("legacy log key was not valid")
    }
    let message = try signedEntryTimestampMessage(
      bodyBase64: bodyBase64, integratedTime: integratedTime, logIDHex: logIDHex,
      logIndex: logIndex)
    guard tlog.verify(signature: setSignature, message: message) else {
      throw SigstoreVerificationError.transparencyLog("legacy Rekor SET signature is invalid")
    }
    guard let rawBody = Data(base64Encoded: bodyBase64),
      let bodyObject = try? JSONSerialization.jsonObject(with: rawBody) as? [String: Any],
      let kind = bodyObject["kind"] as? String, kind == "hashedrekord",
      let spec = bodyObject["spec"] as? [String: Any],
      let data = spec["data"] as? [String: Any],
      let hash = data["hash"] as? [String: Any],
      (hash["algorithm"] as? String)?.lowercased() == "sha256",
      let hashValue = hash["value"] as? String,
      hashValue.lowercased() == sha256Hex(payload),
      let bodySignature = spec["signature"] as? [String: Any],
      let signatureText = bodySignature["content"] as? String,
      let bodySignatureData = Data(base64Encoded: signatureText),
      bodySignatureData == signature,
      let publicKey = bodySignature["publicKey"] as? [String: Any],
      let publicKeyText = publicKey["content"] as? String,
      let publicKeyPEMBase64 = Data(base64Encoded: publicKeyText),
      let publicKeyPEM = String(data: publicKeyPEMBase64, encoding: .utf8),
      let verifierDER = decodeTlogVerifier(
        publicKeyPEM, verifierIsCertificate: verifierIsCertificate),
      verifierDER == expectedVerifier
    else {
      throw SigstoreVerificationError.transparencyLog(
        "legacy Rekor entry does not match the signature or key")
    }
    return date
  }

  private static func signedEntryTimestampMessage(
    bodyBase64: String, integratedTime: Int64, logIDHex: String, logIndex: Int64
  ) throws -> Data {
    // RFC 8785 JCS order for the fixed fields: body, integratedTime, logID, logIndex.
    guard let body = jsonStringLiteral(bodyBase64),
      let logID = jsonStringLiteral(logIDHex)
    else {
      throw SigstoreVerificationError.transparencyLog("cannot encode Rekor SET payload")
    }
    let message =
      "{\"body\":\(body),\"integratedTime\":\(integratedTime),\"logID\":\(logID),\"logIndex\":\(logIndex)}"
    return Data(message.utf8)
  }

  private static func jsonStringLiteral(_ value: String) -> String? {
    var escaped = ""
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 0x22: escaped += "\\\""
      case 0x5C: escaped += "\\\\"
      case 0x00...0x1F:
        guard scalar.value <= 0xFFFF else { return nil }
        escaped += String(format: "\\u%04x", scalar.value)
      default:
        escaped.unicodeScalars.append(scalar)
      }
    }
    return "\"" + escaped + "\""
  }

  private static func decodeTlogVerifier(
    _ pem: String, verifierIsCertificate: Bool
  ) -> Data? {
    let pemData = Data(pem.utf8)
    if verifierIsCertificate {
      return sigstoreParsePEM(pemData, label: "CERTIFICATE")
    }
    return sigstoreParsePEM(pemData, label: "PUBLIC KEY")
  }

  private static func verifyInclusionProof(
    _ proof: SigstoreInclusionProof, body: Data, tlog: SigstoreTrustedRoot.Tlog
  ) throws {
    guard let logIndex = proof.logIndex?.value, let treeSize = proof.treeSize?.value,
      let rootHashText = proof.rootHash, let rootHash = Data(base64Encoded: rootHashText),
      let hashTexts = proof.hashes, let checkpoint = proof.checkpoint?.envelope,
      logIndex >= 0, treeSize > 0, logIndex < treeSize
    else {
      throw SigstoreVerificationError.transparencyLog("malformed inclusion proof")
    }
    let hashes = try hashTexts.map { text -> Data in
      guard let data = Data(base64Encoded: text) else {
        throw SigstoreVerificationError.transparencyLog("malformed inclusion proof hash")
      }
      return data
    }
    let leaf = sha256Data(Data([0]) + body)
    var fn = Int(logIndex)
    var sn = Int(treeSize - 1)
    var current = leaf
    for partner in hashes {
      if fn % 2 == 1 || fn == sn {
        current = sha256Data(Data([1]) + partner + current)
        while fn % 2 == 0 && fn != 0 {
          fn >>= 1
          sn >>= 1
        }
      } else {
        current = sha256Data(Data([1]) + current + partner)
      }
      fn >>= 1
      sn >>= 1
    }
    guard current == rootHash else {
      throw SigstoreVerificationError.transparencyLog("inclusion proof root mismatch")
    }
    try verifyCheckpoint(
      checkpoint, expectedRootHash: rootHashText, expectedSize: treeSize, tlog: tlog)
  }

  private static func verifyCheckpoint(
    _ envelope: String, expectedRootHash: String, expectedSize: Int64,
    tlog: SigstoreTrustedRoot.Tlog
  ) throws {
    let lines = envelope.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard let blankIndex = lines.firstIndex(of: ""), blankIndex >= 3,
      let size = Int64(lines[1]), size == expectedSize, lines[2] == expectedRootHash
    else {
      throw SigstoreVerificationError.transparencyLog("malformed checkpoint")
    }
    let signedBody = lines[0..<blankIndex].joined(separator: "\n") + "\n"
    let signedData = Data(signedBody.utf8)
    let signatureLines = lines[(blankIndex + 1)...].filter { $0.hasPrefix("— ") }
    guard !signatureLines.isEmpty else {
      throw SigstoreVerificationError.transparencyLog("checkpoint has no signature")
    }
    for line in signatureLines {
      let parts = line.split(separator: " ").map(String.init)
      guard let encoded = parts.last, let raw = Data(base64Encoded: encoded) else { continue }
      if raw.count > 4,
        tlog.verify(signature: Data(raw.dropFirst(4)), message: signedData)
      {
        return
      }
      if tlog.verify(signature: raw, message: signedData) {
        return
      }
    }
    throw SigstoreVerificationError.transparencyLog("checkpoint signature is invalid")
  }

  private static func hexString(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }
}

extension Data {
  fileprivate init?(hexString: String) {
    let chars = Array(hexString)
    guard chars.count % 2 == 0 else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(chars.count / 2)
    var index = 0
    while index < chars.count {
      guard let high = chars[index].hexDigitValue, let low = chars[index + 1].hexDigitValue else {
        return nil
      }
      bytes.append(UInt8(high << 4 | low))
      index += 2
    }
    self.init(bytes)
  }
}
