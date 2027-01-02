import CryptoKit
import Foundation

enum SigstoreVerificationError: Error, CustomStringConvertible, Equatable, Sendable {
  case noSignatureFound
  case invalidBundle(String)
  case unsupportedAlgorithm(String)
  case invalidCertificate(String)
  case certificateChain(String)
  case certificateIdentity(String)
  case signatureInvalid
  case transparencyLog(String)
  case publicKeyFetch(String)
  case invalidPublicKey(String)

  var description: String {
    switch self {
    case .noSignatureFound:
      return "no matching cosign signature found for the image digest"
    case .invalidBundle(let reason): return "invalid Sigstore bundle: \(reason)"
    case .unsupportedAlgorithm(let algorithm):
      return "unsupported Sigstore algorithm: \(algorithm)"
    case .invalidCertificate(let reason): return "invalid Sigstore certificate: \(reason)"
    case .certificateChain(let reason): return "certificate chain verification failed: \(reason)"
    case .certificateIdentity(let reason): return "certificate identity check failed: \(reason)"
    case .signatureInvalid: return "cosign signature verification failed"
    case .transparencyLog(let reason):
      return "Rekor transparency log verification failed: \(reason)"
    case .publicKeyFetch(let reason): return "cannot fetch cosign public key: \(reason)"
    case .invalidPublicKey(let reason): return "invalid cosign public key: \(reason)"
    }
  }
}

struct SigstoreDERNode {
  let bytes: [UInt8]
  let tag: UInt8
  let start: Int
  let contentStart: Int
  let contentEnd: Int
  let end: Int

  var raw: Data { Data(bytes[start..<end]) }
  var content: [UInt8] { Array(bytes[contentStart..<contentEnd]) }

  func children() throws -> [SigstoreDERNode] {
    var reader = SigstoreDERReader(bytes: bytes, start: contentStart, end: contentEnd)
    var result: [SigstoreDERNode] = []
    while reader.index < reader.end {
      result.append(try reader.next())
    }
    return result
  }
}

struct SigstoreDERReader {
  let bytes: [UInt8]
  var index: Int
  let end: Int

  init(bytes: [UInt8], start: Int, end: Int) {
    self.bytes = bytes
    self.index = start
    self.end = end
  }

  mutating func next() throws -> SigstoreDERNode {
    guard index < end else {
      throw SigstoreVerificationError.invalidCertificate("truncated DER")
    }
    let start = index
    let tag = bytes[index]
    index += 1
    guard tag & 0x1F != 0x1F else {
      throw SigstoreVerificationError.invalidCertificate("high-tag DER unsupported")
    }
    guard index < end else {
      throw SigstoreVerificationError.invalidCertificate("truncated DER length")
    }
    let firstLength = bytes[index]
    index += 1
    var length = 0
    if firstLength & 0x80 == 0 {
      length = Int(firstLength)
    } else {
      let count = Int(firstLength & 0x7F)
      guard count > 0, count <= 4, index + count <= end else {
        throw SigstoreVerificationError.invalidCertificate("invalid DER length")
      }
      for _ in 0..<count {
        length = (length << 8) | Int(bytes[index])
        index += 1
      }
      guard length >= 0 else {
        throw SigstoreVerificationError.invalidCertificate("negative DER length")
      }
    }
    guard length <= end - index else {
      throw SigstoreVerificationError.invalidCertificate("DER value exceeds input")
    }
    let contentStart = index
    let contentEnd = index + length
    index = contentEnd
    return SigstoreDERNode(
      bytes: bytes, tag: tag, start: start, contentStart: contentStart, contentEnd: contentEnd,
      end: index)
  }
}

func sigstoreDecodeOID(_ content: [UInt8]) throws -> String {
  guard !content.isEmpty else {
    throw SigstoreVerificationError.invalidCertificate("empty OID")
  }
  var components: [UInt64] = []
  var value: UInt64 = 0
  var started = false
  for byte in content {
    guard value <= (UInt64.max >> 7) else {
      throw SigstoreVerificationError.invalidCertificate("OID component overflow")
    }
    value = (value << 7) | UInt64(byte & 0x7F)
    started = true
    if byte & 0x80 == 0 {
      components.append(value)
      value = 0
      started = false
    }
  }
  guard !started, let first = components.first else {
    throw SigstoreVerificationError.invalidCertificate("truncated OID")
  }
  let arc1: UInt64
  let arc2: UInt64
  if first < 40 {
    arc1 = 0
    arc2 = first
  } else if first < 80 {
    arc1 = 1
    arc2 = first - 40
  } else {
    arc1 = 2
    arc2 = first - 80
  }
  let result = [arc1, arc2] + components.dropFirst()
  return result.map(String.init).joined(separator: ".")
}

enum SigstoreHash: Equatable, Sendable {
  case sha256
  case sha384
  case sha512
}

enum SigstorePublicKey: @unchecked Sendable {
  case p256(P256.Signing.PublicKey)
  case p384(P384.Signing.PublicKey)
  case p521(P521.Signing.PublicKey)
  case ed25519(Curve25519.Signing.PublicKey)

  static func parseSPKI(_ der: Data) throws -> SigstorePublicKey {
    let bytes = [UInt8](der)
    var reader = SigstoreDERReader(bytes: bytes, start: 0, end: bytes.count)
    let root = try reader.next()
    guard reader.index == bytes.count, root.tag == 0x30 else {
      throw SigstoreVerificationError.invalidPublicKey("malformed SPKI")
    }
    let children = try root.children()
    guard children.count >= 2, children[0].tag == 0x30, children[1].tag == 0x03 else {
      throw SigstoreVerificationError.invalidPublicKey("malformed SPKI fields")
    }
    let alg = try children[0].children()
    guard let oidNode = alg.first, oidNode.tag == 0x06 else {
      throw SigstoreVerificationError.invalidPublicKey("missing SPKI algorithm")
    }
    let algorithm = try sigstoreDecodeOID(oidNode.content)
    let bits = children[1].content
    guard bits.count >= 2, bits[0] == 0 else {
      throw SigstoreVerificationError.invalidPublicKey("malformed SPKI bit string")
    }
    let material = Data(bits.dropFirst())
    if algorithm == "1.2.840.10045.2.1" {
      guard alg.count >= 2, alg[1].tag == 0x06 else {
        throw SigstoreVerificationError.invalidPublicKey("missing EC curve")
      }
      let curve = try sigstoreDecodeOID(alg[1].content)
      switch curve {
      case "1.2.840.10045.3.1.7":
        return .p256(try P256.Signing.PublicKey(x963Representation: material))
      case "1.3.132.0.34":
        return .p384(try P384.Signing.PublicKey(x963Representation: material))
      case "1.3.132.0.35":
        return .p521(try P521.Signing.PublicKey(x963Representation: material))
      default:
        throw SigstoreVerificationError.unsupportedAlgorithm("EC curve \(curve)")
      }
    }
    if algorithm == "1.3.101.112" {
      return .ed25519(try Curve25519.Signing.PublicKey(rawRepresentation: material))
    }
    throw SigstoreVerificationError.unsupportedAlgorithm("SPKI \(algorithm)")
  }

  func verify(signature: Data, message: Data, hash: SigstoreHash?) -> Bool {
    switch self {
    case .p256(let key):
      guard hash == .sha256,
        let sig = try? P256.Signing.ECDSASignature(derRepresentation: signature)
      else { return false }
      return key.isValidSignature(sig, for: message)
    case .p384(let key):
      guard hash == .sha384,
        let sig = try? P384.Signing.ECDSASignature(derRepresentation: signature)
      else { return false }
      return key.isValidSignature(sig, for: message)
    case .p521(let key):
      guard hash == .sha512,
        let sig = try? P521.Signing.ECDSASignature(derRepresentation: signature)
      else { return false }
      return key.isValidSignature(sig, for: message)
    case .ed25519(let key):
      return key.isValidSignature(signature, for: message)
    }
  }

  func verifyDefault(signature: Data, message: Data) -> Bool {
    switch self {
    case .p256, .p384, .p521:
      let hash: SigstoreHash
      switch self {
      case .p256: hash = .sha256
      case .p384: hash = .sha384
      default: hash = .sha512
      }
      return verify(signature: signature, message: message, hash: hash)
    case .ed25519:
      return verify(signature: signature, message: message, hash: nil)
    }
  }
}

struct SigstoreCertificate: Sendable {
  let raw: Data
  let tbsRaw: Data
  let issuerRaw: Data
  let subjectRaw: Data
  let notBefore: Date
  let notAfter: Date
  let publicKey: SigstorePublicKey
  let signatureAlgorithmOID: String
  let signatureBytes: Data
  let sanURIs: [String]
  let fulcioIssuer: String?
  let isCA: Bool

  init(der: Data) throws {
    let bytes = [UInt8](der)
    var reader = SigstoreDERReader(bytes: bytes, start: 0, end: bytes.count)
    let root = try reader.next()
    guard reader.index == bytes.count, root.tag == 0x30 else {
      throw SigstoreVerificationError.invalidCertificate("certificate is not a single SEQUENCE")
    }
    let top = try root.children()
    guard top.count == 3, top[0].tag == 0x30, top[1].tag == 0x30, top[2].tag == 0x03 else {
      throw SigstoreVerificationError.invalidCertificate("malformed certificate sequence")
    }
    let tbsChildren = try top[0].children()
    var index = 0
    if index < tbsChildren.count, tbsChildren[index].tag == 0xA0 { index += 1 }
    guard index + 6 <= tbsChildren.count else {
      throw SigstoreVerificationError.invalidCertificate("truncated TBSCertificate")
    }
    // serial, tbs signature, issuer, validity, subject, SPKI
    index += 1
    let tbsSignatureAlgorithm = try tbsChildren[index].children()
    guard let tbsSigOIDNode = tbsSignatureAlgorithm.first, tbsSigOIDNode.tag == 0x06 else {
      throw SigstoreVerificationError.invalidCertificate("missing tbs signature algorithm")
    }
    let tbsSigOID = try sigstoreDecodeOID(tbsSigOIDNode.content)
    index += 1
    let issuerNode = tbsChildren[index]
    index += 1
    let validityNode = tbsChildren[index]
    index += 1
    let subjectNode = tbsChildren[index]
    index += 1
    let spkiNode = tbsChildren[index]
    index += 1

    let validityChildren = try validityNode.children()
    guard validityChildren.count == 2 else {
      throw SigstoreVerificationError.invalidCertificate("malformed validity")
    }
    let notBefore = try Self.parseTime(validityChildren[0])
    let notAfter = try Self.parseTime(validityChildren[1])
    guard notBefore <= notAfter else {
      throw SigstoreVerificationError.invalidCertificate("inverted validity period")
    }

    let signatureAlgorithm = try top[1].children()
    guard let sigOIDNode = signatureAlgorithm.first, sigOIDNode.tag == 0x06 else {
      throw SigstoreVerificationError.invalidCertificate("missing signature algorithm")
    }
    let signatureAlgorithmOID = try sigstoreDecodeOID(sigOIDNode.content)
    guard signatureAlgorithmOID == tbsSigOID else {
      throw SigstoreVerificationError.invalidCertificate("certificate signature algorithm mismatch")
    }
    let signatureBitString = top[2].content
    guard signatureBitString.count >= 2, signatureBitString[0] == 0 else {
      throw SigstoreVerificationError.invalidCertificate("malformed certificate signature")
    }

    var sanURIs: [String] = []
    var fulcioIssuer: String?
    var fulcioIssuerV2: String?
    var isCA = false
    for node in tbsChildren[index...] where node.tag == 0xA3 {
      var inner = SigstoreDERReader(bytes: bytes, start: node.contentStart, end: node.contentEnd)
      let extensionsSequence = try inner.next()
      guard inner.index == node.contentEnd, extensionsSequence.tag == 0x30 else {
        throw SigstoreVerificationError.invalidCertificate("malformed extensions")
      }
      for extensionNode in try extensionsSequence.children() {
        let fields = try extensionNode.children()
        guard fields.count >= 2, fields[0].tag == 0x06 else {
          throw SigstoreVerificationError.invalidCertificate("malformed extension")
        }
        let oid = try sigstoreDecodeOID(fields[0].content)
        var valueIndex = 1
        if fields[valueIndex].tag == 0x01 {
          valueIndex += 1
          guard valueIndex < fields.count else {
            throw SigstoreVerificationError.invalidCertificate("missing extension value")
          }
        }
        guard valueIndex < fields.count, fields[valueIndex].tag == 0x04 else {
          throw SigstoreVerificationError.invalidCertificate("extension value is not OCTET STRING")
        }
        let value = fields[valueIndex].content
        switch oid {
        case "2.5.29.17":
          let uris = try Self.parseSANURIs(value)
          sanURIs.append(contentsOf: uris)
        case "2.5.29.19":
          let constraints = try Self.parseBasicConstraints(value)
          isCA = constraints
        case "1.3.6.1.4.1.57264.1.1":
          if let parsed = Self.parseExtensionString(value) {
            fulcioIssuer = parsed
          }
        case "1.3.6.1.4.1.57264.1.8":
          if let parsed = Self.parseExtensionString(value) {
            fulcioIssuerV2 = parsed
          }
        default:
          break
        }
      }
    }

    self.raw = der
    self.tbsRaw = top[0].raw
    self.issuerRaw = issuerNode.raw
    self.subjectRaw = subjectNode.raw
    self.notBefore = notBefore
    self.notAfter = notAfter
    self.publicKey = try SigstorePublicKey.parseSPKI(spkiNode.raw)
    self.signatureAlgorithmOID = signatureAlgorithmOID
    self.signatureBytes = Data(signatureBitString.dropFirst())
    self.sanURIs = sanURIs
    self.fulcioIssuer = fulcioIssuer ?? fulcioIssuerV2
    self.isCA = isCA
  }

  func verifySigned(by issuer: SigstoreCertificate) -> Bool {
    guard let hash = Self.signatureHash(for: signatureAlgorithmOID) else {
      if signatureAlgorithmOID == "1.3.101.112" {
        return issuer.publicKey.verify(signature: signatureBytes, message: tbsRaw, hash: nil)
      }
      return false
    }
    if signatureAlgorithmOID == "1.3.101.112" {
      return issuer.publicKey.verify(signature: signatureBytes, message: tbsRaw, hash: nil)
    }
    return issuer.publicKey.verify(signature: signatureBytes, message: tbsRaw, hash: hash)
  }

  private static func signatureHash(for oid: String) -> SigstoreHash? {
    switch oid {
    case "1.2.840.10045.4.3.2": return .sha256
    case "1.2.840.10045.4.3.3": return .sha384
    case "1.2.840.10045.4.3.4": return .sha512
    case "1.3.101.112": return nil
    default: return nil
    }
  }

  private static func parseSANURIs(_ value: [UInt8]) throws -> [String] {
    var reader = SigstoreDERReader(bytes: value, start: 0, end: value.count)
    let sequence = try reader.next()
    guard reader.index == value.count, sequence.tag == 0x30 else {
      throw SigstoreVerificationError.invalidCertificate("malformed SAN")
    }
    var uris: [String] = []
    for node in try sequence.children() where node.tag == 0x86 {
      uris.append(String(decoding: node.content, as: UTF8.self))
    }
    return uris
  }

  private static func parseBasicConstraints(_ value: [UInt8]) throws -> Bool {
    var reader = SigstoreDERReader(bytes: value, start: 0, end: value.count)
    let sequence = try reader.next()
    guard reader.index == value.count, sequence.tag == 0x30 else {
      throw SigstoreVerificationError.invalidCertificate("malformed basic constraints")
    }
    let children = try sequence.children()
    if let first = children.first, first.tag == 0x01 {
      return first.content.first != 0
    }
    return false
  }

  private static func parseExtensionString(_ value: [UInt8]) -> String? {
    if value.first == 0x0C || value.first == 0x16 || value.first == 0x13 {
      var reader = SigstoreDERReader(bytes: value, start: 0, end: value.count)
      if let node = try? reader.next(), reader.index == value.count {
        return String(decoding: node.content, as: UTF8.self)
      }
    }
    return String(decoding: value, as: UTF8.self)
  }

  private static func parseTime(_ node: SigstoreDERNode) throws -> Date {
    let text = String(decoding: node.content, as: UTF8.self)
    guard
      let (year, month, day, hour, minute, second) = parseTimeComponents(
        text: text, isUTCTime: node.tag == 0x17)
    else {
      throw SigstoreVerificationError.invalidCertificate("invalid certificate time \(text)")
    }
    var components = DateComponents()
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    guard let date = Calendar(identifier: .gregorian).date(from: components) else {
      throw SigstoreVerificationError.invalidCertificate("invalid certificate date \(text)")
    }
    return date
  }

  private static func parseTimeComponents(
    text: String, isUTCTime: Bool
  ) -> (Int, Int, Int, Int, Int, Int)? {
    let digits: String
    if isUTCTime {
      guard text.count == 13, text.hasSuffix("Z") else { return nil }
      digits = String(text.prefix(12))
    } else {
      guard text.hasSuffix("Z") else { return nil }
      let body = String(text.dropLast())
      // GeneralizedTime may include a fractional part; Sigstore certificates
      // do not, and accepting it would need extra precision handling.
      guard body.count == 14, body.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
      digits = body
    }
    guard digits.allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
    let chars = Array(digits)
    func number(_ start: Int, _ length: Int) -> Int? {
      Int(String(chars[start..<(start + length)]))
    }
    if isUTCTime {
      guard let yy = number(0, 2), let month = number(2, 2), let day = number(4, 2),
        let hour = number(6, 2), let minute = number(8, 2), let second = number(10, 2),
        (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
        (0...59).contains(minute), (0...60).contains(second)
      else { return nil }
      let year = yy >= 50 ? 1900 + yy : 2000 + yy
      return (year, month, day, hour, minute, second)
    }
    guard let year = number(0, 4), let month = number(4, 2), let day = number(6, 2),
      let hour = number(8, 2), let minute = number(10, 2), let second = number(12, 2),
      (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
      (0...59).contains(minute), (0...60).contains(second)
    else { return nil }
    return (year, month, day, hour, minute, second)
  }
}

func sigstoreParsePEM(_ data: Data, label: String) -> Data? {
  let text = String(decoding: data, as: UTF8.self)
  let begin = "-----BEGIN \(label)-----"
  let end = "-----END \(label)-----"
  guard let beginRange = text.range(of: begin), let endRange = text.range(of: end),
    beginRange.upperBound <= endRange.lowerBound
  else { return nil }
  let body = text[beginRange.upperBound..<endRange.lowerBound]
  let base64 = body.filter { !$0.isWhitespace }
  return Data(base64Encoded: base64)
}

func sigstoreParsePublicKeyPEM(_ data: Data) throws -> (key: SigstorePublicKey, spki: Data) {
  guard let der = sigstoreParsePEM(data, label: "PUBLIC KEY") else {
    throw SigstoreVerificationError.invalidPublicKey("not a PEM PUBLIC KEY")
  }
  return (try SigstorePublicKey.parseSPKI(der), der)
}
