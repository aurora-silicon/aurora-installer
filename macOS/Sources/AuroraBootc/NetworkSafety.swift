import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

func isPrivateIPv4(_ bytes: [UInt8]) -> Bool {
  guard bytes.count == 4 else { return true }
  switch bytes[0] {
  case 0, 10, 127: return true
  case 100: return bytes[1] >= 64 && bytes[1] <= 127
  case 169: return bytes[1] == 254
  case 172: return bytes[1] >= 16 && bytes[1] <= 31
  case 192: return bytes[1] == 168
  case 224...255: return true
  default: return false
  }
}

func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
  guard bytes.count == 16 else { return true }
  // IPv4-mapped (::ffff:0:0/96) and IPv4-translated (::ffff:0:0:0/96) forms.
  if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
    return true
  }
  if bytes[0..<8].allSatisfy({ $0 == 0 }), bytes[8] == 0xFF, bytes[9] == 0xFF {
    return true
  }
  // IPv4-compatible (including :: and ::1) and unspecified forms.
  if bytes[0..<12].allSatisfy({ $0 == 0 }) { return true }
  if bytes[0] == 0xFC || bytes[0] == 0xFD { return true }
  // Link-local (fe80::/10) and deprecated site-local (fec0::/10).
  if bytes[0] == 0xFE, (bytes[1] & 0x80) != 0 { return true }
  if bytes[0] == 0xFF { return true }
  // NAT64 well-known/local-use, 6to4, Teredo, documentation blocks.
  if bytes[0] == 0x00, bytes[1] == 0x64, bytes[2] == 0xFF, bytes[3] == 0x9B { return true }
  if bytes[0] == 0x20, bytes[1] == 0x02 { return true }
  if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x00, bytes[3] == 0x00 { return true }
  if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0D, bytes[3] == 0xB8 { return true }
  return false
}

func validatePublicHost(_ host: String) throws {
  guard BootablesCatalog.isValidHost(host) else {
    throw BootcOCIError.invalidURL(host)
  }
  let lowered = host.lowercased()
  for suffix in [
    ".local", ".localhost", ".internal", ".lan", ".home.arpa", ".test", ".invalid", ".example",
    ".onion",
  ] where lowered.hasSuffix(suffix) {
    throw BootcOCIError.hostNotPublic(host)
  }
  var hints = addrinfo()
  hints.ai_family = AF_UNSPEC
  #if os(Linux)
    hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
  #else
    hints.ai_socktype = SOCK_STREAM
  #endif
  var result: UnsafeMutablePointer<addrinfo>?
  let status = getaddrinfo(host, "443", &hints, &result)
  guard status == 0, let first = result else {
    throw BootcOCIError.hostNotPublic(host)
  }
  defer { freeaddrinfo(result) }
  var sawAddress = false
  var current: UnsafeMutablePointer<addrinfo>? = first
  while let info = current {
    let family = Int32(info.pointee.ai_family)
    guard family == AF_INET || family == AF_INET6 else {
      throw BootcOCIError.hostNotPublic(host)
    }
    if let address = info.pointee.ai_addr {
      sawAddress = true
      if family == AF_INET {
        let parsed = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { pointer in
          var addr = pointer.pointee.sin_addr
          return withUnsafeBytes(of: &addr) { Array($0) }
        }
        if isPrivateIPv4(parsed) { throw BootcOCIError.hostNotPublic(host) }
      } else {
        let parsed = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { pointer in
          var addr = pointer.pointee.sin6_addr
          return withUnsafeBytes(of: &addr) { Array($0) }
        }
        if isPrivateIPv6(parsed) { throw BootcOCIError.hostNotPublic(host) }
      }
    }
    current = info.pointee.ai_next
  }
  guard sawAddress else { throw BootcOCIError.hostNotPublic(host) }
}

/// Validates an IP literal returned by URLSession task metrics so a DNS
/// rebinding race cannot hand a request to a private/loopback peer.
func isPrivateIPAddressString(_ raw: String) -> Bool {
  var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
  if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
    value = String(value[value.index(after: value.startIndex)..<close])
  } else if value.filter({ $0 == ":" }).count == 1, value.contains("."),
    let colon = value.lastIndex(of: ":")
  {
    value = String(value[..<colon])
  }
  if let percent = value.firstIndex(of: "%") { value = String(value[..<percent]) }
  var v4 = in_addr()
  if inet_pton(AF_INET, value, &v4) == 1 {
    let bytes = withUnsafeBytes(of: &v4) { Array($0) }
    return isPrivateIPv4(bytes)
  }
  var v6 = in6_addr()
  if inet_pton(AF_INET6, value, &v6) == 1 {
    let bytes = withUnsafeBytes(of: &v6) { Array($0) }
    return isPrivateIPv6(bytes)
  }
  return true
}
