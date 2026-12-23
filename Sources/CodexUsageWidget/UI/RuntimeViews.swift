import SwiftUI

struct RuntimeLogoView: View {
    @Environment(\.colorScheme) private var colorScheme
    let scope: RuntimeScope
    let size: CGFloat

    var body: some View {
        Group {
            if let image = UpstreamProviderArtwork.image(for: scope == .codex ? "codex" : "claude") {
                UpstreamProviderIcon(image: image, size: size * 0.8)
            } else if let image = RuntimeLogo.image(for: scope) {
                Image(nsImage: image)
                    .renderingMode(scope == .claudeCode ? .template : .original)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .scaledToFit()
                    .padding(scope == .claudeCode ? size * 0.10 : 0)
                    .foregroundStyle(Color.primary)
                    .background(scope == .claudeCode ? FixedVisualPalette.controlFill(colorScheme) : Color.clear)
            } else {
                Image(systemName: fallbackSystemName)
                    .resizable()
                    .scaledToFit()
                    .padding(size * 0.18)
                    .foregroundStyle(.secondary)
                    .background(FixedVisualPalette.controlFill(colorScheme))
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: max(4, size * 0.22), style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: max(4, size * 0.22), style: .continuous)
                .strokeBorder(FixedVisualPalette.cardStroke(colorScheme), lineWidth: 0.7)
        )
        .accessibilityHidden(true)
    }

    private var fallbackSystemName: String {
        switch scope {
        case .codex:
            return "terminal"
        case .claudeCode:
            return "curlybraces"
        }
    }
}

private enum RuntimeLogo {
    private static let codex = BundledArtwork.image("codex-color.png")
    private static let claude = BundledArtwork.image("claudecode-template.png")

    static func image(for scope: RuntimeScope) -> NSImage? {
        switch scope {
        case .codex: return codex
        case .claudeCode: return claude
        }
    }
}
