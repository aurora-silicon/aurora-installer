import AuroraAppleInstallerTrustCore
import AuroraBootc
import Darwin
import Foundation

@main struct AuroraInstallerCLI {
  static func main() async {
    do {
      let arguments = Array(CommandLine.arguments.dropFirst())
      let output =
        if arguments.first == "bootables" {
          try await BootablesCLI.run(arguments: Array(arguments.dropFirst()))
        } else {
          try await NativeInstallerCLI.run(arguments: arguments)
        }
      FileHandle.standardOutput.write(output)
    } catch let error as NativeInstallerCLI.UsageError {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(EX_USAGE)
    } catch let error as BootablesCLI.UsageError {
      FileHandle.standardError.write(Data("\(error)\n".utf8))
      exit(EX_USAGE)
    } catch {
      FileHandle.standardError.write(Data("AuroraInstallerCLI: \(error)\n".utf8))
      exit(1)
    }
  }
}
