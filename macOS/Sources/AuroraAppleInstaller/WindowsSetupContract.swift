import Foundation

public enum WindowsSetupContractError: Error, Equatable, Sendable {
  case invalidMetadata
}

/// What a signed release says about installing Windows. Aurora never ships
/// Windows: the release names the one Microsoft disc image it was tested
/// with, and the person downloads that file from Microsoft.
public struct WindowsSetupContract: Equatable, Sendable {
  public struct Edition: Equatable, Sendable {
    /// Its number in the disc image's `install.wim`, from 1.
    public let index: Int
    public let name: String
  }

  /// `layout_kind` and `windows_setup.kind` in the signed metadata.
  public static let layoutKind = "windows-setup-v1"
  static let metadataKey = "windows_setup"
  /// The disc image's name in a hand-off package.
  static let imageFileName = "windows.iso"
  static let maximumImageBytes: UInt64 = 16 << 30
  /// Stage 2 reads the firmware Windows starts on from this ESP file.
  static let firmwarePath = "aurora-windows/Mu.fd"
  /// The setup files a payload carries, under these folders.
  static let setupFolder = "windows/setup/"
  static let startFolder = "windows/winpe/"

  public let imageDigest: SHA256Digest
  public let imageBytes: UInt64
  /// What to look for on Microsoft's download page.
  public let imageTitle: String
  public let editions: [Edition]
  /// The image in `boot.wim` that setup runs from.
  let setupImageIndex: Int

  /// Nil when the release doesn't install Windows.
  public init?(metadata: Data) throws {
    let template = try Self.template(metadata)
    let kind = template["layout_kind"] as? String
    guard let value = template[Self.metadataKey], !(value is NSNull) else {
      guard kind != Self.layoutKind else { throw WindowsSetupContractError.invalidMetadata }
      return nil
    }
    guard kind == Self.layoutKind, let values = value as? [String: Any],
      Set(values.keys) == [
        "kind", "image_sha256", "image_bytes", "image_title", "setup_image_index", "editions",
      ],
      values["kind"] as? String == Self.layoutKind,
      let digest = (values["image_sha256"] as? String).flatMap({
        SHA256Digest(rawValue: "sha256:" + $0)
      }),
      let bytes = (values["image_bytes"] as? NSNumber)?.uint64Value, bytes > 0,
      bytes <= Self.maximumImageBytes,
      let title = values["image_title"] as? String, Self.isPlain(title),
      let setupImage = values["setup_image_index"] as? Int, (1...8).contains(setupImage),
      let rows = values["editions"] as? [[String: Any]], (1...16).contains(rows.count)
    else { throw WindowsSetupContractError.invalidMetadata }
    let editions = try rows.map { row in
      guard Set(row.keys) == ["index", "name"], let index = row["index"] as? Int,
        (1...64).contains(index), let name = row["name"] as? String, Self.isPlain(name)
      else { throw WindowsSetupContractError.invalidMetadata }
      return Edition(index: index, name: name)
    }
    guard Set(editions.map(\.index)).count == editions.count else {
      throw WindowsSetupContractError.invalidMetadata
    }
    imageDigest = digest
    imageBytes = bytes
    imageTitle = title
    setupImageIndex = setupImage
    self.editions = editions
  }

  private static func isPlain(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 128
      && text.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value != 0x7F }
  }

  private static func template(_ metadata: Data) throws -> [String: Any] {
    guard metadata.count <= 65_536,
      let document = try JSONSerialization.jsonObject(with: metadata) as? [String: Any],
      let templates = document["os_list"] as? [[String: Any]]
    else { throw WindowsSetupContractError.invalidMetadata }
    let matches = templates.filter {
      $0[PublishedContractNames.osTargetKey] as? String == PublishedContractNames.fullOSTarget
    }
    guard matches.count == 1 else { throw WindowsSetupContractError.invalidMetadata }
    return matches[0]
  }

  /// The line Stage 2 reads to start Windows' firmware. It goes after the
  /// Stage 2 image, which ends where its configuration begins.
  static func startLine(espUUID: String) -> Data {
    Data("winmu=\(espUUID.lowercased());\(firmwarePath)\n".utf8)
  }
}

/// The person's choice for a Windows installation.
public struct WindowsSetupSelection: Equatable, Sendable {
  /// Microsoft's disc image, as the person downloaded it.
  public let image: URL
  public let edition: Int

  public init(image: URL, edition: Int) {
    self.image = image
    self.edition = edition
  }
}
