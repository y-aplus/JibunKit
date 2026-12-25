#if os(iOS)
import SwiftUI
import UIKit

/// A custom SF Symbol (a `.symbolset` in an asset catalog) that a Feature ships
/// in its own package and uses as its mini-app icon.
public struct MiniAppCustomSymbol {
    public let name: String
    public let bundle: Bundle

    /// - Parameters:
    ///   - name: The symbol's name in the asset catalog.
    ///   - bundle: The bundle that holds the catalog, normally the Feature
    ///     package's `Bundle.module`.
    public init(name: String, bundle: Bundle) {
        self.name = name
        self.bundle = bundle
    }

    /// Whether the bundle has a symbol image with this name. Ordinary images
    /// are rejected because they do not follow the font size and weight.
    public var isAvailable: Bool { loadSymbol() != nil }

    /// A black-on-clear PNG for processes that cannot read the Feature's
    /// bundle, such as the launcher widget. Draw it as a template image.
    public func templatePNG() -> Data? {
        let configuration = UIImage.SymbolConfiguration(pointSize: 60, weight: .semibold)
        guard let symbol = loadSymbol(configuration)?
            .withTintColor(.black, renderingMode: .alwaysOriginal) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: symbol.size, format: format).pngData { _ in
            symbol.draw(in: CGRect(origin: .zero, size: symbol.size))
        }
    }

    private func loadSymbol(_ configuration: UIImage.Configuration? = nil) -> UIImage? {
        guard let image = UIImage(named: name, in: bundle, with: configuration),
              image.isSymbolImage else { return nil }
        return image
    }
}

public extension MiniAppDefinition {
    /// The Feature's icon: its custom symbol, or `systemImage` when it declares
    /// none or the symbol is missing. Follows the font like any SF Symbol.
    var icon: Image {
        if let customSymbol, customSymbol.isAvailable {
            return Image(decorative: customSymbol.name, bundle: customSymbol.bundle)
        }
        return Image(systemName: systemImage)
    }
}
#endif
