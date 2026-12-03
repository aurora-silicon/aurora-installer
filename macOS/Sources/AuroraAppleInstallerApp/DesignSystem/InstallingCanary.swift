import AppKit
import SwiftUI

/// The picture over the Installing title: a small yellow bird in a ring,
/// bobbing while the copy runs. Still with Reduce Motion.
struct InstallingCanary: View {
  var size: CGFloat = 88
  @Environment(\.installerFlavour) private var flavour
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.installerArtworkSettled) private var settled
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    ZStack {
      Circle().fill(flavour.palette.surface.color)
      Circle().strokeBorder(
        flavour.palette.strongBorder.color, lineWidth: contrast == .increased ? 1.5 : 1)
      Image(systemName: "bird.fill")
        .font(.largeTitle)
        .imageScale(.large)
        .foregroundStyle(Color(nsColor: .systemYellow))
        .symbolEffect(
          .bounce, options: .repeat(.periodic(delay: 1.6)), isActive: !reduceMotion && !settled)
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

#Preview("Installing canary") {
  InstallingCanary().padding(40).background(InstallerTheme.window)
}
