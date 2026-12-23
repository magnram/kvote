import AppKit
import SwiftUI

/// The `logo-<provider>.svg` or `.png` in the app's resources, or two letters on a tile for a provider without one.
struct ProviderIcon: View {
    let provider: String

    static let images: [String: NSImage] = {
        var out: [String: NSImage] = [:]
        for ext in ["png", "svg"] {
            for url in Bundle.main.urls(forResourcesWithExtension: ext, subdirectory: nil) ?? [] {
                let name = url.deletingPathExtension().lastPathComponent
                guard name.hasPrefix("logo-"), let image = NSImage(contentsOf: url) else { continue }
                out[String(name.dropFirst("logo-".count))] = image
            }
        }
        return out
    }()

    var body: some View {
        Group {
            if let image = Self.images[provider] {
                Image(nsImage: image).resizable().scaledToFit()
            } else {
                Text(provider.prefix(2).capitalized).font(.system(size: 9, weight: .bold, design: .rounded)).foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    .background(Color.gray.gradient, in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}
