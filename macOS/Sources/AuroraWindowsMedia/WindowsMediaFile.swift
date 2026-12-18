import Foundation

/// Where written bytes go: a file here, a partition in the helper.
public protocol WindowsMediaOutput: AnyObject {
  func write(_ data: Data, at offset: UInt64) throws
}

/// A file put together from new bytes and ranges of existing files. Its size
/// is known before anything is read, and its content is read once, in order.
public struct WindowsMediaFile {
  private enum Segment {
    case data(Data)
    case range(ReadOnlyFile, offset: UInt64, bytes: UInt64)
  }
  private var segments = [Segment]()
  public private(set) var bytes: UInt64 = 0

  public init() {}

  public init(_ data: Data) { append(data) }

  public init(contentsOf url: URL) throws {
    let file = try ReadOnlyFile(url)
    append(file, offset: 0, bytes: file.bytes)
  }

  mutating func append(_ data: Data) {
    guard !data.isEmpty else { return }
    segments.append(.data(data))
    bytes += UInt64(data.count)
  }

  mutating func append(_ file: ReadOnlyFile, offset: UInt64, bytes count: UInt64) {
    guard count > 0 else { return }
    bytes += count
    if case .range(let last, let start, let length)? = segments.last, last === file,
      start + length == offset
    {
      segments[segments.count - 1] = .range(file, offset: start, bytes: length + count)
    } else {
      segments.append(.range(file, offset: offset, bytes: count))
    }
  }

  /// Puts `data` in front, for a header that names what follows it.
  mutating func prepend(_ data: Data) {
    segments.insert(.data(data), at: 0)
    bytes += UInt64(data.count)
  }

  public func stream(
    chunkBytes: Int = 8 << 20, _ body: (_ data: Data, _ offset: UInt64) throws -> Void
  ) throws {
    var position: UInt64 = 0
    var pending = Data()
    func flush() throws {
      guard !pending.isEmpty else { return }
      try body(pending, position)
      position += UInt64(pending.count)
      pending = Data()
    }
    func take(_ data: Data) throws {
      pending.append(data)
      // Every piece but the last is a whole chunk, so a raw disk takes it.
      while pending.count >= chunkBytes {
        let rest = pending.dropFirst(chunkBytes)
        try body(Data(pending.prefix(chunkBytes)), position)
        position += UInt64(chunkBytes)
        pending = Data(rest)
      }
    }
    for segment in segments {
      switch segment {
      case .data(let data): try take(data)
      case .range(let file, let offset, let count):
        var done: UInt64 = 0
        while done < count {
          let size = Int(min(UInt64(chunkBytes - pending.count), count - done))
          try take(try file.read(at: offset + done, count: size))
          done += UInt64(size)
        }
      }
    }
    try flush()
  }
}
