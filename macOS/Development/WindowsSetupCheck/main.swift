import AuroraAppleInstallerTrustCore
import Foundation

// WindowsSetupCheck size METADATA
// WindowsSetupCheck write PAYLOAD METADATA ISO EDITION OFFSET SETUP-UUID WINDOWS-UUID OUTPUT
let arguments = CommandLine.arguments.dropFirst()
func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}
func url(_ index: Int) -> URL { URL(fileURLWithPath: Array(arguments)[index]) }

do {
  switch (arguments.first, arguments.count) {
  case ("size", 2):
    print(try WindowsSetupCheck.setupBytes(metadata: url(1)))
  case ("write", 9):
    let values = Array(arguments)
    guard let edition = Int(values[4]), let offset = UInt64(values[5]) else {
      fail("The edition and the offset are numbers.")
    }
    try await WindowsSetupCheck.run(
      .init(
        payload: url(1), metadata: url(2), image: url(3), edition: edition, output: url(8),
        offset: offset, setupPartition: values[6], windowsPartition: values[7]))
    print("wrote \(values[8])")
  default:
    fail("usage: see the top of Development/WindowsSetupCheck/main.swift")
  }
} catch {
  fail("failed: \(error)")
}
