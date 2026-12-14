import AuroraAppleInstallerTrustCore
import AuroraInstallerUXCore
import SwiftUI
import UniformTypeIdentifiers

/// The plan page's part for Windows: the file from Microsoft and the edition.
struct WindowsImagePanel: View {
  static let downloadPage = URL(
    string: "https://www.microsoft.com/software-download/windows11arm64")!

  let choice: WindowsImageChoice
  let contract: WindowsSetupContract
  let enabled: Bool
  @State private var choosing = false

  var body: some View {
    VStack(alignment: .leading, spacing: Space.s) {
      Text("Windows from Microsoft").font(InstallerTheme.label)
      Text(
        "Download “\(contract.imageTitle)” from Microsoft, then choose the file here. "
          + "Aurora doesn’t provide Windows or a license for it."
      )
      .auroraHelpText()
      HStack(spacing: Space.s) {
        Button(choice.image == nil ? "Choose File…" : "Choose Another File…") { choosing = true }
          .disabled(!enabled)
        Link("Open Microsoft’s download page", destination: Self.downloadPage)
      }
      status
      if contract.editions.count > 1 {
        Picker(
          "Edition", selection: Binding(get: { choice.edition }, set: { choice.edition = $0 })
        ) {
          ForEach(contract.editions, id: \.index) { Text($0.name).tag($0.index) }
        }
        .fixedSize()
        .disabled(!enabled)
        Text("Choose the edition your license is for.").auroraHelpText()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fileImporter(
      isPresented: $choosing,
      allowedContentTypes: [UTType(filenameExtension: "iso") ?? .diskImage, .diskImage]
    ) { result in
      if case .success(let url) = result { choice.choose(url) }
    }
  }

  @ViewBuilder private var status: some View {
    switch choice.state {
    case .none: EmptyView()
    case .checking(let fraction):
      ProgressView(value: fraction) {
        Text("Checking \(choice.image?.lastPathComponent ?? "the file")…").auroraHelpText()
      }
    case .ready:
      Label(
        "\(choice.image?.lastPathComponent ?? "The file") is ready",
        systemImage: "checkmark.circle.fill"
      )
      .font(InstallerTheme.body)
    case .refused(let reason):
      CautionCallout(text: reason)
    }
  }
}
