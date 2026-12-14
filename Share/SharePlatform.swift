import SwiftUI

// The sheet, its model and the loader are one copy for the iOS and Mac Share extensions
// (`docs/composer.md` §8.6); only the image type differs.
#if os(macOS)
import AppKit

typealias ShareImage = NSImage

extension Image {
    init(shareImage: ShareImage) {
        self.init(nsImage: shareImage)
    }
}

extension NSImage {
    convenience init(cgImage: CGImage) {
        self.init(cgImage: cgImage, size: .zero)
    }
}
#else
import UIKit

typealias ShareImage = UIImage

extension Image {
    init(shareImage: ShareImage) {
        self.init(uiImage: shareImage)
    }
}
#endif
